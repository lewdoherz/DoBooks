import 'dart:convert';

/// Locations use manifest offsets. No excerpts, file paths or credentials are
/// required to restore a bookmark or show a saved selection.
class Passage {
  const Passage({
    required this.track,
    required this.ms,
    this.block,
    this.start = 0,
    this.end = 0,
    this.note = '',
  });
  final int track, ms, start, end;
  final String? block;
  final String note;
  bool get highlight => block != null;
  Passage withNote(String value) => Passage(
    track: track,
    ms: ms,
    block: block,
    start: start,
    end: end,
    note: value,
  );

  factory Passage.parse(Object? data) {
    const invalid = FormatException('Invalid saved location.');
    if (data is! Map<String, dynamic>) throw invalid;
    final track = data['track'],
        ms = data['ms'],
        block = data['block'],
        start = data['start'] ?? 0,
        end = data['end'] ?? 0,
        note = data['note'] ?? '';
    if (track is! int ||
        track < 0 ||
        track >= 100000 ||
        ms is! int ||
        ms < 0 ||
        ms > 0x7fffffffffff ||
        note is! String ||
        note.length > 4000 ||
        start is! int ||
        end is! int ||
        (block == null && (start != 0 || end != 0)) ||
        (block != null &&
            (block is! String ||
                block.isEmpty ||
                block.length > 512 ||
                start < 0 ||
                end <= start ||
                end > 0x4000000))) {
      throw invalid;
    }
    return Passage(
      track: track,
      ms: ms,
      block: block as String?,
      start: start,
      end: end,
      note: note,
    );
  }
  Map<String, dynamic> toJson() => {
    'track': track,
    'ms': ms,
    if (block != null) ...{'block': block, 'start': start, 'end': end},
    if (note.isNotEmpty) 'note': note,
  };
}

/// Immutable records plus a deletion marker per removed ID. An edit replaces
/// its previous record. Two independent edits therefore preserve both notes,
/// while a stale offline copy cannot resurrect a removed highlight.
class Annotations {
  static const maxBytes = 512 * 1024;
  static final _id = RegExp(r'^[a-zA-Z0-9_-]{43}$');
  final Map<String, Passage?> records;
  const Annotations.empty() : records = const {};
  Annotations._(Map<String, Passage?> items)
    : records = Map.unmodifiable(items) {
    if (items.length > 8000 ||
        utf8.encode(jsonEncode(this)).length > maxBytes) {
      throw const FormatException(
        'Saved passages exceed this edition’s storage limit.',
      );
    }
  }
  factory Annotations.parse(Object? data) {
    if (data is! Map<String, dynamic> ||
        data['items'] is! Map<String, dynamic>) {
      throw const FormatException('Invalid saved passages.');
    }
    final items = <String, Passage?>{};
    for (final entry in (data['items'] as Map<String, dynamic>).entries) {
      if (!_id.hasMatch(entry.key)) {
        throw const FormatException('Invalid passage identifier.');
      }
      items[entry.key] = entry.value == null
          ? null
          : Passage.parse(entry.value);
    }
    return Annotations._(items);
  }
  Map<String, dynamic> toJson() => {'items': records};
  Annotations change(String id, Passage? value, {String? replace}) {
    if (!_id.hasMatch(id) ||
        (replace != null && !records.containsKey(replace))) {
      throw const FormatException('Invalid identifier.');
    }
    return Annotations._({
      ...records,
      ?replace: null,
      id: value == null ? null : Passage.parse(value.toJson()),
    });
  }

  Annotations addAll(Map<String, Passage> values) {
    return Annotations.parse({
      'items': {
        for (final e in records.entries) e.key: e.value?.toJson(),
        for (final e in values.entries) e.key: e.value.toJson(),
      },
    });
  }

  Annotations merge(Annotations other) {
    final combined = Map.of(records);
    for (final e in other.records.entries) {
      if (!combined.containsKey(e.key) || e.value == null) {
        combined[e.key] = e.value;
      } else if (combined[e.key] != null &&
          jsonEncode(combined[e.key]) != jsonEncode(e.value)) {
        throw const FormatException('Conflicting saved passage.');
      }
    }
    return Annotations._(combined);
  }
}
