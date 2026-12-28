final _apostrophe = RegExp(r"['’‘]");
final _separators = RegExp(r'[^\p{L}\p{N}\p{M}]+', unicode: true);

/// Keep non-Latin letters and numbers. Ignore case, spacing and punctuation
/// when comparing catalog names. This is a review hint, never an identity.
String catalogName(String value) {
  final lower = value.toLowerCase();
  // Avoid building RegExp matches for every title on a large shelf. The
  // common path handles Latin-1 and typographic punctuation. Defer other
  // scripts (including combining marks) to the full Unicode rules.
  StringBuffer? out;
  var from = 0;
  var space = false;
  for (int i = 0; i < lower.length; i++) {
    final c = lower.codeUnitAt(i);
    if ((c >= 97 && c <= 122) ||
        (c >= 48 && c <= 57) ||
        (c >= 192 && c <= 255 && c != 215 && c != 247) ||
        c == 170 ||
        c == 178 ||
        c == 179 ||
        c == 181 ||
        c == 185 ||
        c == 186 ||
        (c >= 188 && c <= 190)) {
      if (space) {
        if (out!.isNotEmpty) out.write(' ');
        space = false;
      }
      continue;
    }
    if (c > 255 && (c < 0x2000 || c > 0x206f)) {
      return lower
          .replaceAll(_apostrophe, '')
          .replaceAll(_separators, ' ')
          .trim();
    }
    if (c == 32 && i > 0 && i + 1 < lower.length) {
      final next = lower.codeUnitAt(i + 1);
      if (!space &&
          i > from &&
          ((next >= 97 && next <= 122) || (next >= 48 && next <= 57))) {
        continue;
      }
    }
    out ??= StringBuffer();
    if (i > from) out.write(lower.substring(from, i));
    if (c != 39 && c != 0x2018 && c != 0x2019) space = true;
    from = i + 1;
  }
  if (out == null) return lower;
  if (from < lower.length) out.write(lower.substring(from));
  return out.toString();
}

/// The title and author must both match, except when comparing package IDs.
/// A title alone can match only another copy with an unspecified author.
String? bookNameKey(String title, String author) =>
    CatalogNames(title, author).key;

String? editionFamily(String title, String author) =>
    CatalogNames(title, author).family;

/// A name comparison can use both exact and edition-family keys. Normalize
/// Unicode text once even when a screen needs both sets of results.
class CatalogNames {
  CatalogNames(this.title, this.author);
  final String title, author;
  late final normalizedTitle = catalogName(title);
  late final normalizedAuthor = catalogName(author);
  late final String? key = _key();
  late final String? family = _family();

  String? _key() {
    final t = normalizedTitle;
    if (t.isEmpty || t == 'untitled' || t == 'unknown') return null;
    final a = normalizedAuthor;
    return 'name:$t/${a == 'unknown' || a == 'unknown author' ? '' : a}';
  }

  /// Keep volume numbers and ordinary text in parentheses. A family is
  /// only a suggestion and cannot identify a package for file operations.
  String? _family() {
    final writer = normalizedAuthor;
    if (writer.isEmpty || writer == 'unknown' || writer == 'unknown author') {
      return null;
    }
    var name = title.trim().replaceFirst(_editionSuffix, '').trim();
    final cut = _subtitle.firstMatch(name);
    if (cut != null) {
      final tail = catalogName(name.substring(cut.end));
      if (!_volume.hasMatch(tail)) name = name.substring(0, cut.start);
    }
    final stem = name == title ? normalizedTitle : catalogName(name);
    if (stem.length < 6 ||
        stem.runes.take(6).length < 6 ||
        stem == 'unknown' ||
        stem == 'untitled') {
      return null;
    }
    return '$stem/$writer';
  }
}

final _editionSuffix = RegExp(
  r'\s*(?:[\[(]|[-–—]\s*)(?:unabridged|abridged|re-?synced|corrected|revised|updated|illustrated|audiobook|ebook|epub|audio|digital|paperback|hardcover)(?:\s+edition)?[\])]?\s*$',
  caseSensitive: false,
);
final _subtitle = RegExp(r'[:，,：]\s+|\s+[–—]\s+');
final _volume = RegExp(
  r'\b(?:vol(?:ume)?|book|part|episode|tome|chapter|[ivx]+|one|two|three|four|five|six|seven|eight|nine|ten)\b|[0-9]',
);
