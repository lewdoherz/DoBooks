import 'package:flutter/material.dart';

import 'book_names.dart';
import 'bookshelf.dart';
import 'editions.dart';
import 'metadata.dart';
import 'reading_sync.dart';
import 'unified_shelf.dart';

enum ReviewKind {
  matches('Possible editions', Icons.link_rounded),
  author('Missing author', Icons.person_outline_rounded),
  artwork('Missing cover', Icons.photo_outlined),
  sync('Check sync', Icons.sync_problem_outlined),
  linked('Linked', Icons.library_books_outlined);

  const ReviewKind(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// Review hints are deliberately separate from duplicate identity and sync.
/// Bucket once per title so even a large catalog needs no pairwise scan.
class LibraryReview {
  final issues = <ShelfItem, Set<ReviewKind>>{};
  final counts = {for (final k in ReviewKind.values) k: 0};
  final List<ShelfItem> books;
  LibraryReview(this.books) {
    final names = <String, List<ShelfItem>>{};
    final groups = <String, List<ShelfItem>>{};
    for (final b in books) {
      if (b.missingAuthor) {
        _add(b, ReviewKind.author);
      }
      if (b.missingCover) {
        _add(b, ReviewKind.artwork);
      }
      if (b.status == SyncState.conflict ||
          b.detailsConflict != null ||
          b.planRecord.conflict != null ||
          b.ambiguous ||
          b.differentEdition ||
          b.planError ||
          b.detailsError) {
        _add(b, ReviewKind.sync);
      }
      final family = editionFamily(b.title, b.author);
      final exact = bookNameKey(b.title, b.author);
      if (exact != null) (names[exact] ??= []).add(b);
      if (family != null) (names['family:$family'] ??= []).add(b);
      if (b.group != null) (groups[b.group!] ??= []).add(b);
    }
    for (final list in names.values) {
      if (list.length < 2 || list.every((b) => list.first.related(b))) continue;
      for (final b in list) {
        _add(b, ReviewKind.matches);
      }
    }
    for (final group in groups.values) {
      if (group.length > 1) {
        for (final b in group) {
          _add(b, ReviewKind.linked);
        }
      }
    }
  }
  void _add(ShelfItem book, ReviewKind kind) {
    if ((issues[book] ??= {}).add(kind)) counts[kind] = counts[kind]! + 1;
  }
}

typedef ReviewTarget = ({ShelfItem item, bool editions});

class LibraryReviewPage extends StatefulWidget {
  const LibraryReviewPage(
    this.review, {
    super.key,
    this.player,
    this.editMetadata,
  });
  final Future<void> Function(Set<String>)? editMetadata;
  final LibraryReview review;
  final Widget? player;
  @override
  State<LibraryReviewPage> createState() => _LibraryReviewPageState();
}

class _LibraryReviewPageState extends State<LibraryReviewPage> {
  LibraryReview? _updated;
  ReviewKind? kind;
  String query = '';
  final search = TextEditingController();
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final review = _updated ?? widget.review,
        t = Theme.of(context),
        c = t.colorScheme;
    final items = review.books.where((b) {
      final hints = review.issues[b];
      if (hints == null ||
          (kind == null
              ? hints.length == 1 && hints.contains(ReviewKind.linked)
              : !hints.contains(kind))) {
        return false;
      }
      return query.isEmpty ||
          catalogName('${b.title} ${b.author} ${b.details.narrator}')
              .contains(query);
    }).toList();
    items.sort((a, b) => a.title.compareTo(b.title));
    Widget tile(ShelfItem b) {
      final hints = review.issues[b]!;
      void go(bool editions) =>
          Navigator.pop(context, (item: b, editions: editions));
      final pair =
          hints.contains(ReviewKind.linked) ||
          hints.contains(ReviewKind.matches);
      return Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          color: c.surfaceContainerLow,
          border: Border.all(color: c.outlineVariant.withValues(alpha: .55)),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 60,
                  child: FittedBox(child: ShelfCover(book: b)),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        b.editionInfo,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: t.textTheme.labelMedium?.copyWith(
                          color: c.primary,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        b.title,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontFamily: 'ReaderSerif',
                          fontSize: 19,
                          height: 1.18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (b.author.isNotEmpty)
                        Text(
                          b.author,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 14,
              runSpacing: 6,
              children: [
                for (final h in hints)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        h.icon,
                        size: 16,
                        color: h == ReviewKind.sync ? c.error : c.primary,
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(h.label, style: t.textTheme.labelMedium),
                      ),
                    ],
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (pair)
                  FilledButton.tonal(
                    onPressed: () => go(true),
                    child: const Text('Review editions'),
                  ),
                OutlinedButton(
                  onPressed: () => go(false),
                  child: const Text('Book details'),
                ),
              ],
            ),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Library review')),
      bottomNavigationBar: widget.player,
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1150),
            child: LayoutBuilder(
              builder: (context, box) {
                final wide =
                    box.maxWidth >= 840 &&
                    MediaQuery.textScalerOf(context).scale(14) < 20;
                final columns = wide ? 2 : 1;
                return ListView.builder(
                  padding: EdgeInsets.symmetric(
                    horizontal: wide ? 28 : 16,
                    vertical: 12,
                  ),
                  itemCount: 1 + (items.length / columns).ceil(),
                  itemBuilder: (context, i) {
                    if (i == 0) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            '${review.books.length} ${review.books.length == 1 ? 'edition' : 'editions'} on your shelf',
                            style: t.textTheme.headlineSmall?.copyWith(
                              fontFamily: 'ReaderSerif',
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'Choose a filter to review your books. Missing covers use a jacket generated by DoBooks.',
                          ),
                          if (widget.editMetadata != null && items.isNotEmpty)
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                onPressed: () async {
                                  await widget.editMetadata!({
                                    for (final b in items) b.key,
                                  });
                                  if (mounted) {
                                    setState(
                                      () => _updated = LibraryReview(
                                        review.books,
                                      ),
                                    );
                                  }
                                },
                                icon: const Icon(Icons.collections_outlined),
                                label: const Text('Edit metadata & covers'),
                              ),
                            ),
                          const SizedBox(height: 14),
                          TextField(
                            controller: search,
                            onChanged: (value) =>
                                setState(() => query = catalogName(value)),
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.search_rounded),
                              hintText: 'Title, author or narrator',
                              filled: true,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(18),
                                borderSide: BorderSide.none,
                              ),
                              suffixIcon: search.text.isEmpty
                                  ? null
                                  : IconButton(
                                      tooltip: 'Clear search',
                                      onPressed: () {
                                        search.clear();
                                        setState(() => query = '');
                                      },
                                      icon: const Icon(Icons.clear),
                                    ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 9,
                            runSpacing: 6,
                            children: [
                              for (final k in ReviewKind.values)
                                FilterChip(
                                  selected: k == kind,
                                  showCheckmark: false,
                                  avatar: Icon(k.icon, size: 18),
                                  label: Text(
                                    '${k.label}  ·  ${review.counts[k]}',
                                  ),
                                  onSelected: (on) =>
                                      setState(() => kind = on ? k : null),
                                ),
                            ],
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 18),
                            child: Semantics(
                              liveRegion: true,
                              child: Text(
                                items.isEmpty
                                    ? 'No books to review here.'
                                    : '${items.length} ${items.length == 1 ? 'edition' : 'editions'}',
                                style: t.textTheme.titleMedium,
                              ),
                            ),
                          ),
                        ],
                      );
                    }
                    final first = (i - 1) * columns;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: tile(items[first])),
                          if (wide) ...[
                            const SizedBox(width: 14),
                            Expanded(
                              child: first + 1 < items.length
                                  ? tile(items[first + 1])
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
        ),
      ),
    );
  }
}
