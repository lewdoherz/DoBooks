import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'book_names.dart';
import 'bookshelf.dart';
import 'catalog_search.dart';
import 'cover_import.dart';
import 'editions.dart';
import 'metadata.dart';
import 'unified_shelf.dart';

enum _Filter {
  all('All'),
  missing('Missing'),
  generated('Generated'),
  custom('Custom');

  final String name;
  const _Filter(this.name);
  bool accepts(ShelfItem b) => switch (this) {
    all => true,
    missing => b.needsLookup,
    generated => b.missingCover,
    custom => b.details.cover != null,
  };
}

enum _Tool { linked, online, replace, files, single, restore }

class MetadataPage extends StatefulWidget {
  const MetadataPage(
    this.shelf, {
    super.key,
    this.initial = const {},
    this.player,
    required this.automatic,
    required this.setAutomatic,
    this.client,
  });
  final UnifiedShelf shelf;
  final Set<String> initial;
  final Widget? player;
  final bool automatic;
  final Future<void> Function(bool) setAutomatic;
  final OpenLibrary Function()? client;
  @override
  State<MetadataPage> createState() => _MetadataPageState();
}

class _MetadataPageState extends State<MetadataPage> {
  late final books = [...widget.shelf.items]
    ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
  late final selected = books
      .where((b) => b.canLink && widget.initial.contains(b.key))
      .toSet();
  final proposals = <ShelfItem, MetadataChange>{};
  final accepted = <ShelfItem>{};
  final errors = <String>[];
  final search = TextEditingController();
  List<MetadataChange> undo = [];
  late bool auto = widget.automatic;
  bool busy = false, saving = false, stop = false;
  int done = 0, total = 0;
  String query = '', notice = '';
  _Filter filter = _Filter.all;
  OpenLibrary? client;
  bool get preview => proposals.isNotEmpty && !busy;

  @override
  void dispose() {
    client?.close();
    search.dispose();
    super.dispose();
  }

  Future<void> preference(bool value) async {
    try {
      await widget.setAutomatic(value);
      if (mounted) setState(() => auto = value);
    } catch (_) {
      if (mounted) setState(() => notice = 'Could not save this preference.');
    }
  }

  Future<void> stage(_Tool tool) async {
    if (busy || selected.isEmpty || preview) return;
    final batch = selected.toList();
    setState(() {
      busy = true;
      stop = false;
      done = 0;
      total = batch.length;
      errors.clear();
      notice = '';
    });
    try {
      List<PlatformFile> files = [];
      Map<ShelfItem, int> matches = {};
      if (tool == _Tool.files || tool == _Tool.single) {
        files = await FilePicker.pickFiles(
          dialogTitle: tool == _Tool.single
              ? 'Choose a cover'
              : 'Match covers by book ID, title or title – author',
          type: Platform.isAndroid ? FileType.image : FileType.custom,
          allowedExtensions: Platform.isAndroid
              ? null
              : ['png', 'jpg', 'jpeg', 'webp'],
        );
        if (!mounted || files.isEmpty) return;
        if (tool == _Tool.single && files.length != 1) {
          notice = 'Choose one cover for this book.';
          return;
        }
        matches = tool == _Tool.single
            ? {batch.single: 0}
            : matchCoverFiles(batch, files.map((f) => f.name).toList());
        final used = matches.values.toSet();
        for (final (i, file) in files.indexed) {
          if (!used.contains(i)) {
            errors.add(
              '${file.name} · No unique match among the selected editions.',
            );
          }
        }
      }
      if (tool == _Tool.online || tool == _Tool.replace) {
        client = widget.client?.call() ?? OpenLibrary();
      }
      for (final b in batch) {
        if (!mounted || stop) break;
        try {
          MetadataChange? next;
          switch (tool) {
            case _Tool.linked:
            case _Tool.online:
            case _Tool.replace:
              next = await enrichBook(
                b,
                books,
                catalog: client,
                replaceCover: tool == _Tool.replace,
                cancelled: () => !mounted || stop,
              );
            case _Tool.restore:
              if (b.details.cover != null) {
                next = MetadataChange.cover(b, null, 'Original jacket');
              }
            case _Tool.files:
            case _Tool.single:
              final i = matches[b];
              if (i != null) {
                final f = files[i];
                final image = await prepareCover(
                  f.readAsByteStream().cast<List<int>>(),
                );
                next = MetadataChange.cover(b, image, f.name);
              }
          }
          if (next != null && !stop && !next.before.same(next.after)) {
            proposals[b] = next;
          }
        } on CatalogFailure catch (e) {
          if (!stop) errors.add('${b.title} · ${e.message}');
        } on FormatException catch (e) {
          errors.add('${b.title} · ${e.message}');
        } catch (_) {
          if (!stop) {
            errors.add('${b.title} · Unable to read the cover or details.');
          }
        }
        if (mounted) setState(() => done++);
        if (done % 10 == 0) await Future<void>.delayed(Duration.zero);
      }
      notice = proposals.isEmpty
          ? (stop
                ? 'Stopped. No changes made.'
                : 'No new, unambiguous matches.')
          : '${stop ? "Stopped. " : ""}${proposals.length} of ${batch.length} ready to review.';
      accepted.addAll(proposals.keys);
    } catch (_) {
      notice = 'Could not open the selected files.';
    } finally {
      client?.close();
      client = null;
      if (mounted) setState(() => busy = false);
    }
  }

  void discard() {
    proposals.clear();
    accepted.clear();
    notice = '';
    errors.clear();
  }

  Future<void> commit({bool reverse = false}) async {
    final changes = reverse ? undo : [for (final b in accepted) proposals[b]!];
    if (busy || changes.isEmpty) return;
    final saved = <MetadataChange>[], failed = <MetadataChange>[];
    setState(() {
      saving = true;
      busy = true;
      total = changes.length;
      done = 0;
      errors.clear();
      notice = '';
    });
    for (final change in changes) {
      try {
        saved.add(await change.apply(widget.shelf));
      } catch (_) {
        failed.add(change);
        errors.add(
          '${change.book.title} · Could not save. Check storage and review the current edition.',
        );
      }
      if (mounted) setState(() => done++);
    }
    if (!mounted) return;
    setState(() {
      saving = busy = false;
      if (reverse) {
        undo = failed;
      } else if (saved.isNotEmpty) {
        undo = saved;
      }
      proposals.clear();
      accepted.clear();
      selected
        ..clear()
        ..addAll(failed.map((c) => c.book));
      notice =
          '${reverse ? "Restored" : "Updated"} ${saved.length} of ${changes.length}.';
    });
  }

  Widget cover(ShelfItem b, {MetadataChange? edit}) {
    final bytes = edit?.after.cover;
    return Container(
      width: 58,
      height: 86,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(7),
        boxShadow: const [
          BoxShadow(
            color: Color(0x22000000),
            blurRadius: 6,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: bytes == null
          ? FittedBox(
              fit: BoxFit.cover,
              child: ShelfCover(book: b, original: edit != null),
            )
          : Image.memory(bytes, fit: BoxFit.cover),
    );
  }

  Widget tile(ShelfItem b) {
    final t = Theme.of(context), c = t.colorScheme;
    final change = preview ? proposals[b] : null;
    final marked = (preview ? accepted : selected).contains(b);
    void toggle() => setState(() {
      final list = preview ? accepted : selected;
      if (!list.add(b)) list.remove(b);
    });
    final caption = !b.canLink
        ? 'Review conflict'
        : [
            b.format.label,
            if (b.details.cover != null)
              'Custom cover'
            else if (b.missingCover)
              'Generated jacket',
          ].join(' · ');
    return Card(
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      color: marked
          ? c.secondaryContainer.withValues(alpha: .46)
          : c.surfaceContainerLow,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: marked ? c.primary : c.outlineVariant.withValues(alpha: .6),
          width: marked ? 1.6 : 1,
        ),
      ),
      child: InkWell(
        onTap: busy || !b.canLink ? null : toggle,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
          child: Row(
            children: [
              cover(b),
              if (change?.artwork == true) ...[
                Icon(Icons.arrow_right_rounded, color: c.primary),
                cover(b, edit: change),
              ],
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      b.title,
                      style: t.textTheme.titleMedium?.copyWith(
                        fontFamily: 'ReaderSerif',
                        fontWeight: FontWeight.bold,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      b.missingAuthor ? 'Missing author' : b.author,
                      style: t.textTheme.bodySmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      change?.source ?? caption,
                      style: t.textTheme.labelMedium?.copyWith(
                        color: c.primary,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (change != null)
                      Text(change.description, style: t.textTheme.bodySmall),
                  ],
                ),
              ),
              Checkbox(
                value: marked,
                onChanged: busy || !b.canLink ? null : (_) => toggle(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget tools(bool wide) {
    final enabled = selected.isNotEmpty && !busy;
    final t = Theme.of(context), c = t.colorScheme;
    final actions = <(_Tool, IconData, String)>[
      (_Tool.linked, Icons.link_rounded, 'Fill from linked editions'),
      (_Tool.files, Icons.folder_open_outlined, 'Match cover files'),
      if (selected.length == 1)
        (_Tool.single, Icons.photo_outlined, 'Choose one cover'),
      (_Tool.replace, Icons.image_search_rounded, 'Find replacement covers'),
      (_Tool.restore, Icons.restore_rounded, 'Restore original covers'),
    ];
    final find = FilledButton.icon(
      onPressed: enabled ? () => stage(_Tool.online) : null,
      icon: const Icon(Icons.auto_awesome_outlined, size: 18),
      label: const Text('Find missing'),
    );
    if (!wide) {
      return Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          Text('${selected.length} selected', style: t.textTheme.labelLarge),
          find,
          PopupMenuButton<_Tool>(
            enabled: enabled,
            tooltip: 'Cover tools',
            onSelected: stage,
            icon: const Icon(Icons.more_horiz_rounded),
            itemBuilder: (_) => [
              for (final a in actions)
                PopupMenuItem(value: a.$1, child: Text(a.$3)),
            ],
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '${selected.length} selected',
          style: t.textTheme.titleLarge?.copyWith(
            fontFamily: 'ReaderSerif',
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 10),
        const Text(
          'Fill missing authors, series and covers. Review the results before saving.',
        ),
        const SizedBox(height: 14),
        find,
        for (final a in actions)
          TextButton.icon(
            style: TextButton.styleFrom(alignment: Alignment.centerLeft),
            onPressed: enabled ? () => stage(a.$1) : null,
            icon: Icon(a.$2, size: 20),
            label: Text(a.$3),
          ),
        Divider(color: c.outlineVariant, height: 30),
        Text(
          'Name cover files by book ID, title, or title – author. Only unique matches are used.',
          style: t.textTheme.bodySmall,
        ),
        const SizedBox(height: 16),
        settings(),
      ],
    );
  }

  Widget settings() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: const Text('Automatic lookup on import'),
        value: auto,
        onChanged: busy ? null : preference,
      ),
      Text(
        'On this device, fill missing authors and covers on new imports, including watched folders. Existing edits and artwork stay in place.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      const SizedBox(height: 10),
      Text(
        'Find missing, replacement covers and automatic lookup send titles and known authors to Open Library. Cover downloads use cover IDs.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ],
  );

  Widget status() {
    if (busy) {
      return Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${saving ? "Saving" : "Checking"} $done of $total'),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: total == 0 ? null : done / total,
                ),
              ],
            ),
          ),
          if (!saving)
            TextButton(
              onPressed: stop
                  ? null
                  : () {
                      setState(() => stop = true);
                      client?.close();
                    },
              child: const Text('Stop'),
            ),
        ],
      );
    }
    if (preview) {
      return Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        children: [
          TextButton(
            onPressed: () => setState(discard),
            child: const Text('Discard'),
          ),
          FilledButton.icon(
            onPressed: accepted.isEmpty ? null : commit,
            icon: const Icon(Icons.done),
            label: Text('Apply (${accepted.length})'),
          ),
        ],
      );
    }
    return tools(false);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context), c = t.colorScheme;
    final wide =
        MediaQuery.sizeOf(context).width >= 900 &&
        MediaQuery.textScalerOf(context).scale(14) < 20;
    final visible = preview
        ? proposals.keys.toList()
        : books
              .where(
                (b) =>
                    filter.accepts(b) &&
                    (query.isEmpty ||
                        catalogName('${b.title} ${b.author} ${b.id}')
                            .contains(query)),
              )
              .toList();
    final available = visible.where((b) => b.canLink);
    final selection = preview ? accepted : selected;
    final all = available.every(selection.contains);
    final controls = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!preview) ...[
          TextField(
            controller: search,
            onChanged: (v) => setState(() => query = catalogName(v)),
            decoration: InputDecoration(
              hintText: 'Title, author or ID',
              prefixIcon: const Icon(Icons.search_rounded),
              filled: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(18),
                borderSide: BorderSide.none,
              ),
              suffixIcon: search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.clear),
                      onPressed: () => setState(() {
                        search.clear();
                        query = '';
                      }),
                    ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            children: [
              for (final k in _Filter.values)
                ChoiceChip(
                  label: Text(k.name),
                  selected: k == filter,
                  onSelected: busy ? null : (_) => setState(() => filter = k),
                ),
            ],
          ),
          if (!wide)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              shape: const Border(),
              leading: const Icon(Icons.tune),
              title: const Text('Lookup & cover options'),
              children: [
                settings(),
                const SizedBox(height: 10),
                const Text(
                  'Match files by book ID, title, or title – author. Select a book and use Cover tools to choose replacements.',
                ),
                const SizedBox(height: 12),
              ],
            ),
          if (!wide)
            Text(
              'Find missing uses linked editions and Open Library. Only the title, known author and cover ID go online.',
              style: t.textTheme.bodySmall,
            ),
        ] else
          Text(
            'Review changes',
            style: t.textTheme.headlineSmall?.copyWith(
              fontFamily: 'ReaderSerif',
            ),
          ),
        if (notice.isNotEmpty || errors.isNotEmpty)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Semantics(
                liveRegion: true,
                child: Text(
                  notice,
                  style: t.textTheme.titleSmall?.copyWith(color: c.primary),
                ),
              ),
              if (errors.isNotEmpty)
                TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: const Text('Needs attention'),
                      content: SizedBox(
                        width: 450,
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: errors.length,
                          itemBuilder: (_, i) =>
                              ListTile(title: Text(errors[i])),
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Close'),
                        ),
                      ],
                    ),
                  ),
                  child: Text('Review issues (${errors.length})'),
                ),
            ],
          ),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          children: [
            Text(
              '${visible.length} ${visible.length == 1 ? "edition" : "editions"}',
              style: t.textTheme.titleSmall,
            ),
            TextButton(
              onPressed: busy || available.isEmpty
                  ? null
                  : () => setState(() {
                      if (all) {
                        selection.removeAll(available);
                      } else {
                        selection.addAll(available);
                      }
                    }),
              child: Text(
                all && available.isNotEmpty ? 'Deselect shown' : 'Select shown',
              ),
            ),
            if (selection.isNotEmpty && !preview)
              TextButton(
                onPressed: busy ? null : () => setState(selection.clear),
                child: const Text('Clear all'),
              ),
          ],
        ),
      ],
    );

    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Metadata & covers'),
          actions: [
            if (undo.isNotEmpty && !preview)
              IconButton(
                tooltip: 'Undo last batch',
                onPressed: busy ? null : () => commit(reverse: true),
                icon: const Icon(Icons.undo_rounded),
              ),
          ],
        ),
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!wide || preview || busy)
              SizedBox(
                width: double.infinity,
                child: Material(
                  color: c.surfaceContainer,
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: status(),
                    ),
                  ),
                ),
              ),
            if (!busy) ?widget.player,
          ],
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1400),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (wide && !preview)
                    SizedBox(
                      width: 320,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(20, 12, 4, 30),
                        child: Material(
                          borderRadius: BorderRadius.circular(24),
                          color: c.surfaceContainer,
                          child: Padding(
                            padding: const EdgeInsets.all(18),
                            child: tools(true),
                          ),
                        ),
                      ),
                    ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, box) {
                        final columns =
                            box.maxWidth >= (preview ? 960 : 780) &&
                                MediaQuery.textScalerOf(context).scale(14) < 20
                            ? 2
                            : 1;
                        return ListView.builder(
                          key: ValueKey(preview),
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: EdgeInsets.symmetric(
                            horizontal: wide ? 24 : 14,
                            vertical: 10,
                          ),
                          itemCount: visible.isEmpty
                              ? 2
                              : 1 + (visible.length / columns).ceil(),
                          itemBuilder: (_, i) {
                            if (i == 0) return controls;
                            if (visible.isEmpty) {
                              return const Center(
                                child: Text('No editions match this filter.'),
                              );
                            }
                            final offset = (i - 1) * columns;
                            return Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: Row(
                                children: [
                                  Expanded(child: tile(visible[offset])),
                                  if (columns == 2) ...[
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: offset + 1 < visible.length
                                          ? tile(visible[offset + 1])
                                          : const SizedBox.shrink(),
                                    ),
                                  ],
                                ],
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
