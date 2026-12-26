import 'package:flutter/material.dart';

import 'annotations.dart';
import 'book_search.dart';
import 'chapters.dart';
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
            hintText: 'Add a name, note or #tag…',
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

extension PassageColors on PassageInk {
  String get label => switch (this) {
    PassageInk.jade => 'Jade',
    PassageInk.rose => 'Rose',
    PassageInk.sky => 'Sky',
    PassageInk.violet => 'Violet',
  };
  Color swatch(Brightness light) {
    final dark = light == Brightness.dark;
    return switch (this) {
      PassageInk.jade => Color(dark ? 0xff69d5bd : 0xff008875),
      PassageInk.rose => Color(dark ? 0xffff96ab : 0xffc13c60),
      PassageInk.sky => Color(dark ? 0xff82cfff : 0xff207ec8),
      PassageInk.violet => Color(dark ? 0xffc7a5ff : 0xff8546bd),
    };
  }
}

Future<PassageInk?> chooseInk(BuildContext context, {PassageInk? current}) =>
    showDialog<PassageInk>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Highlight color'),
        children: [
          for (final color in PassageInk.values)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, color),
              child: Row(
                children: [
                  Icon(
                    Icons.circle,
                    color: color.swatch(Theme.of(context).brightness),
                  ),
                  const SizedBox(width: 14),
                  Expanded(child: Text(color.label)),
                  if (current == color) const Icon(Icons.check_rounded),
                ],
              ),
            ),
        ],
      ),
    );

enum _Category { all, bookmarks, highlights, notes }

class PassagePanel extends StatefulWidget {
  const PassagePanel({
    super.key,
    required this.store,
    required this.location,
    required this.chapters,
    this.navigate,
    this.ebook = false,
  });
  final PassageStore store;
  final Passage location;
  final bool ebook;
  final ChapterIndex chapters;
  final ValueChanged<Passage>? navigate;
  @override
  State<PassagePanel> createState() => _PassagePanelState();
}

class _PassagePanelState extends State<PassagePanel> {
  PassageStore get store => widget.store;
  Passage get location => widget.location;
  bool get rail => widget.navigate != null;
  final _query = TextEditingController();
  MapEntry<String, Passage>? _removed;
  _Category filter = _Category.all;
  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  int? chapter(Passage mark) => mark.block == null
      ? widget.chapters.forAudio(mark.track, mark.ms)
      : widget.chapters.forBlock(widget.chapters.blocks[mark.block]!);
  String heading(int? n) =>
      n == null ? 'Before the first chapter' : widget.chapters.entries[n].title;
  String? excerpt(Passage m) => m.block == null
      ? null
      : store.book.blocks[widget.chapters.blocks[m.block]!].text.substring(
          m.start,
          m.end,
        );

  Future<void> recolor(BuildContext context, String id, Passage mark) async {
    final ink = await chooseInk(context, current: store.ink(mark));
    if (!context.mounted || ink == null || ink == store.ink(mark)) return;
    await _write(context, () => store.save(mark, replace: id, color: ink));
  }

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
      final mark = store.entries.where((e) => e.key == id).firstOrNull?.value;
      if (mark == null) return;
      await _write(context, () async {
        await store.remove(id);
        if (mounted) setState(() => _removed = MapEntry(id, mark));
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: rail ? null : MediaQuery.sizeOf(context).height * .78,
        child: ListenableBuilder(
          listenable: store,
          builder: (context, _) {
            final all = store.entries;
            final saved = store.bookmarkAt(location) != null;
            final status = switch (store.status) {
              PassageStatus.local => 'Saved on this device',
              PassageStatus.connected => 'Passages synced',
              PassageStatus.syncing => 'Syncing passages…',
              _ => 'Saved here · Sync pending',
            };
            final pattern = BookSearch.literal(_query.text);
            final entries =
                all.where((entry) {
                  final m = entry.value;
                  if (filter == _Category.notes && m.note.isEmpty ||
                      filter == _Category.highlights && store.isBookmark(m) ||
                      filter == _Category.bookmarks && !store.isBookmark(m)) {
                    return false;
                  }
                  return pattern == null ||
                      pattern.hasMatch(m.note) ||
                      pattern.hasMatch(heading(chapter(m))) ||
                      pattern.hasMatch(excerpt(m) ?? '');
                }).toList()..sort((a, b) {
                  final group = (chapter(a.value) ?? -1).compareTo(
                    chapter(b.value) ?? -1,
                  );
                  if (group != 0) return group;
                  final file = a.value.track.compareTo(b.value.track);
                  return file != 0 ? file : a.value.ms.compareTo(b.value.ms);
                });
            return ListView.builder(
              padding: EdgeInsets.fromLTRB(
                rail ? 12 : 18,
                0,
                rail ? 12 : 18,
                20,
              ),
              itemCount: entries.length + 1,
              itemBuilder: (context, i) {
                if (i == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!rail)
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
                      const SizedBox(height: 12),
                      if (_removed case final removed?)
                        TextButton.icon(
                          onPressed: () => _write(context, () async {
                            await store.save(
                              removed.value,
                              restore: removed.key,
                            );
                            if (mounted) setState(() => _removed = null);
                          }),
                          icon: const Icon(Icons.undo),
                          label: const Text('Undo removal'),
                        ),
                      if (widget.ebook || store.book.tracks.isNotEmpty)
                        FilledButton.icon(
                          onPressed: saved
                              ? null
                              : () => _write(
                                  context,
                                  () =>
                                      store.save(location, ebook: widget.ebook),
                                ),
                          icon: Icon(
                            saved
                                ? Icons.bookmark
                                : Icons.bookmark_add_outlined,
                            size: 18,
                          ),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          label: Text(
                            saved
                                ? 'Bookmarked'
                                : widget.ebook
                                ? 'Bookmark this page'
                                : 'Bookmark at ${readerTime(location.ms)}',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      if (all.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        TextField(
                          controller: _query,
                          onChanged: (_) => setState(() {}),
                          maxLength: 160,
                          decoration: InputDecoration(
                            counterText: '',
                            isDense: true,
                            hintText: 'Search saved',
                            prefixIcon: const Icon(Icons.search_rounded),
                            border: const OutlineInputBorder(
                              borderRadius: BorderRadius.all(
                                Radius.circular(15),
                              ),
                            ),
                            suffixIcon: _query.text.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: 'Clear search',
                                    onPressed: () => setState(_query.clear),
                                    icon: const Icon(Icons.close),
                                  ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          children: [
                            for (final type in _Category.values)
                              ChoiceChip(
                                label: Text(
                                  [
                                    'All',
                                    'Bookmarks',
                                    'Highlights',
                                    'Notes',
                                  ][type.index],
                                ),
                                visualDensity: VisualDensity.compact,
                                showCheckmark: false,
                                selected: type == filter,
                                onSelected: (_) =>
                                    setState(() => filter = type),
                              ),
                          ],
                        ),
                      ],
                      if (entries.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: 24,
                            horizontal: 8,
                          ),
                          child: Text(
                            all.isEmpty
                                ? 'Select words on the page to highlight a passage or add a note.'
                                : 'No saved passages match.',
                            textAlign: TextAlign.center,
                          ),
                        ),
                    ],
                  );
                }
                final entry = entries[i - 1], mark = entry.value;
                final group = chapter(mark);
                final content = excerpt(mark);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (i == 1 || group != chapter(entries[i - 2].value))
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 16, 0, 10),
                        child: Text(
                          heading(group),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontFamily: 'ReaderSerif',
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Material(
                        color: rail
                            ? colors.surface
                            : colors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(15),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () {
                            if (rail) {
                              widget.navigate!(mark);
                            } else {
                              Navigator.pop(context, mark);
                            }
                          },
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 2, 4, 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      !store.isBookmark(mark)
                                          ? Icons.format_quote_rounded
                                          : Icons.bookmark_rounded,
                                      color: !store.isBookmark(mark)
                                          ? store
                                                .ink(mark)
                                                .swatch(theme.brightness)
                                          : colors.primary,
                                      size: 20,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        !store.isBookmark(mark)
                                            ? store.ink(mark).label
                                            : mark.block != null
                                            ? "Ebook bookmark"
                                            : 'File ${mark.track + 1} · ${readerTime(mark.ms)}',
                                        style: theme.textTheme.labelMedium,
                                      ),
                                    ),
                                    PopupMenuButton<String>(
                                      tooltip: 'Passage options',
                                      onSelected: (v) {
                                        if (v == 'note') {
                                          _edit(context, entry.key, mark);
                                        } else if (v == 'color') {
                                          recolor(context, entry.key, mark);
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
                                        if (!store.isBookmark(mark))
                                          const PopupMenuItem(
                                            value: 'color',
                                            child: Text('Highlight color'),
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
                                  Padding(
                                    padding: const EdgeInsets.only(right: 8),
                                    child: Text(
                                      content,
                                      maxLines: 4,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontFamily: 'ReaderSerif',
                                        fontSize: 17,
                                        height: 1.45,
                                      ),
                                    ),
                                  ),
                                if (mark.note.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(
                                      top: 6,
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
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}
