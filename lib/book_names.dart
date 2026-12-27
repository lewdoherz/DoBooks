final _apostrophe = RegExp(r"['’‘]");
final _separators = RegExp(r'[^\p{L}\p{N}\p{M}]+', unicode: true);

/// Keep non-Latin letters and numbers. Ignore case, spacing and punctuation
/// when comparing catalog names. This is a review hint, never an identity.
String catalogName(String value) => value
    .toLowerCase()
    .replaceAll(_apostrophe, '')
    .replaceAll(_separators, ' ')
    .trim();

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
