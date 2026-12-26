import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

/// Reconcile monotonic elapsed time with actual audio movement. Count time
/// spent listening, even on a replay, but never the distance of a seek.
class ListeningMeter {
  int? _lastTime, _lastPosition;
  double _rate = 1;
  double _credit = 0;
  int _time = 0;
  void reset() {
    _lastTime = null;
    _lastPosition = null;
    _credit = 0;
    _time = 0;
  }

  int sample({
    required int clockMs,
    required int positionMs,
    required double rate,
    required bool playing,
  }) {
    final previous = _lastPosition;
    final elapsed = clockMs - (_lastTime ?? clockMs);
    final changedRate = _rate != rate;
    _rate = rate;
    if (!playing || rate <= 0 || !rate.isFinite) {
      reset();
      return 0;
    }
    _lastTime = clockMs;
    _lastPosition = positionMs;
    if (previous == null ||
        changedRate ||
        elapsed <= 0 ||
        positionMs < previous) {
      _credit = 0;
      _time = 0;
      return 0;
    }
    final played = (positionMs - previous) / rate;
    if (played == 0 || played > elapsed + 750) {
      _credit = 0;
      _time = 0;
      return 0;
    }
    // Allow for decoder callback jitter, but never bank stalled time for later.
    _credit += played;
    _time += elapsed;
    final counted = math.min(_time, _credit.floor());
    _time = math.min(200, _time - counted);
    _credit = (_credit - counted).clamp(0, 200).toDouble();
    return counted;
  }
}

String listeningKey(String id) => sha256.convert(utf8.encode(id)).toString();
String dayKey(DateTime time) => time.toIso8601String().split('T').first;
DateTime calendarDay(DateTime time, [int daysAgo = 0]) =>
    DateTime(time.year, time.month, time.day - daysAgo);

String listeningDuration(int ms) {
  if (ms < 1000) return '0 min';
  final minutes = ms ~/ 60000;
  if (minutes == 0) return '${ms ~/ 1000} sec';
  if (minutes < 60) return '$minutes min';
  return '${minutes ~/ 60} hr ${minutes % 60} min';
}

/// One device, local calendar days, hashed IDs. Never derive usage from a
/// synced resume point or copy personal listening history into a book.
class ListeningLog {
  ListeningLog(Directory library)
    : file = File('${library.parent.path}/listening-v1.json');
  final File file;
  final _days = <String, Map<String, int>>{};
  Future<void>? _ready;
  Future<void> _writes = Future.value();
  int _version = 0, _saved = 0;
  bool failed = false;

  Future<void> load() => _ready ??= _read();

  Future<void> _read() async {
    try {
      if (!await file.exists()) return;
      if (await file.length() > 16 * 1024 * 1024) throw const FormatException();
      final raw = jsonDecode(await file.readAsString());
      if (raw is! Map<String, dynamic> ||
          raw['schema'] != 1 ||
          raw['days'] is! Map) {
        throw const FormatException();
      }
      final loaded = <String, Map<String, int>>{};
      for (final day in (raw['days'] as Map).entries) {
        final key = day.key as String;
        if (dayKey(DateTime.parse(key)) != key || day.value is! Map) {
          throw const FormatException();
        }
        final records = <String, int>{};
        for (final entry in (day.value as Map).entries) {
          final ms = entry.value;
          if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(entry.key as String) ||
              ms is! int ||
              ms < 0 ||
              ms > 172800000) {
            throw const FormatException();
          }
          records[entry.key] = ms;
        }
        loaded[key] = records;
      }
      for (final day in loaded.entries) {
        final values = _days[day.key] ??= {};
        for (final entry in day.value.entries) {
          values[entry.key] = (values[entry.key] ?? 0) + entry.value;
        }
      }
    } catch (_) {
      // Keep a damaged file intact and allow playback to continue.
      failed = true;
      _damaged = true;
    }
  }

  bool _damaged = false;
  void add(String key, int ms, DateTime end) {
    if (ms <= 0 || ms > 86400000) return;
    final midnight = calendarDay(end);
    final today = math.min(ms, end.difference(midnight).inMilliseconds);
    void append(DateTime day, int amount) {
      if (amount <= 0) return;
      final group = _days[dayKey(day)] ??= {};
      group[key] = (group[key] ?? 0) + amount;
    }

    append(end, today);
    append(calendarDay(end, 1), ms - today);
    _version++;
  }

  int day(DateTime time, {String? key}) {
    final data = _days[dayKey(time)];
    if (data == null) return 0;
    if (key != null) return data[key] ?? 0;
    return data.values.fold<int>(0, (a, b) => a + b);
  }

  Map<String, int> totals() {
    final result = <String, int>{};
    for (final d in _days.values) {
      for (final e in d.entries) {
        result[e.key] = (result[e.key] ?? 0) + e.value;
      }
    }
    return result;
  }

  int streak(DateTime now) {
    final start = day(now) > 0 ? 0 : 1;
    var count = 0;
    while (day(calendarDay(now, count + start)) > 0) {
      count++;
    }
    return count;
  }

  Future<void> flush() {
    if (_version == _saved || _damaged) return _writes;
    return _writes = _writes.then((_) async {
      await load();
      if (_saved == _version || _damaged) return;
      final version = _version;
      try {
        await file.parent.create(recursive: true);
        final temp = File('${file.path}.tmp');
        final raw = jsonEncode({'schema': 1, 'days': _days});
        if (raw.length > 16 * 1024 * 1024) throw const FormatException();
        await temp.writeAsString(raw, flush: true);
        await temp.rename(file.path);
        _saved = version;
        failed = false;
      } catch (_) {
        failed = true;
      }
    });
  }
}
