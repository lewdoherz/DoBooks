import 'dart:math' as math;

import 'book.dart';
import 'reading_navigation.dart';

/// Offsets point into the original UTF-16 text, even when a phrase spans
/// formatting runs, paragraph breaks, or typographic punctuation.
class BookHit {
  const BookHit(this.first, this.start, this.last, this.end);
  final int first, start, last, end;

  (int, int)? range(int block, int length) {
    if (block < first || block > last) return null;
    return (block == first ? start : 0, block == last ? end : length);
  }

  CueSpan? audio(ReaderBook book, ReadingNavigation navigation) {
    BookCue? from, to;
    for (var i = first; i <= last; i++) {
      final block = book.blocks[i];
      final (a, b) = range(i, block.text.length)!;
      final span = navigation.span(block.id, a, b);
      if (span == null) continue;
      from ??= span.first;
      to = span.last;
    }
    if (from == null || to == null) return null;
    return CueSpan(from, to);
  }
}

class BookSearch {
  BookSearch(this.book);
  final ReaderBook book;
  final _offsets = <int>[];
  // Allocated on the first search only. A newline is one UTF-16 code unit.
  late final _text = _build();

  String _build() {
    final out = StringBuffer();
    for (final block in book.blocks) {
      if (_offsets.isNotEmpty) out.write('\n');
      _offsets.add(out.length);
      out.write(block.text);
    }
    return out.toString();
  }

  int _block(int offset) {
    var lo = 0, hi = _offsets.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (_offsets[mid] <= offset) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo - 1;
  }

  static RegExp? literal(String query) {
    final clean = query.trim();
    if (clean.isEmpty || clean.length > 320) return null;
    final pieces = clean.split(RegExp(r'\s+', unicode: true));
    final pattern = pieces
        .map(
          (word) =>
              RegExp.escape(word)
                  .replaceAll(RegExp("['‘’]"), "['‘’]")
                  .replaceAll(RegExp('["“”]'), '["“”]'),
        )
        .join(r'\s+');
    return RegExp(pattern, caseSensitive: false, unicode: true);
  }

  Iterable<BookHit> find(String query) sync* {
    final pattern = literal(query);
    if (pattern == null) return;
    for (final match in pattern.allMatches(_text)) {
      final first = _block(match.start), last = _block(match.end - 1);
      yield BookHit(
        first,
        match.start - _offsets[first],
        last,
        match.end - _offsets[last],
      );
    }
  }

  (String, String, String) snippet(BookHit hit) {
    // Saved passages can be opened before the first full-text query.
    final text = _text;
    final a = _offsets[hit.first] + hit.start, b = _offsets[hit.last] + hit.end;
    int edge(int offset) {
      if (offset > 0 &&
          offset < text.length &&
          text.codeUnitAt(offset) & 0xfc00 == 0xdc00) {
        return offset - 1;
      }
      return offset;
    }

    final low = _offsets[hit.first],
        high = _offsets[hit.last] + book.blocks[hit.last].text.length;
    var from = edge(math.max(low, a - 42)), to = edge(math.min(high, b + 65));
    // Prefer a complete word on either side without copying very long words.
    final gap = RegExp(r'\s', unicode: true);
    final first = edge(math.max(low, from - 18)),
        last = edge(math.min(high, to + 18));
    while (from > first && !gap.hasMatch(text[from - 1])) {
      from--;
    }
    while (to < last && !gap.hasMatch(text[to])) {
      to++;
    }
    String part(int l, int r) =>
        text.substring(l, r).replaceAll(RegExp(r'\s+'), ' ');
    return (
      '${from > low ? '…' : ''}${part(from, a)}',
      b - a > 180 ? '${part(a, edge(a + 179))}…' : part(a, b),
      '${part(b, to)}${to < high ? '…' : ''}',
    );
  }
}

/// Keep a small window of matches in memory. Reopening the phone sheet
/// continues at the same result, even for very common words.
class SearchSession {
  SearchSession(ReaderBook book) : index = BookSearch(book);
  final BookSearch index;
  String query = '';
  final hits = <BookHit>[];
  Iterator<BookHit>? _iterator;
  BookHit? _next;
  bool get more => _next != null;
  int? selected;
  double scroll = 0;

  void search(String value) {
    if (query == value) return;
    query = value;
    scroll = 0;
    selected = null;
    hits.clear();
    final iter = _iterator = index.find(value).iterator;
    _next = iter.moveNext() ? iter.current : null;
    load();
  }

  void load() {
    final iter = _iterator;
    if (iter == null) return;
    final limit = hits.length + 75;
    while (hits.length < limit && _next != null) {
      hits.add(_next!);
      _next = iter.moveNext() ? iter.current : null;
    }
  }
}
