/// Keep non-Latin letters and numbers. Ignore case, spacing and punctuation
/// when comparing catalog names. This is a review hint, never an identity.
String catalogName(String value) => value
    .toLowerCase()
    .replaceAll(RegExp(r"['’‘]"), '')
    .replaceAll(RegExp(r'[^\p{L}\p{N}\p{M}]+', unicode: true), ' ')
    .trim();

/// The title and author must both match, except when comparing package IDs.
/// A title alone can match only another copy with an unspecified author.
String? bookNameKey(String title, String author) {
  final t = catalogName(title);
  if (t.isEmpty || t == 'untitled' || t == 'unknown') return null;
  final a = catalogName(author);
  return 'name:$t/${a == 'unknown' || a == 'unknown author' ? '' : a}';
}

/// A conservative hint for separately labeled copies. Keep volume numbers,
/// languages and ordinary parenthetical title text. This never identifies a
/// package for sync, file operations or automatic merging.
String? editionFamily(String title, String author) {
  final writer = catalogName(author);
  if (writer.isEmpty || writer == 'unknown' || writer == 'unknown author') {
    return null;
  }
  var name = title.trim().replaceFirst(_editionSuffix, '').trim();
  final cut = _subtitle.firstMatch(name);
  if (cut != null) {
    final tail = catalogName(name.substring(cut.end));
    if (!_volume.hasMatch(tail)) name = name.substring(0, cut.start);
  }
  final stem = catalogName(name);
  if (stem.runes.length < 6 || stem == 'unknown' || stem == 'untitled') {
    return null;
  }
  return '$stem/$writer';
}

final _editionSuffix = RegExp(
  r'\s*(?:[\[(]|[-–—]\s*)(?:unabridged|abridged|re-?synced|corrected|revised|updated|illustrated|audiobook|ebook|epub|audio|digital|paperback|hardcover)(?:\s+edition)?[\])]?\s*$',
  caseSensitive: false,
);
final _subtitle = RegExp(r'[:，,：]\s+|\s+[–—]\s+');
final _volume = RegExp(
  r'\b(?:vol(?:ume)?|book|part|episode|tome|chapter|[ivx]+|one|two|three|four|five|six|seven|eight|nine|ten)\b|[0-9]',
);
