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
