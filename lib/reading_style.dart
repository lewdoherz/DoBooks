import 'dart:convert';

/// Shared wire format. Only these fields can cross device boundaries.
/// Playback, navigation, library settings and output latency stay local.
const maxStyles = 20;
const styleLimit = 48 * 1024;
const _choices = {
  'themeMode': ['system', 'light', 'dark'],
  'palette': ['classic', 'sepia', 'ocean', 'midnight', 'monochrome', 'oled'],
  'font': ['system', 'serif', 'sans', 'mono'],
  'wordSpacing': ['normal', 'open', 'wide'],
  'letterSpacing': ['normal', 'open', 'wide'],
  'lineSpacing': ['compact', 'standard', 'relaxed'],
  'readingWidth': ['standard', 'wide', 'full'],
  'highlightStyle': ['background', 'underline', 'text', 'none'],
  'highlightRange': ['word', 'phrase', 'sentence', 'dual'],
};
const _flags = [
  'strongText',
  'justify',
  'boldHighlight',
  'holdPassage',
  'focusParagraph',
];
const _numbers = [
  'highlightArgb',
  'paperArgb',
  'accentArgb',
  'fontSize',
  'margin',
  'paragraphGap',
];
const _styleNameLimit = 36;

bool validStyleName(String name) =>
    name.isNotEmpty &&
    name == name.trim() &&
    name.length <= _styleNameLimit &&
    !RegExp(r'[\x00-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069]').hasMatch(name);

typedef StyleMap = Map<String, dynamic>;
typedef SavedStyles = Map<String, StyleMap>;

StyleMap readStyle(Object? raw, {bool extract = false}) {
  if (raw is! StyleMap) throw const FormatException('Invalid reading style');
  final style = <String, dynamic>{};
  for (final e in _choices.entries) {
    final value = raw[e.key];
    if (!e.value.contains(value)) {
      throw const FormatException('Unknown reading choice');
    }
    style[e.key] = value;
  }
  for (final k in _flags) {
    if (raw[k] is! bool) throw const FormatException('Invalid reading switch');
    style[k] = raw[k];
  }
  for (final k in _numbers) {
    final v = raw[k];
    final valid = switch (k) {
      'fontSize' => v is num && v.isFinite && v >= 14 && v <= 40,
      'margin' => v is int && v >= 8 && v <= 48,
      'paragraphGap' => v is int && v >= 0 && v <= 32,
      _ =>
        v is int &&
            ((v == 0 && k != 'highlightArgb') ||
                (v >= 0xff000000 && v <= 0xffffffff)),
    };
    if (!valid) throw const FormatException('Invalid reading measurement');
    style[k] = k == 'fontSize' ? (v as num).toDouble() : v;
  }
  if (!extract && style.length != raw.length) {
    throw const FormatException('Unknown reading field');
  }
  return Map.unmodifiable(style);
}

SavedStyles readSavedStyles(Object? raw) {
  if (raw is! Map || raw.length > maxStyles) {
    throw const FormatException('Invalid themes');
  }
  final names = raw.keys.whereType<String>().toList()..sort();
  if (names.length != raw.length ||
      names.map((n) => n.toLowerCase()).toSet().length != names.length ||
      !names.every(validStyleName)) {
    throw const FormatException('Invalid theme name');
  }
  return Map.unmodifiable({
    for (final name in names) name: readStyle(raw[name]),
  });
}

class ReadingStyles {
  const ReadingStyles(this.active, this.saved);
  final StyleMap active;
  final SavedStyles saved;
  factory ReadingStyles.parse(Object? raw) {
    if (raw is! StyleMap || raw.length != 2) {
      throw const FormatException('Invalid style set');
    }
    return ReadingStyles(
      readStyle(raw['active']),
      readSavedStyles(raw['saved']),
    );
  }
  StyleMap toJson() => {'active': active, 'saved': saved};
  bool same(ReadingStyles? other) =>
      other != null && jsonEncode(this) == jsonEncode(other);

  /// Three-way merge independent field edits and named themes. A collision
  /// (including rename vs edit) remains pending until the reader decides.
  ReadingStyles? merge(ReadingStyles? base, ReadingStyles online) {
    if (same(online) || online.same(base)) return this;
    if (same(base)) return online;
    if (base == null) return null;
    StyleMap combine(StyleMap ancestor, StyleMap local, StyleMap remote) {
      final result = <String, dynamic>{};
      for (final k in {...ancestor.keys, ...local.keys, ...remote.keys}) {
        final changed = jsonEncode(local[k]) != jsonEncode(ancestor[k]);
        if (changed &&
            jsonEncode(remote[k]) != jsonEncode(ancestor[k]) &&
            jsonEncode(local[k]) != jsonEncode(remote[k])) {
          throw const FormatException('Competing edits');
        }
        final v = changed ? local[k] : remote[k];
        if (v != null) result[k] = v;
      }
      return result;
    }

    try {
      return ReadingStyles(
        readStyle(combine(base.active, active, online.active)),
        readSavedStyles(combine(base.saved, saved, online.saved)),
      );
    } on FormatException {
      return null;
    }
  }
}

class StyleSnapshot {
  const StyleSnapshot(this.revision, this.styles);
  static const empty = StyleSnapshot(0, null);
  final int revision;
  final ReadingStyles? styles;
  factory StyleSnapshot.parse(Object? raw) {
    if (raw is! StyleMap ||
        raw['revision'] is! int ||
        (raw['revision'] as int) < 0 ||
        (raw['revision'] as int) > 0x1fffffffffffff) {
      throw const FormatException('Invalid style revision');
    }
    final rev = raw['revision'] as int;
    if (rev == 0 && raw['styles'] == null) return empty;
    if (rev == 0) throw const FormatException();
    return StyleSnapshot(rev, ReadingStyles.parse(raw['styles']));
  }
  StyleMap toJson() => {'revision': revision, 'styles': styles?.toJson()};
}

/// A sync cursor always belongs to one library. Exclude it from backups.
class StyleLink {
  const StyleLink([this.scope = '', this.base = StyleSnapshot.empty]);
  final String scope;
  final StyleSnapshot base;
  bool get enabled => scope.isNotEmpty;
  factory StyleLink.load(Object? raw) {
    if (raw is! StyleMap ||
        raw['scope'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(raw['scope'])) {
      return const StyleLink();
    }
    return StyleLink(raw['scope'], StyleSnapshot.parse(raw['base']));
  }
  StyleMap toJson() => {'scope': scope, 'base': base.toJson()};
}
