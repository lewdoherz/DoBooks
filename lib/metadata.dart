import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'book_details.dart';
import 'book_names.dart';
import 'catalog_search.dart';
import 'editions.dart';
import 'unified_shelf.dart';

bool _unknown(String name) =>
    const {'', 'unknown', 'unknown author'}.contains(catalogName(name));

extension MetadataGaps on ShelfItem {
  bool get missingAuthor => _unknown(author);
  bool get missingCover =>
      details.cover == null &&
      source?.entry.coverPath == null &&
      !(local?.blocks.any((b) => b.image != null) ?? false);
  bool get needsLookup =>
      (missingAuthor && details.author == null) || missingCover;
}

BookDetails _fill(
  BookDetails b, {
  String? author,
  BookDetails? series,
  Uint8List? cover,
  bool restore = false,
}) => BookDetails(
  title: b.title,
  author: author ?? b.author,
  series: series?.series ?? b.series,
  number: (series ?? b).number,
  cover: restore ? null : cover ?? b.cover,
  favorite: b.favorite,
  collections: b.collections,
  narrator: b.narrator,
  editionGroup: b.editionGroup,
);

class MetadataChange {
  final ShelfItem book;
  final BookDetails before, after;
  final String source;
  MetadataChange(this.book, this.before, this.after, this.source);
  factory MetadataChange.cover(
    ShelfItem book,
    Uint8List? image,
    String source,
  ) => MetadataChange(
    book,
    book.details,
    _fill(book.details, cover: image, restore: image == null),
    source,
  );

  bool get artwork => !listEquals(before.cover, after.cover);
  String get description => [
    if (before.author != after.author)
      'Author · ${after.author ?? book.originalAuthor}',
    if (before.series != after.series) 'Series · ${after.seriesLabel}',
    if (artwork)
      after.cover == null
          ? 'Restore original cover'
          : before.cover == null
          ? 'Add cover'
          : 'Replace cover',
  ].join('\n');

  Future<MetadataChange> apply(UnifiedShelf shelf) async {
    final live = shelf.live(book);
    if (live == null ||
        !live.canLink ||
        live.detailsKey != book.detailsKey ||
        !live.details.same(before) ||
        live.originalTitle != book.originalTitle ||
        live.originalAuthor != book.originalAuthor) {
      throw const FormatException(
        'The edition changed. Review its details again.',
      );
    }
    await shelf.saveDetails(live, after);
    return MetadataChange(live, live.details, before, 'Undo');
  }
}

/// Use unanimous linked fields first, then one exact catalog match. A failed
/// cover download must not discard a good author or local series.
Future<MetadataChange?> enrichBook(
  ShelfItem book,
  Iterable<ShelfItem> books, {
  OpenLibrary? catalog,
  bool replaceCover = false,
  bool Function()? cancelled,
}) async {
  if (!book.canLink) {
    throw const FormatException('Resolve the edition conflict first.');
  }
  final before = book.details;
  final sources = <String>[];
  var next = before;
  if (book.group != null && !replaceCover) {
    final siblings = books
        .where((b) => b != book && book.related(b) && b.canLink)
        .toList();
    final authors = {
      for (final b in siblings)
        if (!b.missingAuthor && b.author.length <= 512)
          catalogName(b.author): b.author,
    };
    final series = {
      for (final b in siblings)
        if (b.details.series.isNotEmpty)
          (b.details.series, b.details.number): b.details,
    };
    final covers = siblings.map((b) => b.details.cover).nonNulls.toList();
    next = _fill(
      next,
      author: book.missingAuthor && before.author == null && authors.length == 1
          ? authors.values.single
          : null,
      series: before.series.isEmpty && series.length == 1
          ? series.values.single
          : null,
      cover:
          book.missingCover &&
              covers.isNotEmpty &&
              covers.every((c) => listEquals(c, covers.first))
          ? covers.first
          : null,
    );
    if (!before.same(next)) sources.add('Linked editions');
  }
  final needAuthor = !replaceCover && book.missingAuthor && next.author == null;
  final needArt = replaceCover || (next.cover == null && book.missingCover);
  if (catalog != null && (needArt || needAuthor) && cancelled?.call() != true) {
    final writer = next.author ?? book.author;
    try {
      final hit = await catalog.exact(
        book.title,
        _unknown(writer) ? '' : writer,
      );
      if (hit != null && cancelled?.call() != true) {
        final previous = next;
        if (needAuthor && !_unknown(hit.author)) {
          next = _fill(next, author: hit.author);
        }
        if (needArt && hit.cover != null) {
          try {
            next = _fill(
              next,
              cover: await catalog.image(hit.cover!, large: true),
            );
          } catch (_) {
            if (next.same(before)) {
              throw const FormatException(
                'Cover unavailable. Try again later.',
              );
            }
          }
        }
        if (!next.same(previous)) sources.add('Open Library');
      }
    } on CatalogFailure {
      if (before.same(next)) rethrow;
    }
  }
  if (cancelled?.call() == true || before.same(next)) return null;
  return MetadataChange(book, before, next, sources.join(' + '));
}

/// Match only unique filenames within the selection. Two files aimed at the
/// same edition must be resolved by the user instead of relying on picker order.
Map<ShelfItem, int> matchCoverFiles(
  Iterable<ShelfItem> selected,
  List<String> filenames,
) {
  final names = <String, Set<ShelfItem>>{};
  final ids = <String, Set<ShelfItem>>{};
  for (final b in selected) {
    (ids[b.id.toLowerCase()] ??= {}).add(b);
    for (final s in [
      b.title,
      if (!b.missingAuthor) ...[
        '${b.title} ${b.author}',
        '${b.author} ${b.title}',
      ],
    ]) {
      final key = catalogName(s);
      if (key.isNotEmpty) (names[key] ??= {}).add(b);
    }
  }
  final candidates = <ShelfItem, List<int>>{};
  for (final (i, filename) in filenames.indexed) {
    final stem = p.basenameWithoutExtension(filename);
    final possible = ids[stem.toLowerCase()] ?? names[catalogName(stem)];
    if (possible != null && possible.length == 1) {
      (candidates[possible.single] ??= []).add(i);
    }
  }
  return {
    for (final e in candidates.entries)
      if (e.value.length == 1) e.key: e.value.single,
  };
}
