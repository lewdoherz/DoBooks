import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'annotations.dart';
import 'book_search.dart';
import 'bookshelf.dart';
import 'chapter_directory.dart';
import 'notebook.dart';
import 'passage_panel.dart';
import 'passage_store.dart';
import 'unified_shelf.dart';

class ShelfNavigation extends StatelessWidget {
  const ShelfNavigation({super.key, required this.index, required this.select});
  final int index;
  final ValueChanged<int>? select;
  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: 1.12,
    child: NavigationBar(
      selectedIndex: index,
      onDestinationSelected: select,
      height: 66,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
      destinations: const [
        NavigationDestination(
          icon: Icon(Icons.library_books_outlined),
          selectedIcon: Icon(Icons.library_books),
          label: 'Shelf',
        ),
        NavigationDestination(
          icon: Icon(Icons.manage_search_rounded),
          label: 'Discover',
        ),
        NavigationDestination(
          icon: Icon(Icons.bookmarks_outlined),
          selectedIcon: Icon(Icons.bookmarks_rounded),
          label: 'Notebook',
        ),
        NavigationDestination(
          icon: Icon(Icons.insights_rounded),
          label: 'Activity',
        ),
      ],
    ),
  );
}

/// Only retained by this shelf, never persisted with history or sent to the server.
class NotebookMemory {
  String query = '';
  double offset = 0;
  int limit = 50;
  String? bookKey, author;
  bool resume = false;
}

class NotebookPage extends StatefulWidget {
  const NotebookPage({
    super.key,
    required this.index,
    required this.saved,
    required this.activity,
    this.initial = '',
    this.memory,
    this.player,
  });
  final NotebookMemory? memory;
  final LibraryIndex index;
  final bool saved;
  final String initial;
  final VoidCallback activity;
  final WidgetBuilder? player;
  @override
  State<NotebookPage> createState() => _NotebookPageState();
}

class _NotebookPageState extends State<NotebookPage> {
  LibraryIndex get index => widget.index;
  late bool saved = widget.saved;
  NotebookEntry? _detail;
  double? _resumeOffset;
  bool _restoring = false;
  bool get split => MediaQuery.sizeOf(context).width >= 760;
  late final query = TextEditingController(text: widget.initial);
  final scroll = ScrollController();
  final focus = FocusNode();
  bool loading = true;
  int? days;
  String? author, tag;
  ShelfItem? book;
  PassageInk? color;
  NoteKind kind = NoteKind.all;
  List<NotebookEntry> notes = [], results = [];
  final _selection = <String>{};
  int _limit = 50;
  Timer? _delay;
  bool _more = false;
  int _generation = 0;
  int _indexed = -1;
  final _names = [
    'All',
    'Notes',
    'Highlights',
    'Ebook',
    'Audio',
    'Pinned',
    'Favorites',
  ];
  @override
  void initState() {
    super.initState();
    final memory = widget.memory;
    if (!saved &&
        memory != null &&
        memory.resume &&
        (widget.initial.isEmpty || memory.query == widget.initial)) {
      query.text = memory.query;
      author = memory.author;
      book = index.items.where((b) => b.key == memory.bookKey).firstOrNull;
      _limit = memory.limit;
      _resumeOffset = memory.offset;
      _restoring = true;
      memory.resume = false;
    }
    index.load(_changed).whenComplete(() {
      if (mounted) {
        loading = false;
        _changed();
      }
    });
    _refresh();
  }

  @override
  void dispose() {
    _delay?.cancel();
    _generation++;
    unawaited(index.close());
    query.dispose();
    focus.dispose();
    scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted || index.closed) return;
    if (saved || _indexed != index.editions.length) {
      _refresh();
    } else {
      setState(() {});
    }
  }

  void _input(String q) {
    _delay?.cancel();
    _detail = null;
    _resumeOffset = null;
    _generation++;
    setState(() {
      _limit = 50;
      _selection.clear();
      results = [];
      _more = false;
    });
    _delay = Timer(const Duration(milliseconds: 210), _refresh);
  }

  void _refresh({bool reset = false}) {
    if (!mounted || index.closed) return;
    _delay?.cancel();
    if (reset) {
      _resumeOffset = null;
      _detail = null;
      _limit = 50;
      _selection.clear();
      if (scroll.hasClients) scroll.jumpTo(0);
    }
    final text = query.text.trim();
    final generation = ++_generation;
    _indexed = index.editions.length;
    if (saved) {
      final pattern = BookSearch.literal(text);
      final now = DateTime.now();
      final cutoff = days == null
          ? null
          : DateTime(now.year, now.month, now.day - days! + 1);
      notes = [for (final edition in index.editions) ...edition.saved()]
        ..sort(
          (a, b) => a.pinned != b.pinned
              ? (a.pinned ? -1 : 1)
              : (b.created?.millisecondsSinceEpoch ?? 0).compareTo(
                  a.created?.millisecondsSinceEpoch ?? 0,
                ),
        );
      final filtered = notes
          .where(
            (e) =>
                (book == null || e.item == book) &&
                (author == null || e.item.author == author) &&
                e.matches(pattern, kind, color: color, tag: tag, since: cutoff),
          )
          .toList();
      _selection.removeWhere((id) => !filtered.any((e) => keyOf(e) == id));
      setState(() {
        results = filtered;
        if (_detail != null &&
            !results.any((r) => keyOf(r) == keyOf(_detail!))) {
          _detail = null;
        }
        _more = false;
      });
    } else if (text.isEmpty) {
      setState(() {
        results = [];
        _more = false;
      });
    } else {
      unawaited(_search(generation, text));
    }
  }

  // One page per edition per pass, so a frequent word in volume one
  // doesn't crowd the rest of the library out of the results.
  Future<void> _search(int generation, String text) async {
    final source = [
      for (final e in index.editions)
        if ((book == null || book == e.item) &&
            (author == null || author == e.item.author))
          e.search.find(text).map((hit) => NotebookEntry(e, hit)).iterator,
    ];
    final hits = <NotebookEntry>[];
    final timer = Stopwatch()..start();
    while (source.isNotEmpty && hits.length <= _limit) {
      for (final it in source.toList()) {
        if (it.moveNext()) {
          hits.add(it.current);
        } else {
          source.remove(it);
        }
        if (hits.length > _limit) break;
        if (timer.elapsedMilliseconds > 7) {
          await Future<void>.delayed(Duration.zero);
          if (!mounted || generation != _generation) return;
          timer.reset();
        }
      }
    }
    if (mounted && generation == _generation) {
      setState(() {
        _more = hits.length > _limit;
        results = hits.take(_limit).toList();
      });
      if (_resumeOffset != null && hits.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !scroll.hasClients || _resumeOffset == null) return;
          final end = scroll.position.maxScrollExtent;
          scroll.jumpTo(_resumeOffset!.clamp(0.0, end));
          if (!loading || end >= _resumeOffset!) _resumeOffset = null;
        });
      }
    }
  }

  void _select(int i) {
    if (i == 0) {
      Navigator.pop(context);
      return;
    }
    if (i == 3) {
      widget.activity();
      return;
    }
    if (saved == (i == 2)) return;
    focus.unfocus();
    query.clear();
    saved = i == 2;
    _clearFilters();
  }

  void _clearFilters() {
    tag = author = null;
    color = null;
    book = null;
    days = null;
    kind = NoteKind.all;
    _refresh(reset: true);
  }

  String keyOf(NotebookEntry e) => '${e.item.key}/${e.id}';
  void _message(String value) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(value)));
  }

  Future<void> _export(bool md) async {
    final entries = results.where(
      (e) => _selection.isEmpty || _selection.contains(keyOf(e)),
    );
    final bytes = Uint8List.fromList(
      utf8.encode(exportNotebook(entries, markdown: md)),
    );
    try {
      final path = await FilePicker.saveFile(
        fileName: 'DoBooks Notebook.${md ? 'md' : 'txt'}',
        mimeType: md ? 'text/markdown' : 'text/plain',
        dialogTitle: 'Export notebook',
        bytes: bytes,
      );
      if (path != null) _message('Notebook exported.');
    } catch (_) {
      _message('Could not export. Check the destination and try again.');
    }
  }

  Future<void> _update(NotebookEntry e, String action) async {
    final store = e.edition.store!;
    final mark = e.mark!;
    final id = e.id!;
    final focused = _detail?.id == id && _detail?.item == e.item;
    Future<void> replace(
      Passage value, {
      bool? pin,
      bool? star,
      PassageInk? ink,
    }) async {
      final next = await store.save(
        value,
        replace: id,
        pin: pin,
        star: star,
        color: ink,
      );
      if (mounted && focused && (_detail == null || _detail?.id == id)) {
        setState(
          () => _detail = results
              .where((entry) => entry.id == next && entry.item == e.item)
              .firstOrNull,
        );
      }
    }

    try {
      if (action == 'pin') {
        await replace(mark, pin: !e.pinned);
      } else if (action == 'star') {
        await replace(mark, star: !e.favorite);
      } else if (action == 'edit') {
        final note = await editPassageNote(context, e.note);
        if (note != null && note != e.note && mounted) {
          await replace(mark.withNote(note));
        }
      } else if (action == 'ink') {
        final ink = await chooseInk(context, current: e.ink);
        if (ink != null && ink != e.ink && mounted) {
          await replace(mark, ink: ink);
        }
      } else if (action == 'select') {
        setState(() => _selection.add(keyOf(e)));
      } else if (action == 'remove') {
        await store.remove(id);
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: const Text('Removed from Notebook'),
              action: SnackBarAction(
                label: 'Undo',
                onPressed: () async {
                  if (!mounted || index.closed) return;
                  try {
                    await store.save(mark, restore: id);
                  } catch (_) {
                    _message('Could not restore this passage.');
                  }
                },
              ),
            ),
          );
      }
    } catch (_) {
      _message('Could not update this passage. Check available storage.');
    }
  }

  Future<void> _save(NotebookEntry e) async {
    final hit = e.hit!, edition = e.edition;
    final marks = <Passage>[];
    for (var i = hit.first; i <= hit.last; i++) {
      final b = edition.book.blocks[i];
      final (a, z) = hit.range(i, b.text.length)!;
      if (z > a) {
        marks.add(Passage(track: 0, ms: 0, block: b.id, start: a, end: z));
      }
    }
    final ink = await chooseInk(context);
    if (ink == null || !mounted) return;
    try {
      await edition.store!.saveSelection(marks, color: ink);
      _message('Saved to Notebook');
    } catch (_) {
      _message('Could not save this highlight.');
    }
  }

  void _open(NotebookEntry e, {bool play = false, bool loop = false}) {
    if (!saved) {
      unawaited(index.remember(query.text));
      final memory = widget.memory;
      if (memory != null) {
        memory
          ..query = query.text
          ..author = author
          ..bookKey = book?.key
          ..limit = _limit
          ..offset = scroll.hasClients ? scroll.offset : 0
          ..resume = true;
      }
    }
    Navigator.pop<LibraryChoice>(context, (
      item: e.item,
      target: LibraryJump(
        e.hit,
        play: play,
        loop: loop,
        audio: e.hit == null ? e.mark : null,
      ),
    ));
  }

  Widget _quote(NotebookEntry e, {bool full = false}) {
    final h = e.hit!;
    final blocks = e.edition.book.blocks;
    final (before, match, after) = full || saved
        ? ('', '', '')
        : e.edition.search.snippet(h);
    final c = Theme.of(context).colorScheme;
    final ink = e.highlight
        ? e.ink.swatch(Theme.of(context).brightness)
        : c.primary;
    final spans = <InlineSpan>[];
    if (full) {
      for (
        int i = (h.first - 1).clamp(0, h.first);
        i <= h.last + 1 && i < blocks.length;
        i++
      ) {
        final b = blocks[i], r = h.range(i, b.text.length);
        if (i > 0 && spans.isNotEmpty) spans.add(const TextSpan(text: '\n\n'));
        if (r == null) {
          spans.add(TextSpan(text: b.text));
          continue;
        }
        spans.addAll([
          TextSpan(text: b.text.substring(0, r.$1)),
          TextSpan(
            text: b.text.substring(r.$1, r.$2),
            style: TextStyle(backgroundColor: ink.withValues(alpha: .22)),
          ),
          TextSpan(text: b.text.substring(r.$2)),
        ]);
      }
    } else if (saved) {
      spans.add(TextSpan(text: e.excerpt));
    } else {
      spans.addAll([
        TextSpan(text: before),
        TextSpan(
          text: match,
          style: TextStyle(
            backgroundColor: ink.withValues(alpha: .20),
            fontWeight: FontWeight.bold,
          ),
        ),
        TextSpan(text: after),
      ]);
    }
    final span = TextSpan(
      children: spans,
      style: TextStyle(
        fontFamily: 'ReaderSerif',
        color: c.onSurface,
        fontSize: full ? 19 : 17,
        height: 1.42,
      ),
    );
    return full
        ? SelectableText.rich(span)
        : Text.rich(span, maxLines: 4, overflow: TextOverflow.ellipsis);
  }

  Future<void> _preview(NotebookEntry e) async {
    if (!saved) unawaited(index.remember(query.text));
    if (split) {
      focus.unfocus();
      setState(() => _detail = e);
      return;
    }
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 780),
      builder: (ctx) => _previewContent(e, (a) => Navigator.pop(ctx, a), false),
    );
    if (mounted && action != null) await _act(e, action);
  }

  Future<void> _act(NotebookEntry e, String action) async {
    if (action == 'close') {
      setState(() => _detail = null);
      return;
    }
    if (action == 'save') {
      await _save(e);
      return;
    }
    if (['edit', 'pin', 'star'].contains(action)) {
      await _update(e, action);
      return;
    }
    _open(e, play: action != 'read', loop: action == 'loop');
  }

  Widget _previewContent(
    NotebookEntry e,
    void Function(String?) choose,
    bool inline,
  ) {
    final t = Theme.of(context);
    final shortened =
        MediaQuery.sizeOf(context).height -
                MediaQuery.viewInsetsOf(context).bottom <
            540 ||
        MediaQuery.textScalerOf(context).scale(16) > 21;
    Widget scrollIfShort(Widget child) =>
        shortened ? SingleChildScrollView(child: child) : child;
    Widget excerpt(Widget child) => shortened
        ? child
        : Flexible(child: SingleChildScrollView(child: child));
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: inline
              ? double.infinity
              : MediaQuery.sizeOf(context).height * .80,
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, inline ? 20 : 0, 20, 14),
          child: scrollIfShort(
            Column(
              mainAxisSize: inline && !shortened
                  ? MainAxisSize.max
                  : MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    if (inline) ...[
                      SizedBox(
                        width: 51,
                        height: 74,
                        child: FittedBox(child: ShelfCover(book: e.item)),
                      ),
                      const SizedBox(width: 14),
                    ],
                    Expanded(
                      child: Text(
                        e.item.title,
                        style: t.textTheme.titleLarge?.copyWith(
                          fontFamily: 'ReaderSerif',
                          fontWeight: FontWeight.bold,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (!saved && e.edition.store != null)
                      IconButton(
                        tooltip: 'Save highlight',
                        onPressed: () => choose('save'),
                        icon: const Icon(Icons.bookmark_add_outlined),
                      ),
                    IconButton(
                      tooltip: 'Close preview',
                      onPressed: () => choose(null),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                if (inline) const SizedBox(height: 14),
                Text(
                  e.chapter,
                  style: t.textTheme.labelLarge?.copyWith(
                    color: t.colorScheme.primary,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (e.mark != null)
                  Wrap(
                    spacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      TextButton.icon(
                        onPressed: () => choose('edit'),
                        icon: const Icon(Icons.edit_note_rounded),
                        label: Text(e.note.isEmpty ? 'Add note' : 'Edit note'),
                      ),
                      IconButton(
                        tooltip: e.pinned ? 'Unpin passage' : 'Pin passage',
                        onPressed: () => choose('pin'),
                        icon: Icon(
                          e.pinned ? Icons.push_pin : Icons.push_pin_outlined,
                        ),
                      ),
                      IconButton(
                        tooltip: e.favorite
                            ? 'Remove favorite'
                            : 'Favorite passage',
                        onPressed: () => choose('star'),
                        icon: Icon(
                          e.favorite
                              ? Icons.star_rounded
                              : Icons.star_outline_rounded,
                        ),
                      ),
                    ],
                  ),
                const Divider(height: 18),
                excerpt(
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (e.hit != null)
                        _quote(e, full: true)
                      else
                        Text(_stamp(e)),
                      if (e.note.isNotEmpty)
                        Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(top: 18),
                          padding: const EdgeInsets.all(15),
                          decoration: BoxDecoration(
                            color: t.colorScheme.primary.withValues(
                              alpha: .075,
                            ),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: SelectableText(
                            e.note,
                            style: t.textTheme.bodyMedium?.copyWith(
                              height: 1.45,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (e.hit != null)
                      FilledButton.icon(
                        onPressed: () => choose('read'),
                        icon: const Icon(Icons.menu_book_rounded),
                        label: const Text('Read here'),
                      ),
                    if (e.timed)
                      OutlinedButton.icon(
                        onPressed: () => choose('play'),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: const Text('Listen'),
                      ),
                    if (e.timed && e.hit != null)
                      IconButton(
                        tooltip: 'Repeat passage',
                        onPressed: () => choose('loop'),
                        icon: const Icon(Icons.repeat_rounded),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _stamp(NotebookEntry e) =>
      'File ${e.mark!.track + 1} · ${readerTime(e.mark!.ms)}';

  Widget _row(NotebookEntry e) {
    final theme = Theme.of(context), c = theme.colorScheme;
    final accent = e.highlight ? e.ink.swatch(theme.brightness) : c.primary;
    final key = keyOf(e), selected = _selection.contains(key);
    void toggle() => setState(() {
      if (!_selection.remove(key)) _selection.add(key);
    });
    final date = e.created;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: selected || identical(_detail, e)
                ? c.primary
                : c.outlineVariant.withValues(alpha: .6),
          ),
        ),
        color: selected ? c.primaryContainer : c.surfaceContainerLowest,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _selection.isEmpty ? () => _preview(e) : toggle,
          onLongPress: saved ? toggle : null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (_selection.isNotEmpty)
                      Checkbox(value: selected, onChanged: (_) => toggle()),
                    SizedBox(
                      width: 34,
                      height: 48,
                      child: FittedBox(child: ShelfCover(book: e.item)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            e.item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            [
                              e.item.author,
                              e.chapter,
                            ].where((s) => s.isNotEmpty).join('  ·  '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: c.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (saved)
                      PopupMenuButton<String>(
                        tooltip: 'Passage actions',
                        onSelected: (a) => _update(e, a),
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 'edit',
                            child: Text(
                              e.note.isEmpty
                                  ? 'Add note or tags'
                                  : 'Edit note or tags',
                            ),
                          ),
                          PopupMenuItem(
                            value: 'pin',
                            child: Text(
                              e.pinned ? 'Unpin passage' : 'Pin passage',
                            ),
                          ),
                          PopupMenuItem(
                            value: 'star',
                            child: Text(
                              e.favorite
                                  ? 'Remove favorite'
                                  : 'Favorite passage',
                            ),
                          ),
                          if (e.highlight)
                            const PopupMenuItem(
                              value: 'ink',
                              child: Text('Highlight color'),
                            ),
                          const PopupMenuItem(
                            value: 'select',
                            child: Text('Select for export'),
                          ),
                          const PopupMenuItem(
                            value: 'remove',
                            child: Text('Remove'),
                          ),
                        ],
                      )
                    else if (e.timed)
                      IconButton(
                        tooltip: 'Listen to match',
                        onPressed: () => _open(e, play: true),
                        icon: const Icon(Icons.play_circle_outline_rounded),
                      ),
                  ],
                ),
                if (e.hit != null)
                  Container(
                    margin: const EdgeInsets.fromLTRB(0, 12, 12, 0),
                    decoration: BoxDecoration(
                      border: Border(left: BorderSide(width: 3, color: accent)),
                    ),
                    padding: const EdgeInsets.only(left: 12),
                    child: _quote(e),
                  ),
                if (e.note.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(0, 10, 10, 0),
                    child: Text(
                      e.note,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                if (saved)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(0, 12, 10, 0),
                    child: Row(
                      children: [
                        Icon(
                          e.ebook
                              ? Icons.menu_book_rounded
                              : e.highlight
                              ? Icons.format_quote_rounded
                              : Icons.headphones,
                          size: 17,
                          color: accent,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            e.hit == null ? _stamp(e) : e.label,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: accent,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (e.pinned)
                          Icon(
                            Icons.push_pin_rounded,
                            size: 16,
                            color: c.primary,
                          ),
                        if (e.favorite)
                          Icon(Icons.star_rounded, size: 18, color: c.tertiary),
                        if (e.timed && e.hit != null)
                          Padding(
                            padding: const EdgeInsets.only(right: 10),
                            child: Icon(
                              Icons.graphic_eq_rounded,
                              size: 17,
                              color: c.onSurfaceVariant,
                            ),
                          ),
                        if (date != null)
                          Text(
                            MaterialLocalizations.of(context)
                                .formatShortDate(date),
                            style: theme.textTheme.bodySmall,
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _filter<T>(
    String label,
    List<T> values,
    T? selected,
    String Function(T) text,
    ValueChanged<T?> change,
  ) {
    return PopupMenuButton<int>(
      tooltip: 'Filter by $label',
      onSelected: (i) {
        change(i < 0 ? null : values[i]);
        _refresh(reset: true);
      },
      itemBuilder: (_) => [
        PopupMenuItem(value: -1, child: Text('Any ${label.toLowerCase()}')),
        for (final (i, v) in values.indexed)
          CheckedPopupMenuItem(
            value: i,
            checked: v == selected,
            child: Text(text(v), maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
      ],
      child: Chip(
        visualDensity: VisualDensity.compact,
        backgroundColor: selected == null
            ? null
            : Theme.of(context).colorScheme.secondaryContainer,
        label: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 165),
          child: Text(
            selected == null ? label : text(selected),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        avatar: const Icon(Icons.expand_more_rounded, size: 16),
      ),
    );
  }

  Widget _filters(bool wide) {
    final tags = notes.expand((n) => n.tags).toSet().toList()..sort();
    final authors =
        index.items
            .map((i) => i.author)
            .where((a) => a.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    final options = <Widget>[
      _filter<ShelfItem>(
        'Book',
        index.items,
        book,
        (b) => b.title,
        (v) => book = v,
      ),
      _filter<String>('Author', authors, author, (a) => a, (v) => author = v),
      if (saved) ...[
        _filter<PassageInk>(
          'Color',
          PassageInk.values,
          color,
          (i) => i.label,
          (v) => color = v,
        ),
        _filter<int>(
          'Date',
          [1, 7, 30, 365],
          days,
          (n) => n == 1 ? 'Today' : 'Last $n days',
          (v) => days = v,
        ),
        if (tags.isNotEmpty || tag != null)
          _filter<String>('Tag', tags, tag, (v) => '#$v', (v) => tag = v),
      ],
      if (book != null ||
          author != null ||
          color != null ||
          days != null ||
          tag != null)
        TextButton(
          onPressed: _clearFilters,
          child: const Text('Clear filters'),
        ),
    ];
    return wide
        ? Wrap(
            spacing: 7,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: options,
          )
        : SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final w in options)
                  Padding(padding: const EdgeInsets.only(right: 7), child: w),
              ],
            ),
          );
  }

  Widget _kinds(bool wide) {
    void choose(NoteKind k) {
      kind = k;
      _refresh(reset: true);
    }

    if (wide) {
      return Column(
        children: [
          for (final k in NoteKind.values)
            ListTile(
              selected: kind == k,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              selectedTileColor: Theme.of(context).colorScheme.primaryContainer,
              leading: Icon(
                [
                  Icons.bookmarks_outlined,
                  Icons.edit_note_rounded,
                  Icons.format_quote,
                  Icons.menu_book_outlined,
                  Icons.headphones,
                  Icons.push_pin_outlined,
                  Icons.star_outline_rounded,
                ][k.index],
              ),
              title: Text(_names[k.index]),
              onTap: () => choose(k),
            ),
        ],
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final k in NoteKind.values)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                showCheckmark: false,
                selected: kind == k,
                label: Text(_names[k.index]),
                onSelected: (_) => choose(k),
              ),
            ),
        ],
      ),
    );
  }

  Widget _searchBox() => TextField(
    controller: query,
    focusNode: focus,
    autofocus: !saved && !_restoring,
    maxLength: 320,
    onChanged: _input,
    onSubmitted: (v) {
      if (!saved) unawaited(index.remember(v));
      _refresh(reset: true);
    },
    textInputAction: TextInputAction.search,
    decoration: InputDecoration(
      hintText: saved ? 'Search notes and passages' : 'Search inside all books',
      counterText: '',
      prefixIcon: const Icon(Icons.search_rounded),
      isDense: true,
      filled: true,
      fillColor: Theme.of(context).colorScheme.surfaceContainerLow,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide.none,
      ),
      suffixIcon: query.text.isEmpty
          ? null
          : IconButton(
              tooltip: 'Clear query',
              onPressed: () {
                query.clear();
                _refresh(reset: true);
              },
              icon: const Icon(Icons.close_rounded),
            ),
    ),
  );
  Widget _header(bool wide) {
    final theme = Theme.of(context);
    final count = index.editions.length;
    final pending = index.editions.any(
      (e) => e.store?.status == PassageStatus.pending,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _searchBox(),
        if (!wide) ...[if (saved) _kinds(false), _filters(false)],
        if (loading) ...[
          const LinearProgressIndicator(minHeight: 2),
          const SizedBox(height: 8),
          Text(
            'Preparing library · $count of ${index.items.length} books',
            style: theme.textTheme.bodySmall,
          ),
        ],
        if (index.missed.isNotEmpty || pending)
          Text(
            index.missed.isEmpty
                ? 'Showing saved entries. Sync pending.'
                : 'Some editions are unavailable. Reopen when online to retry.',
            style: theme.textTheme.bodySmall,
          ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Text(
            !saved && query.text.isEmpty
                ? '$count ${count == 1 ? 'book' : 'books'} indexed'
                : '${results.length}${_more ? '+' : ''} ${saved
                      ? 'saved'
                      : results.length == 1
                      ? 'match'
                      : 'matches'}  ·  ${results.map((e) => e.item.key).toSet().length} of $count ${count == 1 ? 'book' : 'books'}',
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
        ),
      ],
    );
  }

  Widget _empty() {
    final t = Theme.of(context);
    if (!saved && query.text.isEmpty && index.history.isNotEmpty) {
      return Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Recent searches', style: t.textTheme.titleMedium),
              ),
              TextButton(
                onPressed: () {
                  index.remember(null);
                  _refresh();
                },
                child: const Text('Clear'),
              ),
            ],
          ),
          for (final q in index.history)
            ListTile(
              leading: const Icon(Icons.history_rounded),
              title: Text(q, maxLines: 2, overflow: TextOverflow.ellipsis),
              onTap: () {
                query.text = q;
                focus.unfocus();
                _refresh(reset: true);
              },
            ),
        ],
      );
    }
    final prompt = !saved && query.text.isEmpty;
    final noNotes = saved && notes.isEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 28),
      child: Column(
        children: [
          Icon(
            saved ? Icons.bookmarks_outlined : Icons.manage_search_rounded,
            color: t.colorScheme.primary,
            size: 40,
          ),
          const SizedBox(height: 14),
          Text(
            prompt
                ? 'Find a passage'
                : loading
                ? 'Checking books…'
                : noNotes
                ? 'Your notebook is empty'
                : 'No matches',
            textAlign: TextAlign.center,
            style: t.textTheme.headlineSmall?.copyWith(
              fontFamily: 'ReaderSerif',
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            prompt
                ? 'Enter a phrase to see it in context or hear the narration.'
                : noNotes
                ? 'Bookmark a page, highlight words or add a note in the reader. Use #tags to group notes.'
                : 'Try a shorter phrase or clear a filter.',
            textAlign: TextAlign.center,
            style: t.textTheme.bodyMedium?.copyWith(
              color: t.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  // Keep shortcuts active when the search field loses focus on a tab
  // change. A new scope keeps the mobile keyboard closed in Notebook.
  Widget _shortcuts({required Widget child}) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
            focus.requestFocus(),
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): () =>
            _select(2),
      },
      child: FocusScope(autofocus: true, child: child),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context), c = t.colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final inline = split && _detail != null;
    final wide = width >= (inline ? 1130 : 850);
    final player = widget.player?.call(context);
    final visible = results.length.clamp(0, _limit);
    return _shortcuts(
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            _selection.isNotEmpty
                ? '${_selection.length} selected'
                : saved
                ? 'Notebook'
                : 'Discover',
            style: t.textTheme.headlineSmall?.copyWith(
              fontFamily: 'ReaderSerif',
              fontWeight: FontWeight.bold,
            ),
          ),
          actions: [
            if (_selection.isNotEmpty)
              IconButton(
                tooltip: 'Clear selection',
                onPressed: () => setState(_selection.clear),
                icon: const Icon(Icons.close),
              ),
            if (wide || useReadingDesk(context))
              TextButton.icon(
                onPressed: () => _select(saved ? 1 : 2),
                icon: Icon(
                  saved ? Icons.manage_search : Icons.bookmarks_outlined,
                ),
                label: Text(saved ? 'Discover' : 'Notebook'),
              ),
            if (saved)
              PopupMenuButton<bool>(
                tooltip: 'Export notebook',
                enabled: results.isNotEmpty,
                onSelected: _export,
                icon: const Icon(Icons.ios_share_rounded),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    enabled: false,
                    child: Text(
                      _selection.isEmpty
                          ? 'Export ${results.length} filtered entries'
                          : 'Export ${_selection.length} selected',
                    ),
                  ),
                  const PopupMenuItem(value: true, child: Text('Markdown')),
                  const PopupMenuItem(value: false, child: Text('Plain text')),
                ],
              ),
          ],
        ),
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ?player,
            if (!useReadingDesk(context) &&
                MediaQuery.viewInsetsOf(context).bottom == 0)
              ShelfNavigation(index: saved ? 2 : 1, select: _select),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Row(
            children: [
              if (wide)
                SizedBox(
                  width: 244,
                  child: Material(
                    color: c.surfaceContainerLow,
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        if (saved) ...[_kinds(true), const Divider(height: 32)],
                        Text('Filter by', style: t.textTheme.titleMedium),
                        const SizedBox(height: 8),
                        _filters(true),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 880),
                    child: ListView.builder(
                      controller: scroll,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: EdgeInsets.fromLTRB(
                        wide ? 30 : 16,
                        12,
                        wide ? 30 : 16,
                        28,
                      ),
                      itemCount: visible + 2,
                      itemBuilder: (_, i) {
                        if (i == 0) return _header(wide);
                        if (i <= visible) return _row(results[i - 1]);
                        if (visible == 0) return _empty();
                        if (_more || visible < results.length) {
                          return OutlinedButton(
                            onPressed: () {
                              _limit += 50;
                              _refresh();
                            },
                            child: const Text('Show more'),
                          );
                        }
                        return const SizedBox.shrink();
                      },
                    ),
                  ),
                ),
              ),
              if (inline) ...[
                const VerticalDivider(width: 1),
                SizedBox(
                  width: (width * .40).clamp(334.0, 600.0),
                  height: double.infinity,
                  child: Material(
                    color: c.surfaceContainerLow,
                    child: KeyedSubtree(
                      key: ValueKey(_detail),
                      child: _previewContent(
                        _detail!,
                        (a) => _act(_detail!, a ?? 'close'),
                        true,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
