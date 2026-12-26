import 'dart:convert';
import 'dart:io';

import '../listening_data.dart';
import '../activity_data.dart';
import 'auth.dart';
import 'library_index.dart';

/// Called on the same serialized write queue as positions and annotations.
/// A retry or a late request can only increase a device's daily counter.
/// Only the sum from *other* devices goes back to the requesting player.
Future<Map<String, dynamic>?> exchangeListening(
  File file,
  LibraryIndex index,
  Object? body,
  bool Function() authorized,
) async {
  final request = listeningMap(body);
  final device = listeningDevice(request['device']);
  final updates = listeningMap(request['books']);
  if (updates.length > listeningBatch) throw const FormatException();
  final data = await _load(file);
  final books = listeningMap(data['books']);
  final totals = <String, Map<String, int>>{};
  var changed = false;
  final activity = request['activity'] == 1;
  final journal = listeningMap(data['activity'] ?? <String, dynamic>{});
  final readingTotals = <String, Map<String, ReadingDay>>{};
  final goals = listeningMap(data['goals'] ?? <String, dynamic>{});
  if (activity) {
    final changes = listeningMap(request['goals'] ?? <String, dynamic>{});
    for (final kind in activityGoals) {
      final name = kind.name;
      final goal = listeningMap(
        goals[name] ?? <String, dynamic>{'version': 0, 'minutes': 0},
      );
      final version = listeningNumber(goal['version']);
      final minutes = listeningNumber(goal['minutes'], 1440);
      if (changes.containsKey(name)) {
        final proposed = listeningMap(changes[name]);
        final value = listeningNumber(proposed['minutes'], 1440);
        if (listeningNumber(proposed['version']) == version &&
            value != minutes) {
          goal['minutes'] = value;
          goal['version'] = version + 1;
          changed = true;
        }
      }
      goals[name] = goal;
    }
    data['goals'] = goals;
    data['activity'] = journal;
  }
  final version = listeningNumber(data['version']);
  final goal = listeningNumber(data['goal'], 1440);
  if (request.containsKey('goal')) {
    final target = listeningNumber(request['goal'], 1440);
    final expected = listeningNumber(request['version']);
    if (expected == version && target != goal) {
      data['version'] = version + 1;
      data['goal'] = target;
      changed = true;
    }
  }
  for (final entry in updates.entries) {
    final update = listeningMap(entry.value);
    final incoming = listeningDays(update['days']);
    final book = index.book(entry.key);
    if (book == null ||
        book.revision != update['revision'] ||
        !await index.isCurrent(book)) {
      return null;
    }
    final devices = listeningMap(books[book.revision] ?? <String, dynamic>{});
    final saved = listeningDays(devices[device] ?? <String, dynamic>{});
    for (final e in incoming.entries) {
      if ((saved[e.key] ?? 0) < e.value) {
        saved[e.key] = e.value;
        changed = true;
      }
    }
    if (saved.isNotEmpty) {
      devices[device] = saved;
      if (devices.length > 128) throw const FormatException();
      books[book.revision] = devices;
    }
    if (activity) {
      final sources = listeningMap(
        journal[book.revision] ?? <String, dynamic>{},
      );
      final counters = readingDays(sources[device] ?? <String, dynamic>{});
      final incomingReading = readingDays(update['activity']);
      for (final e in incomingReading.entries) {
        final before = counters[e.key] ?? const ReadingDay();
        final next = before.merge(e.value);
        if (next.along > (saved[e.key] ?? 0)) {
          throw const FormatException('Overlapping time exceeds playback.');
        }
        if (before != next) {
          changed = true;
          counters[e.key] = next;
        }
      }
      if (counters.isNotEmpty) {
        if (counters.length > 20000) throw const FormatException();
        sources[device] = counters;
        if (sources.length > 128) throw const FormatException();
        journal[book.revision] = sources;
      }
      final others = readingTotals[entry.key] = {};
      for (final peer in sources.entries) {
        if (listeningDevice(peer.key) == device) continue;
        for (final day in readingDays(peer.value).entries) {
          others[day.key] = (others[day.key] ?? const ReadingDay()) + day.value;
        }
      }
    }
    final other = totals[entry.key] = {};
    for (final source in devices.entries) {
      if (listeningDevice(source.key) == device) continue;
      for (final day in listeningDays(source.value).entries) {
        other[day.key] = (other[day.key] ?? 0) + day.value;
      }
    }
  }
  if (!authorized()) return null;
  if (changed) {
    final encoded = jsonEncode(data);
    if (utf8.encode(encoded).length > listeningStoreLimit) {
      throw const FormatException();
    }
    await privateAtomicWrite(file, encoded);
  }
  return {
    'version': data['version'],
    'goal': data['goal'],
    'books': totals,
    if (activity) 'activity': readingTotals,
    if (activity) 'goals': goals,
  };
}

Future<Map<String, dynamic>> _load(File file) async {
  if (!await file.exists()) {
    return {'schema': 1, 'version': 0, 'goal': 0, 'books': <String, dynamic>{}};
  }
  if (await file.length() > listeningStoreLimit) {
    throw const FileSystemException();
  }
  final data = listeningMap(jsonDecode(await file.readAsString()));
  if (data['schema'] != 1) throw const FileSystemException();
  return data;
}
