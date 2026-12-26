import 'dart:math' as math;

import 'listening_data.dart';

enum ActivityKind { combined, reading, listening }

/// Independent, monotonic daily counters. Along is already in the audio log,
/// so the combined total is solo + listening, never reading + listening.
class ReadingDay {
  final int solo, along, words, paceMs;
  const ReadingDay({
    this.solo = 0,
    this.along = 0,
    this.words = 0,
    this.paceMs = 0,
  });
  int get reading => solo + along;
  factory ReadingDay.parse(Object? data, {bool combined = false}) {
    if (data is! List || data.length != 4) {
      throw const FormatException('Invalid activity.');
    }
    final max = 172800000 * (combined ? 128 : 1);
    final value = ReadingDay(
      solo: listeningNumber(data[0], max),
      along: listeningNumber(data[1], max),
      words: listeningNumber(data[2], max ~/ 25),
      paceMs: listeningNumber(data[3], max),
    );
    if (value.reading > max ||
        value.paceMs > value.solo ||
        value.words * 25 > value.paceMs) {
      throw const FormatException('Invalid reading time.');
    }
    return value;
  }
  List<int> toJson() => [solo, along, words, paceMs];
  ReadingDay operator +(ReadingDay other) => ReadingDay(
    solo: solo + other.solo,
    along: along + other.along,
    words: words + other.words,
    paceMs: paceMs + other.paceMs,
  );
  ReadingDay merge(ReadingDay other) => ReadingDay(
    solo: math.max(solo, other.solo),
    along: math.max(along, other.along),
    words: math.max(words, other.words),
    paceMs: math.max(paceMs, other.paceMs),
  );
  @override
  bool operator ==(Object other) =>
      other is ReadingDay &&
      solo == other.solo &&
      along == other.along &&
      words == other.words &&
      paceMs == other.paceMs;
  @override
  int get hashCode => Object.hash(solo, along, words, paceMs);
}

Map<String, ReadingDay> readingDays(Object? data, {bool combined = false}) {
  final days = listeningMap(data);
  if (days.length > 20000) throw const FormatException();
  return days.map((key, value) {
    if (key.length != 10 ||
        DateTime.tryParse(key)?.toIso8601String().split('T').first != key) {
      throw const FormatException();
    }
    return MapEntry(key, ReadingDay.parse(value, combined: combined));
  });
}

const activityGoals = [ActivityKind.reading, ActivityKind.combined];
