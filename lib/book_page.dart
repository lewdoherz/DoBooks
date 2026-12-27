import 'package:flutter/material.dart';

import 'book_details.dart';
import 'bookshelf.dart';
import 'offline_rules.dart';
import 'catalog_panel.dart';
import 'catalog_search.dart';
import 'timeline.dart';
import 'unified_shelf.dart';
import 'remote_library.dart';

enum DetailAction {
  editions,
  read,
  download,
  notebook,
  readEbook,
  upload,
  compare,
  collection,
  series,
  author,
  narrator,
}

typedef DetailTarget = ({DetailAction action, ShelfItem book, String? group});

String _duration(int ms) {
  final h = ms ~/ 3600000, m = (ms ~/ 60000) % 60;
  if (h > 0) return '$h hr $m min';
  return m == 0 ? '${ms ~/ 1000} sec' : '$m min';
}

class BookPage extends StatefulWidget {
  const BookPage({
    super.key,
    required this.book,
    required this.books,
    required this.setting,
    required this.save,
    required this.edit,
    this.api,
    this.miniPlayer,
    this.onPlan,
    this.onQueue,
    this.storage,
    this.destinations = const [],
  });
  final Widget? miniPlayer;
  final DeviceStorage? storage;
  final List<RemoteServerConfig> destinations;
  final Future<void> Function()? onPlan, onQueue;
  final ShelfItem book;
  final List<ShelfItem> books;
  final LookupSetting setting;
  final Future<void> Function(BookDetails) save;
  final Future<void> Function(bool star) edit;
  final OpenLibrary? api;
  @override
  State<BookPage> createState() => _BookPageState();
}

class _BookPageState extends State<BookPage> {
  Future<void> _changePlan(Future<void> Function() change) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await change();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is FormatException ? e.message : 'Could not save the changes.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  ShelfItem get book => widget.book;
  ThemeData get theme => Theme.of(context);
  ColorScheme get colors => theme.colorScheme;
  bool busy = false;
  int searchRevision = 0;

  void _go(DetailAction action, {ShelfItem? target, String? group}) {
    if (!busy) {
      Navigator.of(
        context,
      ).pop<DetailTarget>((action: action, book: target ?? book, group: group));
    }
  }

  Future<void> _edit({bool star = false}) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final initial = (book.title, book.author);
      await widget.edit(star);
      if (initial != (book.title, book.author)) {
        searchRevision++;
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not save book details. Check available storage.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _caption(String text) => Text(
    text.toUpperCase(),
    style: theme.textTheme.labelSmall?.copyWith(
      letterSpacing: 1.6,
      fontWeight: FontWeight.bold,
      color: colors.primary,
    ),
  );

  Widget _hero(bool wide) {
    final d = book.details;
    final timeline = BookTimeline(book.durations ?? []);
    final position = timeline.positionMs(
      book.progress.track,
      book.progress.positionMs,
    );
    final total = timeline.totalMs;
    final ratio = position == null || total == null
        ? null
        : (position / total).clamp(0.0, 1.0);
    final cover = Transform.rotate(
      angle: -.036,
      child: SizedBox(
        width: wide ? 150 : 100,
        child: FittedBox(child: ShelfCover(book: book)),
      ),
    );
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _caption(
          book.finished
              ? 'Finished'
              : book.started
              ? 'In progress'
              : book.format.text
              ? 'Ready to read'
              : 'Ready to listen',
        ),
        const SizedBox(height: 8),
        Text(
          book.title,
          style: TextStyle(
            fontFamily: 'ReaderSerif',
            fontSize: wide ? 34 : 23,
            fontWeight: FontWeight.w600,
            height: 1.12,
            letterSpacing: -.4,
          ),
        ),
        if (book.author.isNotEmpty)
          InkWell(
            onTap: busy ? null : () => _go(DetailAction.author),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(
                book.author,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colors.primary,
                  decoration: TextDecoration.underline,
                  decorationColor: colors.primary.withValues(alpha: .25),
                ),
              ),
            ),
          ),
        if (d.narrator.isNotEmpty)
          InkWell(
            onTap: busy ? null : () => _go(DetailAction.narrator),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Text(
                'Read by ${d.narrator}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.primary,
                ),
              ),
            ),
          ),
      ],
    );
    final controls = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 20),
        if (book.plan.textPlace case final place?) ...[
          Row(
            children: [
              Icon(Icons.menu_book_outlined, size: 18, color: colors.tertiary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(place.label, style: theme.textTheme.labelLarge),
              ),
            ],
          ),
          const SizedBox(height: 7),
          LinearProgressIndicator(
            value: place.percent / 100,
            color: colors.tertiary,
            minHeight: 5,
            borderRadius: BorderRadius.circular(4),
            backgroundColor: colors.tertiary.withValues(alpha: .12),
          ),
          const SizedBox(height: 13),
          if (ratio != null || book.started) ...[
            Row(
              children: [
                Icon(Icons.headphones_rounded, size: 18, color: colors.primary),
                const SizedBox(width: 8),
                Text('Listening', style: theme.textTheme.labelLarge),
              ],
            ),
            const SizedBox(height: 7),
          ],
        ],
        if (ratio != null) ...[
          LinearProgressIndicator(
            value: ratio,
            minHeight: 5,
            borderRadius: BorderRadius.circular(4),
            backgroundColor: colors.primary.withValues(alpha: .12),
          ),
          const SizedBox(height: 7),
          Text(
            [
              if (book.started) '${(ratio * 100).floor()}% complete',
              if (!book.finished) '${_duration(total! - position!)} left',
              if (book.finished) _duration(total!),
            ].join('  ·  '),
            style: theme.textTheme.bodySmall,
          ),
        ] else if (book.started)
          Text(
            'Recording ${book.progress.track + 1} · ${_duration(book.progress.positionMs)} played',
          ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 10,
          runSpacing: 6,
          children: [
            FilledButton.icon(
              onPressed: busy ? null : () => _go(DetailAction.read),
              icon: Icon(
                book.format.audio
                    ? Icons.play_arrow_rounded
                    : Icons.auto_stories_rounded,
              ),
              label: Text(
                book.started || book.plan.textPlace != null
                    ? 'Resume'
                    : !book.format.text
                    ? 'Listen'
                    : !book.format.audio
                    ? 'Read'
                    : book.local == null
                    ? 'Stream'
                    : 'Read',
              ),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.link_rounded),
              label: const Text('Editions'),
              onPressed: busy ? null : () => _go(DetailAction.editions),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.bookmarks_outlined),
              label: const Text('Notebook'),
              onPressed: busy ? null : () => _go(DetailAction.notebook),
            ),
            if (book.format.text &&
                book.local == null &&
                !book.ambiguous &&
                !book.differentEdition &&
                book.source != null &&
                book.remote != null)
              OutlinedButton.icon(
                icon: Icon(
                  book.ebookOffline
                      ? Icons.menu_book_rounded
                      : Icons.download_for_offline_outlined,
                ),
                label: Text(book.ebookOffline ? 'Read offline' : 'Save ebook'),
                onPressed: busy
                    ? null
                    : book.ebookOffline
                    ? () => _go(DetailAction.readEbook)
                    : () => _changePlan(() async {
                        await book.remote!.saveEbook(
                          book.source!.server,
                          book.source!.entry,
                        );
                      }),
              ),
            for (final server in widget.destinations)
              OutlinedButton.icon(
                icon: const Icon(Icons.cloud_upload_outlined),
                label: Text('Upload to ${server.name}'),
                onPressed: busy
                    ? null
                    : () => _go(DetailAction.upload, group: server.id),
              ),
            if (book.local == null && !book.differentEdition)
              OutlinedButton.icon(
                onPressed: busy ? null : () => _go(DetailAction.download),
                icon: const Icon(Icons.download_rounded),
                label: const Text('Download'),
              ),
            if (widget.storage case final device?
                when book.source != null && book.canPlan && !device.invalid)
              OutlinedButton.icon(
                icon: Icon(
                  device.rules.pinned(book)
                      ? Icons.push_pin
                      : Icons.push_pin_outlined,
                ),
                label: Text(
                  device.rules.matchesGroup(book)
                      ? 'Kept by group'
                      : device.rules.pinned(book)
                      ? 'Unpin book'
                      : 'Keep offline',
                ),
                onPressed: busy || device.rules.matchesGroup(book)
                    ? null
                    : () => _changePlan(() async {
                        await device.save(
                          device.rules.toggle(downloadId(book)),
                        );
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                device.rules.pinned(book)
                                    ? 'Pinned on this device. Downloads follow your storage settings.'
                                    : 'Pin removed. Existing downloads are kept.',
                              ),
                            ),
                          );
                        }
                      }),
              ),
          ],
        ),
      ],
    );
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(
              colors.primary.withValues(alpha: .16),
              colors.surface,
            ),
            Color.alphaBlend(
              colors.primary.withValues(alpha: .04),
              colors.surface,
            ),
          ],
        ),
      ),
      padding: EdgeInsets.all(wide ? 30 : 18),
      child: wide
          ? Row(
              children: [
                cover,
                const SizedBox(width: 36),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [heading, controls],
                  ),
                ),
              ],
            )
          : Column(
              children: [
                Row(
                  children: [
                    cover,
                    const SizedBox(width: 20),
                    Expanded(child: heading),
                  ],
                ),
                controls,
              ],
            ),
    );
  }

  Widget _card(Widget child) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: colors.outlineVariant.withValues(alpha: .55)),
    ),
    child: Material(type: MaterialType.transparency, child: child),
  );

  Widget _row(IconData icon, String name, String value) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 19, color: colors.primary),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              Text(value, style: theme.textTheme.bodyLarge),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _library() {
    final d = book.details;
    final total = BookTimeline(book.durations ?? []).totalMs;
    final track = book.local?.tracks
        .elementAtOrNull(book.progress.track)
        ?.title;
    final source = book.source;
    final facts = [
      if (total != null) _duration(total),
      if (book.durations != null)
        '${book.durations!.length} ${book.durations!.length == 1 ? "recording" : "recordings"}',
      if (source != null)
        '${(source.entry.packageBytes / 1048576).toStringAsFixed(1)} MB',
    ];
    final original = [
      book.originalTitle,
      book.originalAuthor,
    ].where((s) => s.isNotEmpty).join(' · ');
    Widget group(String text, bool series) => ActionChip(
      avatar: Icon(
        series
            ? Icons.library_books_outlined
            : Icons.collections_bookmark_outlined,
        size: 16,
      ),
      onPressed: busy
          ? null
          : () => _go(
              series ? DetailAction.series : DetailAction.collection,
              group: series ? d.series : text,
            ),
      label: Text(text, overflow: TextOverflow.ellipsis),
    );
    return _card(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('In your library', style: theme.textTheme.titleLarge),
          if (d.series.isNotEmpty || d.collections.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Wrap(
                spacing: 7,
                runSpacing: 5,
                children: [
                  if (d.series.isNotEmpty) group(d.seriesLabel, true),
                  for (final name in d.collections) group(name, false),
                ],
              ),
            ),
          _row(
            Icons.shelves,
            'Availability',
            [
              book.location,
              if (source != null && source.server.name != book.location)
                source.server.name,
            ].join(' · '),
          ),
          _row(
            book.format.audio
                ? Icons.headphones_outlined
                : Icons.menu_book_rounded,
            'Format',
            book.format.label,
          ),
          if (facts.isNotEmpty && book.format.audio)
            _row(Icons.headphones_outlined, 'Audiobook', facts.join(' · ')),
          if (book.started && track != null && track.isNotEmpty)
            _row(Icons.bookmark_outline, 'Current recording', track),
          if (d.title != null || d.author != null)
            _row(Icons.import_contacts_outlined, 'Original details', original),
          if (d.cover != null)
            _row(Icons.image_outlined, 'Artwork', 'Custom cover'),
          if (book.syncDetails)
            _row(
              Icons.cloud_done_outlined,
              'Book details',
              book.record.pending
                  ? 'Syncs on return to the shelf'
                  : 'Shared with your online library',
            ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            icon: const Icon(Icons.edit_outlined, size: 18),
            onPressed: busy || book.detailsError ? null : _edit,
            label: Text(
              book.detailsConflict == null
                  ? 'Edit book details'
                  : 'Review edits',
            ),
          ),
        ],
      ),
    );
  }

  Widget _copies(List<ShelfItem> copies) {
    return _card(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _caption('Possible duplicates'),
          const SizedBox(height: 8),
          const Text(
            'Compare these copies before reading. Each stays in your library.',
          ),
          for (final item in copies)
            Builder(
              builder: (context) {
                final length = BookTimeline(item.durations ?? []).totalMs;
                final notes = [
                  item.id == book.id
                      ? 'Same book ID'
                      : 'Matching title and author',
                  item.location,
                  if (item.source != null &&
                      item.location != item.source!.server.name)
                    item.source!.server.name,
                  if (length != null) _duration(length),
                  if (item.details.narrator.isNotEmpty) item.details.narrator,
                  if (item.started) item.finished ? 'Finished' : 'In progress',
                ];
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: SizedBox(
                    width: 39,
                    child: FittedBox(child: ShelfCover(book: item)),
                  ),
                  title: Text(item.title),
                  subtitle: Text(notes.join(' · ')),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: busy
                      ? null
                      : () => _go(DetailAction.compare, target: item),
                );
              },
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = book.details;
    final copies = book.similar(widget.books);
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final about = Column(
      children: [
        _library(),
        if (copies.isNotEmpty) ...[const SizedBox(height: 16), _copies(copies)],
      ],
    );
    final online = _card(
      book.detailsError
          ? const Text(
              'Local details could not be loaded. Check this edition before editing.',
            )
          : book.detailsConflict != null
          ? const Text(
              'Review the competing edits before applying online suggestions.',
            )
          : CatalogPanel(
              key: ValueKey(searchRevision),
              book: book,
              setting: widget.setting,
              api: widget.api,
              save: (value) async {
                if (busy) throw StateError('Already saving');
                setState(() => busy = true);
                try {
                  await widget.save(value);
                } finally {
                  if (mounted) setState(() => busy = false);
                }
              },
            ),
    );
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        bottomNavigationBar: widget.miniPlayer,
        appBar: AppBar(
          title: const Text('Book details'),
          actions: [
            IconButton(
              tooltip: d.favorite
                  ? 'Remove from favorites'
                  : 'Add to favorites',
              onPressed: busy || book.detailsError
                  ? null
                  : () => _edit(star: true),
              icon: Icon(
                d.favorite ? Icons.star_rounded : Icons.star_outline_rounded,
                color: colors.primary,
              ),
            ),
            const SizedBox(width: 10),
          ],
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              wide ? 28 : 14,
              10,
              wide ? 28 : 14,
              32,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1020),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _hero(MediaQuery.sizeOf(context).width >= 630),
                    if (widget.onPlan != null) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          OutlinedButton.icon(
                            onPressed: busy
                                ? null
                                : () => _changePlan(widget.onPlan!),
                            icon: const Icon(Icons.bookmark_outline_rounded),
                            label: Text(
                              book.planRecord.conflict != null
                                  ? 'Review changes'
                                  : '${book.readingLabel}${book.plan.rating > 0 ? "  ·  ${book.plan.rating} ★" : ""}',
                            ),
                          ),
                          if (widget.onQueue != null)
                            OutlinedButton.icon(
                              onPressed: busy
                                  ? null
                                  : () => _changePlan(widget.onQueue!),
                              icon: Icon(
                                book.queued
                                    ? Icons.playlist_remove_rounded
                                    : Icons.playlist_add_rounded,
                              ),
                              label: Text(
                                book.queued
                                    ? 'Remove from Up Next'
                                    : 'Add to Up Next',
                              ),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 18),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final width = wide
                            ? (constraints.maxWidth - 18) / 2
                            : constraints.maxWidth;
                        return Wrap(
                          spacing: 18,
                          runSpacing: 16,
                          children: [
                            SizedBox(width: width, child: about),
                            SizedBox(width: width, child: online),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
