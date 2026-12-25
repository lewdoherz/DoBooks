import 'package:flutter/material.dart';

import 'annotations.dart';
import 'chapter_directory.dart';
import 'passage_store.dart';

Future<String?> editPassageNote(BuildContext context, String value) async {
  var draft = value;
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(value.isEmpty ? 'Add note' : 'Edit note'),
      scrollable: true,
      content: SizedBox(
        width: 380,
        child: TextFormField(
          initialValue: value,
          autofocus: true,
          minLines: 3,
          maxLines: 7,
          maxLength: 1000,
          decoration: const InputDecoration(
            hintText: 'Write a note…',
            border: OutlineInputBorder(),
          ),
          onChanged: (v) => draft = v,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, draft.trim()),
          child: const Text('Save'),
        ),
      ],
    ),
  );
}

class PassagePanel extends StatelessWidget {
  const PassagePanel({
    super.key,
    required this.store,
    required this.location,
    required this.blocks,
  });
  final PassageStore store;
  final Passage location;
  final Map<String, int> blocks;

  Future<void> _write(BuildContext context, Future<void> Function() op) async {
    try {
      await op();
    } catch (_) {
      if (context.mounted) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Could not save passage'),
            content: const Text(
              'Check available storage or try a shorter note.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Close'),
              ),
            ],
          ),
        );
      }
    }
  }

  Future<void> _edit(BuildContext context, String id, Passage mark) async {
    final note = await editPassageNote(context, mark.note);
    if (!context.mounted || note == null || note == mark.note) return;
    await _write(context, () => store.save(mark.withNote(note), replace: id));
  }

  Future<void> _remove(BuildContext context, String id) async {
    final remove = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove saved passage?'),
        content: const Text(
          'This also removes its note from devices that sync this edition.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (context.mounted && remove == true) {
      await _write(context, () => store.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .75,
        child: ListenableBuilder(
          listenable: store,
          builder: (context, _) {
            final entries = store.entries;
            final saved = entries.any(
              (entry) =>
                  !entry.value.highlight &&
                  entry.value.track == location.track &&
                  entry.value.ms == location.ms,
            );
            final status = switch (store.status) {
              PassageStatus.local => 'Saved on this device',
              PassageStatus.syncing => 'Syncing passages…',
              PassageStatus.connected => 'Passages synced',
              _ => 'Saved here · Sync pending',
            };
            return ListView.builder(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
              itemCount: entries.length + 1,
              itemBuilder: (context, i) {
                if (i == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Saved passages',
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontFamily: 'ReaderSerif',
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Close',
                            onPressed: () => Navigator.pop(context),
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                      Text(
                        status,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.primary,
                        ),
                      ),
                      const SizedBox(height: 16),
                      if (store.book.tracks.isNotEmpty)
                        FilledButton.icon(
                          onPressed: saved
                              ? null
                              : () =>
                                    _write(context, () => store.save(location)),
                          icon: Icon(
                            saved
                                ? Icons.bookmark
                                : Icons.bookmark_add_outlined,
                          ),
                          label: Text(
                            saved
                                ? 'Bookmarked'
                                : 'Bookmark at ${readerTime(location.ms)}',
                          ),
                        ),
                      const SizedBox(height: 12),
                      if (entries.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(20),
                          child: Text(
                            'Select words on the page to highlight a passage or add a note.',
                            textAlign: TextAlign.center,
                          ),
                        ),
                    ],
                  );
                }
                final entry = entries[i - 1], mark = entry.value;
                final block = mark.highlight
                    ? store.book.blocks[blocks[mark.block]!]
                    : null;
                final title =
                    block?.chapter ??
                    store.book.tracks.elementAtOrNull(mark.track)?.title ??
                    'Bookmark';
                final content = block?.text.substring(mark.start, mark.end);
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Material(
                    color: colors.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(14),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => Navigator.pop(context, mark),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 10, 6, 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  mark.highlight
                                      ? Icons.format_quote_rounded
                                      : Icons.bookmark_rounded,
                                  color: colors.primary,
                                  size: 19,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    title.isEmpty ? 'Passage' : title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelLarge,
                                  ),
                                ),
                                if (!mark.highlight)
                                  Text(
                                    readerTime(mark.ms),
                                    style: theme.textTheme.labelMedium,
                                  ),
                                PopupMenuButton<String>(
                                  tooltip: 'Passage options',
                                  onSelected: (v) {
                                    if (v == 'note') {
                                      _edit(context, entry.key, mark);
                                    } else {
                                      _remove(context, entry.key);
                                    }
                                  },
                                  itemBuilder: (_) => [
                                    PopupMenuItem(
                                      value: 'note',
                                      child: Text(
                                        mark.note.isEmpty
                                            ? 'Add note'
                                            : 'Edit note',
                                      ),
                                    ),
                                    const PopupMenuItem(
                                      value: 'remove',
                                      child: Text('Remove'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                            if (content != null)
                              Text(
                                content,
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontFamily: 'ReaderSerif',
                                  fontSize: 17,
                                  height: 1.45,
                                ),
                              ),
                            if (mark.note.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: 8,
                                  right: 8,
                                ),
                                child: Text(
                                  mark.note,
                                  style: TextStyle(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
