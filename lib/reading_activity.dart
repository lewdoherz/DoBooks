part of 'listening.dart';

/// A monotonic clock, independent of system wall-clock changes or page offsets.
class ReadingMeter {
  static const idleLimit = 120000;
  int? _last;
  int _activeUntil = 0;
  int session = 0;
  bool get running => _last != null;
  bool idle(int now) => _last != null && now > _activeUntil;
  int tick(int now, {required bool visible, bool interaction = false}) {
    final previous = _last;
    final elapsed = previous == null
        ? 0
        : math.max(0, math.min(now, _activeUntil) - previous);
    if (visible && (interaction || previous == null)) {
      _activeUntil = now + idleLimit;
    }
    _last = visible ? now : null;
    session += elapsed;
    return elapsed;
  }
}

class ActivityTotal {
  final int listening;
  final ReadingDay text;
  const ActivityTotal(this.listening, this.text);
  int forKind(ActivityKind kind) => switch (kind) {
    ActivityKind.combined => listening + text.solo,
    ActivityKind.reading => text.reading,
    ActivityKind.listening => listening,
  };
  int? get wpm => text.paceMs < 30000 || text.words < 60
      ? null
      : (60000 * text.words / text.paceMs).round().clamp(40, 900);
  ActivityTotal operator +(ActivityTotal other) =>
      ActivityTotal(listening + other.listening, text + other.text);
}

class _Goal {
  int minutes = 0, version = 0;
  String? scope;
  bool pending = false, conflict = false;
  Map<String, dynamic> toJson() => {
    'minutes': minutes,
    'version': version,
    'scope': scope,
    'pending': pending,
  };
  void load(Object? raw) {
    final data = listeningMap(raw);
    minutes = listeningNumber(data['minutes'], 1440);
    version = listeningNumber(data['version']);
    pending = data['pending'] == true;
    scope = data['scope'] as String?;
  }
}

/// Last chosen mode and local activity time are device-specific.
class RecentBook {
  final ReaderMode mode;
  final int at;
  const RecentBook(this.mode, this.at);
  Map<String, dynamic> toJson() => {'mode': mode.name, 'at': at};
}

extension ReadingActivity on ListeningLog {
  int target(ActivityKind kind) =>
      kind == ActivityKind.listening ? goal : _targets[kind]!.minutes;
  bool goalPending(ActivityKind kind) =>
      kind == ActivityKind.listening ? pendingGoal : _targets[kind]!.pending;
  bool goalChangedElsewhere(ActivityKind kind) =>
      kind == ActivityKind.listening ? goalConflict : _targets[kind]!.conflict;
  bool get summaries => _summaries;
  Future<void> setSummaries(bool enabled) async {
    await load();
    _summaries = enabled;
    _version++;
    _syncChanged();
    await flush();
  }

  Future<void> setTarget(ActivityKind kind, int minutes) async {
    if (kind == ActivityKind.listening) return setGoal(minutes);
    await load();
    _targets[kind]!
      ..minutes = listeningNumber(minutes, 1440)
      ..pending = true
      ..conflict = false;
    _version++;
    _syncChanged();
    await flush();
    onGoalChanged?.call();
  }

  RecentBook? recent(String id) => _recent[listeningKey(id)];
  Future<void> remember(String id, ReaderMode mode, {DateTime? time}) async {
    await load();
    _recent[listeningKey(id)] = RecentBook(
      mode,
      (time ?? DateTime.now()).millisecondsSinceEpoch,
    );
    _version++;
    _syncChanged();
    await flush();
  }

  void _restoreActivity(Map<String, dynamic> raw) {
    _summaries = raw['summaries'] == true;
    for (final e in listeningMap(
      raw['recent'] ?? <String, dynamic>{},
    ).entries) {
      final row = listeningMap(e.value);
      final mode = ReaderMode.values
          .where((m) => m.name == row['mode'])
          .firstOrNull;
      if (mode != null) {
        _recent[e.key] = RecentBook(
          mode,
          listeningNumber(row['at'], 253402300799999),
        );
      }
    }
    final goals = listeningMap(raw['goals'] ?? <String, dynamic>{});
    for (final k in activityGoals) {
      if (goals[k.name] != null) _targets[k]!.load(goals[k.name]);
    }
    for (final row in listeningMap(
      raw['reading'] ?? <String, dynamic>{},
    ).entries) {
      final days = _reading[row.key] ??= {};
      for (final entry in readingDays(row.value).entries) {
        days[entry.key] = (days[entry.key] ?? const ReadingDay()) + entry.value;
      }
    }
  }

  void addReading(String key, int ms, DateTime end, {bool along = false}) {
    if (ms <= 0 || ms > 86400000) return;
    final today = math.min(ms, end.difference(calendarDay(end)).inMilliseconds);
    final days = _reading[key] ??= {};
    void addPart(String day, int value) {
      if (value == 0) return;
      final before = days[day] ?? const ReadingDay();
      days[day] =
          before + (along ? ReadingDay(along: value) : ReadingDay(solo: value));
    }

    addPart(dayKey(end), today);
    addPart(dayKey(calendarDay(end, 1)), ms - today);
    _version++;
    if (!along) _syncChanged();
  }

  /// Only count uninterrupted, ordinary forward page turns. Jumps, swipes
  /// through a book, idle gaps and time already sampled cannot train the pace.
  bool recordPace(String key, int words, int elapsed, DateTime end) {
    if (elapsed < 5000 ||
        elapsed > ReadingMeter.idleLimit ||
        words < 10 ||
        words * 60000 < 40 * elapsed ||
        words * 60000 > 900 * elapsed) {
      return false;
    }
    final days = _reading[key];
    final date = dayKey(end);
    final old = days?[date];
    if (old == null || old.paceMs + elapsed > old.solo) return false;
    days![date] = old + ReadingDay(words: words, paceMs: elapsed);
    _version++;
    return true;
  }

  Map<String, int> activityByBook(ActivityKind kind) {
    final result = kind == ActivityKind.reading ? <String, int>{} : totals();
    if (kind != ActivityKind.listening) {
      for (final map in [_reading, _peerReading]) {
        for (final row in map.entries) {
          for (final value in row.value.values) {
            result[row.key] =
                (result[row.key] ?? 0) +
                (kind == ActivityKind.combined ? value.solo : value.reading);
          }
        }
      }
    }
    return result;
  }

  ActivityTotal activity({String? key, DateTime? first, DateTime? last}) {
    final start = first == null ? null : dayKey(first);
    final stop = last == null ? null : dayKey(last);
    bool include(String date) =>
        (start == null || date.compareTo(start) >= 0) &&
        (stop == null || date.compareTo(stop) <= 0);
    var audio = 0;
    var reading = const ReadingDay();
    for (final d in _days.entries) {
      if (include(d.key)) {
        audio += key == null
            ? d.value.values.fold<int>(0, (a, b) => a + b)
            : d.value[key] ?? 0;
      }
    }
    for (final d in _others.entries) {
      if (key != null && key != d.key) continue;
      for (final e in d.value.entries) {
        if (include(e.key)) audio += e.value;
      }
    }
    for (final map in [_reading, _peerReading]) {
      for (final row in map.entries) {
        if (row.key != key && key != null) continue;
        for (final entry in row.value.entries) {
          if (include(entry.key)) reading += entry.value;
        }
      }
    }
    return ActivityTotal(audio, reading);
  }

  int activityDay(DateTime date, ActivityKind kind) {
    final audio = day(date);
    if (kind == ActivityKind.listening) return audio;
    var total = kind == ActivityKind.combined ? audio : 0;
    final stamp = dayKey(date);
    for (final map in [_reading, _peerReading]) {
      for (final days in map.values) {
        final read = days[stamp];
        if (read != null) {
          total += kind == ActivityKind.combined ? read.solo : read.reading;
        }
      }
    }
    return total;
  }

  int activityStreak(DateTime now, ActivityKind kind) {
    final first = activityDay(now, kind) == 0 ? 1 : 0;
    var length = 0;
    while (activityDay(calendarDay(now, first + length), kind) > 0) {
      length++;
    }
    return length;
  }
}
