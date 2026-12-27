import 'dart:ui' show TextRange;

/// Break offsets are exclusive, in the original EPUB's UTF-16 coordinates.
/// Keep the common case linear even for books with chapter-sized paragraphs.
class PassageBreaks {
  PassageBreaks(this.text, {bool phrases = false}) {
    final punctuation = phrases ? _phrase : _sentence;
    for (final match in punctuation.allMatches(text)) {
      final at = match.start;
      final mark = text[at];
      var end = match.end;
      if (mark == '\r' || mark == '\n') {
        _ends.add(end);
        continue;
      }
      if (end < text.length &&
          at > 0 &&
          _digit(text[at - 1]) &&
          _digit(text[end]) &&
          '.,:'.contains(mark) &&
          end == at + 1) {
        continue;
      }
      while (end < text.length && _closing.contains(text[end])) {
        end++;
      }
      if (mark == '.' || mark == '…' || mark == '?' || mark == '!') {
        var next = end;
        while (next < text.length &&
            _space.hasMatch(text[next]) &&
            !'\r\n'.contains(text[next])) {
          next++;
        }
        if (next < text.length && !'\r\n'.contains(text[next])) {
          final lower = _lower.hasMatch(text[next]);
          // “Really?” she asked. / Wait... there's more.
          if (lower &&
              (end != match.end ||
                  mark == '…' ||
                  text.substring(at, match.end).startsWith('..'))) {
            continue;
          }
          if (mark == '.' &&
              match.end == at + 1 &&
              end == match.end &&
              _abbreviation(at, next, lower)) {
            continue;
          }
        }
      }
      _ends.add(end);
    }
    if (_ends.isEmpty || _ends.last != text.length) _ends.add(text.length);
  }

  final String text;
  final _ends = <int>[];
  static final _sentence = RegExp(r'[.!?…！。？]+|[\n\r]+');
  static final _phrase = RegExp(r'[.!?…！。？]+|[\n\r]+|[,;:，；：—]');
  static final _space = RegExp(r'\s', unicode: true);
  static final _lower = RegExp(r'\p{Ll}', unicode: true);
  static final _letter = RegExp(r'[A-Za-z]');
  static const _closing = '”’»"\')]}」』';
  static const _titles = {
    'dr',
    'mr',
    'mrs',
    'ms',
    'mx',
    'prof',
    'sr',
    'jr',
    'rev',
    'hon',
    'st',
    'gen',
    'capt',
    'lt',
    'col',
    'sgt',
    'fr',
    'fig',
    'vol',
  };
  static bool _digit(String s) =>
      s.codeUnitAt(0) >= 48 && s.codeUnitAt(0) <= 57;

  bool _abbreviation(int at, int next, bool lower) {
    var left = at;
    while (left > 0 && at - left < 10 && _letter.hasMatch(text[left - 1])) {
      left--;
    }
    if (left == at) return false;
    final token = text.substring(left, at);
    if (token.toLowerCase() == 'no') return _digit(text[next]);
    if (_titles.contains(token.toLowerCase())) return true;
    // Internal periods in e.g., U.S., domains and file names.
    if (at + 1 == next && _letter.hasMatch(text[next])) return true;
    if (token.length == 1) {
      if (left >= 2 &&
          text[left - 1] == '.' &&
          _letter.hasMatch(text[left - 2])) {
        final pair = text.substring(left - 2, at).toLowerCase();
        return lower ||
            pair == 'e.g' ||
            pair == 'i.e' ||
            (text[left - 2] == text[left - 2].toUpperCase() &&
                !const {'a.m', 'p.m'}.contains(pair) &&
                !RegExp(r'^(The|This|He|She|It|They|We|I|Then|But|And)\b')
                    .hasMatch(
                      text.substring(next, (next + 6).clamp(0, text.length)),
                    ));
      }
      if (token == token.toUpperCase() && !lower && !_digit(text[next])) {
        return true;
      }
    }
    return lower &&
        const {
          'etc',
          'vs',
          'approx',
          'dept',
          'inc',
          'jan',
          'feb',
          'mar',
          'apr',
          'jun',
          'jul',
          'aug',
          'sep',
          'oct',
          'nov',
          'dec',
        }.contains(token.toLowerCase());
  }

  int indexAt(int offset) {
    var low = 0, high = _ends.length - 1;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (_ends[middle] <= offset) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  TextRange rangeAt(int offset) {
    final index = indexAt(offset);
    var start = index == 0 ? 0 : _ends[index - 1];
    var end = _ends[index];
    while (start < end && _space.hasMatch(text[start])) {
      start++;
    }
    while (end > start && _space.hasMatch(text[end - 1])) {
      end--;
    }
    return TextRange(start: start, end: end);
  }
}
