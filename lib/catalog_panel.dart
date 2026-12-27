import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'book_details.dart';
import 'catalog_search.dart';
import 'unified_shelf.dart';

class CatalogPanel extends StatefulWidget {
  const CatalogPanel({
    super.key,
    required this.book,
    required this.setting,
    required this.save,
    this.api,
  });
  final ShelfItem book;
  final LookupSetting setting;
  final Future<void> Function(BookDetails) save;
  final OpenLibrary? api;
  @override
  State<CatalogPanel> createState() => _CatalogPanelState();
}

class _CatalogPanelState extends State<CatalogPanel> {
  late final api = widget.api ?? OpenLibrary();
  late final title = TextEditingController(text: widget.book.title);
  late final author = TextEditingController(text: widget.book.author);
  final _art = <int, Future<Uint8List>>{};
  List<CatalogWork> results = [];
  CatalogWork? work;
  List<int> images = [];
  int? choice;
  int visible = 3;
  bool auto = false,
      expanded = false,
      loading = false,
      finding = false,
      saving = false,
      setting = false;
  bool useTitle = false, useAuthor = false, more = false;
  String? error, notice;
  int generation = 0;
  bool get busy => saving || loading || finding;
  ShelfItem get book => widget.book;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final value = await widget.setting.read();
    if (!mounted || setting || expanded) return;
    setState(() => auto = value);
    if (value) await _search();
  }

  Future<void> _automatic(bool value) async {
    setState(() => setting = true);
    try {
      await widget.setting.write(value);
      if (!mounted) return;
      setState(() => auto = value);
      if (!expanded && auto) await _search();
    } catch (_) {
      if (mounted) setState(() => error = 'Could not save this preference.');
    } finally {
      if (mounted) setState(() => setting = false);
    }
  }

  @override
  void dispose() {
    api.close();
    title.dispose();
    author.dispose();
    super.dispose();
  }

  void _select(CatalogWork item) {
    work = item;
    useTitle = book.details.title == null && item.title != book.title;
    useAuthor =
        book.details.author == null &&
        item.author.isNotEmpty &&
        item.author != book.author;
    choice = null;
    visible = 3;
    images = [if (item.cover != null) item.cover!];
    more = true;
    notice = null;
    error = null;
  }

  Future<void> _search() async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    final id = ++generation;
    setState(() {
      expanded = true;
      loading = true;
      results = [];
      work = null;
      notice = null;
      error = null;
      _art.clear();
    });
    try {
      if (title.text.trim().isEmpty) {
        throw const CatalogFailure('Enter a book title.');
      }
      final hits = await api.search(title.text, author.text);
      if (!mounted || id != generation) return;
      setState(() {
        results = hits;
        if (hits.isNotEmpty) {
          _select(hits.first);
        } else {
          notice = 'No matches. Try a shorter title or leave the author blank.';
        }
      });
    } catch (e) {
      if (mounted && id == generation) {
        setState(
          () => error = e is CatalogFailure
              ? e.message
              : OpenLibrary.unavailable.message,
        );
      }
    } finally {
      if (mounted && id == generation) setState(() => loading = false);
    }
  }

  Future<void> _covers() async {
    final target = work!;
    setState(() {
      finding = true;
      error = null;
      notice = null;
    });
    try {
      final ids = await api.editions(target);
      if (!mounted || work != target) return;
      setState(() {
        if (ids.length <= images.length) {
          notice = 'No additional covers for this result.';
        }
        images = ids;
        more = false;
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => error = 'Could not load the editions. Try again shortly.',
        );
      }
    } finally {
      if (mounted) setState(() => finding = false);
    }
  }

  Future<void> _apply() async {
    final item = work!;
    setState(() {
      saving = true;
      error = null;
      notice = null;
    });
    try {
      Uint8List? art;
      final selected = choice;
      if (selected != null) {
        try {
          art = await api.image(selected, large: true);
        } catch (_) {
          if (!mounted) return;
          // The exact preview the user selected is still usable offline.
          art = await _art[selected]!;
        }
      }
      if (!mounted) return;
      final old = book.details;
      final value = BookDetails(
        editionGroup: old.editionGroup,
        title: useTitle
            ? (item.title == book.originalTitle ? null : item.title)
            : old.title,
        author: useAuthor
            ? (item.author == book.originalAuthor ? null : item.author)
            : old.author,
        cover: art ?? old.cover,
        narrator: old.narrator,
        series: old.series,
        number: old.number,
        collections: old.collections,
        favorite: old.favorite,
      );
      await widget.save(value);
      if (!mounted) return;
      setState(() {
        title.text = book.title;
        author.text = book.author;
        expanded = false;
        work = null;
        results = [];
        choice = null;
        notice = 'Saved to your shelf.';
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => error = 'Could not save the selection. Check your storage or try another cover.',
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget _thumbnail(int id) {
    final selected = choice == id;
    final colors = Theme.of(context).colorScheme;
    return FutureBuilder<Uint8List>(
      key: ValueKey(id),
      future: _art.putIfAbsent(id, () => api.image(id)),
      builder: (context, snap) {
        final available = snap.hasData;
        return Semantics(
          selected: selected,
          button: true,
          label: 'Cover ${images.indexOf(id) + 1}',
          child: InkWell(
            onTap: busy || !available
                ? null
                : () => setState(() => choice = selected ? null : id),
            child: Container(
              width: 86,
              height: 124,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(
                  width: 2,
                  color: selected ? colors.primary : Colors.transparent,
                ),
              ),
              child: available
                  ? Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.memory(snap.data!, fit: BoxFit.contain),
                        if (selected)
                          Align(
                            alignment: Alignment.bottomRight,
                            child: CircleAvatar(
                              radius: 13,
                              backgroundColor: colors.primary,
                              child: Icon(
                                Icons.check,
                                size: 17,
                                color: colors.onPrimary,
                              ),
                            ),
                          ),
                      ],
                    )
                  : snap.hasError
                  ? IconButton(
                      tooltip: 'Retry cover',
                      icon: const Icon(Icons.refresh_rounded),
                      onPressed: busy
                          ? null
                          : () => setState(() => _art.remove(id)),
                    )
                  : const Center(
                      child: SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _alternatives() async {
    final selected = await showModalBottomSheet<CatalogWork>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 18),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Text(
                'Open Library results',
                style: Theme.of(ctx).textTheme.titleLarge,
              ),
            ),
            for (final item in results)
              ListTile(
                selected: work == item,
                title: Text(item.title),
                subtitle: Text(
                  [
                    item.author,
                    item.summary,
                  ].where((s) => s.isNotEmpty).join('\n'),
                ),
                trailing: work == item
                    ? const Icon(Icons.check_circle_rounded)
                    : null,
                onTap: () => Navigator.pop(ctx, item),
              ),
          ],
        ),
      ),
    );
    if (mounted && selected != null && selected != work) {
      setState(() => _select(selected));
    }
  }

  Widget _field(
    String label,
    String value,
    String current,
    bool yes,
    ValueChanged<bool> choose,
  ) {
    final same = value == current;
    return CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      value: same || yes,
      onChanged: same || busy ? null : (v) => setState(() => choose(v!)),
      title: Text(value),
      subtitle: Text(
        same
            ? '$label matches your shelf'
            : current.isEmpty
            ? 'Add $label'
            : 'Current $label · $current',
      ),
    );
  }

  Widget _result(CatalogWork item) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 28),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              item.matches(book.title, book.author)
                  ? 'Matching details'
                  : 'Suggested details',
              style: theme.textTheme.titleMedium,
            ),
            if (results.length > 1)
              TextButton(
                onPressed: busy ? null : _alternatives,
                child: Text('See all ${results.length} results'),
              ),
          ],
        ),
        if (item.summary.isNotEmpty)
          Text(item.summary, style: theme.textTheme.bodySmall),
        _field('Title', item.title, book.title, useTitle, (b) => useTitle = b),
        if (item.author.isNotEmpty)
          _field(
            'Author',
            item.author,
            book.author,
            useAuthor,
            (b) => useAuthor = b,
          ),
        const SizedBox(height: 10),
        Text(
          choice == null ? 'Keeping your current cover' : 'New cover selected',
          style: theme.textTheme.labelLarge,
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [for (final id in images.take(visible)) _thumbnail(id)],
        ),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (more || visible < images.length)
              TextButton.icon(
                icon: const Icon(Icons.collections_outlined, size: 17),
                onPressed: busy
                    ? null
                    : more
                    ? _covers
                    : () => setState(() => visible += 3),
                label: Text(
                  finding
                      ? 'Finding covers…'
                      : images.isEmpty
                      ? 'Find covers'
                      : 'More covers',
                ),
              ),
            if (choice != null)
              TextButton(
                onPressed: busy ? null : () => setState(() => choice = null),
                child: const Text('Keep current cover'),
              ),
          ],
        ),
        if (saving) const LinearProgressIndicator(),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: busy || !useAuthor && !useTitle && choice == null
              ? null
              : _apply,
          child: Text(saving ? 'Saving…' : 'Apply selection'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(Icons.travel_explore_rounded, color: colors.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text('Open Library', style: theme.textTheme.titleLarge),
            ),
            if (expanded)
              IconButton(
                tooltip: 'Close search',
                onPressed: saving
                    ? null
                    : () => setState(() {
                        ++generation;
                        loading = false;
                        expanded = false;
                        work = null;
                        notice = null;
                        error = null;
                        title.text = book.title;
                        author.text = book.author;
                      }),
                icon: const Icon(Icons.close_rounded),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Find book details and cover art. Searches share the title and author with Open Library.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 14),
        if (!expanded)
          OutlinedButton.icon(
            icon: const Icon(Icons.search_rounded),
            label: const Text('Find online'),
            onPressed: _search,
          )
        else ...[
          TextField(
            controller: title,
            maxLength: 512,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'Search title',
              border: OutlineInputBorder(),
              counterText: '',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: author,
            maxLength: 512,
            onSubmitted: (_) => _search,
            decoration: const InputDecoration(
              labelText: 'Search author',
              border: OutlineInputBorder(),
              counterText: '',
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: busy ? null : _search,
            icon: const Icon(Icons.search_rounded),
            label: const Text('Search again'),
          ),
          if (loading) const LinearProgressIndicator(),
          if (work != null) _result(work!),
        ],
        if (error != null || notice != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              error ?? notice!,
              style: TextStyle(
                color: error != null ? colors.error : colors.primary,
              ),
            ),
          ),
        const SizedBox(height: 8),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: const Text('Automatic lookup'),
          subtitle: const Text(
            'Search when I open book details on this device. I’ll choose what to save.',
          ),
          value: auto,
          onChanged: setting || busy ? null : _automatic,
        ),
      ],
    );
  }
}
