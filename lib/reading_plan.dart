import 'dart:convert';

/// An edition-relative location. No screen coordinates, copied text or audio times.
class TextPlace {
  final int block, offset, chapter, percent;
  const TextPlace(
    this.block,
    this.offset, {
    this.chapter = 0,
    this.percent = 0,
  });
  factory TextPlace.parse(Object? raw) {
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('Invalid reading place.');
    }
    int number(String key, int max) {
      final n = raw[key];
      if (n is! int || n < 0 || n > max) {
        throw const FormatException('Invalid reading place.');
      }
      return n;
    }

    return TextPlace(
      number('block', 67108864),
      number('offset', 67108864),
      chapter: number('chapter', 67108864),
      percent: number('percent', 100),
    );
  }
  Map<String, int> toJson() => {
    'block': block,
    'offset': offset,
    'chapter': chapter,
    'percent': percent,
  };
  @override
  bool operator ==(Object other) =>
      other is TextPlace &&
      block == other.block &&
      offset == other.offset &&
      chapter == other.chapter &&
      percent == other.percent;
  @override
  int get hashCode => Object.hash(block, offset, chapter, percent);
  String get label => 'Chapter ${chapter + 1} · $percent% read';
}

enum ReadingStatus {
  automatic('Follow progress'),
  want('Want to read'),
  reading('Currently reading'),
  hold('On hold'),
  finished('Finished'),
  abandoned('Abandoned');

  const ReadingStatus(this.label);
  final String label;
}

/// Sparse ranks let a move change just one edition. A manual finish
/// and completion history are independent of the audio position.
class ReadingPlan {
  static const stride = 1 << 30;
  static const limit = 0x1fffffffffffff;
  final ReadingStatus status;
  final TextPlace? textPlace;
  final int? rank;
  final int rating;
  final List<int> completions;
  const ReadingPlan({
    this.status = ReadingStatus.automatic,
    this.textPlace,
    this.rank,
    this.rating = 0,
    this.completions = const [],
  });

  factory ReadingPlan.parse(Object? raw) {
    const invalid = FormatException('Invalid reading plan.');
    if (raw is! Map<String, dynamic>) throw invalid;
    final status = ReadingStatus.values
        .where((s) => s.name == (raw['status'] ?? 'automatic'))
        .firstOrNull;
    final rank = raw['rank'],
        rating = raw['rating'] ?? 0,
        dates = raw['completions'] ?? [];
    if (status == null ||
        rank != null && (rank is! int || rank > limit || rank < -limit) ||
        rating is! int ||
        rating < 0 ||
        rating > 5 ||
        dates is! List ||
        dates.length > 1000 ||
        dates.any((d) => d is! int || d < 1 || d > 253402300799999)) {
      throw invalid;
    }
    return ReadingPlan(
      status: status,
      textPlace: raw['textPlace'] == null
          ? null
          : TextPlace.parse(raw['textPlace']),
      rank: rank as int?,
      rating: rating,
      completions: List<int>.unmodifiable(dates),
    );
  }
  Map<String, dynamic> toJson() => {
    'status': status.name,
    if (textPlace != null) 'textPlace': textPlace!.toJson(),
    if (rank != null) 'rank': rank,
    if (rating != 0) 'rating': rating,
    if (completions.isNotEmpty) 'completions': completions,
  };
  bool same(ReadingPlan other) =>
      identical(this, other) || jsonEncode(this) == jsonEncode(other);
  ReadingPlan atText(TextPlace? place) => ReadingPlan(
    textPlace: place,
    status: status,
    rank: rank,
    rating: rating,
    completions: completions,
  );
  ReadingPlan place(int? value) => ReadingPlan(
    status: status,
    rank: value,
    rating: rating,
    completions: completions,
    textPlace: textPlace,
  );
  ReadingPlan rate(int stars) => ReadingPlan(
    status: status,
    rank: rank,
    rating: stars,
    completions: completions,
    textPlace: textPlace,
  );
  ReadingPlan mark(ReadingStatus value, {DateTime? now}) {
    final completed = value == ReadingStatus.finished;
    return ReadingPlan(
      status: value,
      textPlace: textPlace,
      rank: completed || value == ReadingStatus.abandoned ? null : rank,
      rating: rating,
      completions: completed && status != ReadingStatus.finished
          ? [
              ...completions.skip(completions.length >= 1000 ? 1 : 0),
              (now ?? DateTime.now()).millisecondsSinceEpoch,
            ]
          : completions,
    );
  }

  ReadingPlan get playing => switch (status) {
    ReadingStatus.want ||
    ReadingStatus.hold ||
    ReadingStatus.abandoned => mark(ReadingStatus.reading).place(null),
    _ => place(null),
  };
}

class VersionedPlan {
  final int version;
  final ReadingPlan value;
  final String? textDevice;
  final int textSavedAt;
  const VersionedPlan(
    this.version,
    this.value, {
    this.textDevice,
    this.textSavedAt = 0,
  });
  const VersionedPlan.empty() : this(0, const ReadingPlan());
  factory VersionedPlan.parse(Object? raw) {
    if (raw is! Map<String, dynamic> ||
        raw['version'] is! int ||
        raw['version'] < 0 ||
        raw['version'] >= ReadingPlan.limit) {
      throw const FormatException('Invalid reading plan version.');
    }
    return VersionedPlan(
      raw['version'] as int,
      ReadingPlan.parse(raw['value']),
      textDevice: const ['PC', 'Tablet', 'Phone'].contains(raw['textDevice'])
          ? raw['textDevice'] as String
          : null,
      textSavedAt:
          raw['textSavedAt'] is int &&
              raw['textSavedAt'] > 0 &&
              raw['textSavedAt'] <= 253402300799999
          ? raw['textSavedAt'] as int
          : 0,
    );
  }
  Map<String, dynamic> toJson() => {
    'version': version,
    'value': value.toJson(),
    if (textDevice != null) 'textDevice': textDevice,
    if (textSavedAt > 0) 'textSavedAt': textSavedAt,
  };
}
