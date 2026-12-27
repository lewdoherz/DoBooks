import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'book.dart';
import 'library.dart';
import 'remote_library.dart';
import 'remote_media.dart';

enum SyncState { checking, synced, offline, conflict, saving }

typedef ChoosePosition = Future<bool> Function(
  ReadingProgress device,
  ReadingProgress online,
);
typedef SyncSource = ({RemoteServerConfig server, RemoteBookEntry entry});

bool _same(ReadingProgress a, ReadingProgress b) =>
    a.track == b.track && a.positionMs == b.positionMs;

/// A reader session owns one optimistic version. Never advance that version
/// behind a playing reader after another device has changed its place.
class ReadingSync extends PositionSync {
  final ReaderBook book;
  ReadingSync._(BookLibrary library, this.book, SyncSource source)
    : super(library, source, book.tracks);

  static Future<ReadingSync?> find(BookLibrary library, ReaderBook book) async {
    try {
      final active = RemoteLibrary.playbackSource[book];
      final matches = <SyncSource>[];
      if (active != null) {
        if (active.entry.syncManifest == null) return null;
        matches.add(active);
      } else {
        if (book.isRemote) return null;
        final saved = await RemoteLibrary.open(library, catalogOnly: true);
        try {
          for (final server in saved.servers) {
            for (final entry in saved.cachedBooks(server.id)) {
              if (entry.syncManifest != null && entry.id == book.id) {
                matches.add((entry: entry, server: server));
              }
            }
          }
        } finally {
          await saved.close();
        }
      }
      if (matches.isEmpty) return null;
      if (!book.isRemote && active == null) {
        final digest = await RemoteLibrary.manifestHash(book);
        matches.removeWhere((item) => item.entry.syncManifest != digest);
      }
      // A matching ID alone is insufficient. Never guess between two accounts.
      if (matches.length != 1) return null;
      final source = matches.single;
      return ReadingSync._(library, book, source);
    } on Object {
      // A damaged catalog must never prevent reading a local book.
      return null;
    }
  }
}

/// A shelf refresh can reconcile a known edition without opening its media.
/// Until an online-only book has been validated by the reader, its position
/// is a read-only preview. No local progress is written for that preview.
class PositionSync {
  final BookLibrary library;
  final SyncSource source;
  late final File _receipt;
  final status = ValueNotifier(SyncState.checking);
  static String deviceClass = Platform.isWindows ? 'PC' : 'Phone';
  String? lastDevice;
  int savedAt = 0;

  void _origin(Map<String, dynamic> data) {
    lastDevice = const ['PC', 'Tablet', 'Phone'].contains(data['device'])
        ? data['device'] as String
        : null;
    final stamp = data['savedAt'];
    savedAt = stamp is int && stamp > 0 && stamp < 8640000000000000 ? stamp : 0;
  }

  int _version = 0;
  ReadingProgress _base = const ReadingProgress();
  ReadingProgress? _queued;
  Future<void>? _sending;
  bool _blocked = false;

  List<int>? get durations => _durations;
  List<int>? _durations;
  PositionSync(this.library, this.source, List<AudioTrack>? tracks) {
    final key = sha256.convert(
      utf8.encode(
        jsonEncode([
          source.server.serverId,
          source.entry.id,
          source.entry.revision,
        ]),
      ),
    );
    _receipt = File(p.join(library.root.parent.path, 'sync', '$key.json'));

    _durations = tracks?.map((t) => t.durationMs).toList();
  }

  ReadingProgress _decode(Map<String, dynamic> response, double speed) {
    final version = response['version'];
    if (version is! int || version < 0 || version > 0x1fffffffffffff) {
      throw const FormatException('Bad sync version');
    }
    if (version == 0) return ReadingProgress(speed: speed);
    final track = response['track'], ms = response['positionMs'];
    if (track is! int ||
        track < 0 ||
        track >= (_durations?.length ?? 100000) ||
        ms is! int ||
        ms < 0 ||
        ms > (_durations?[track] ?? 0x1fffffffffffff)) {
      throw const FormatException('Bad sync position');
    }
    return ReadingProgress(track: track, positionMs: ms, speed: speed);
  }

  Future<Map<String, dynamic>> _exchange([
    ReadingProgress? value,
    Duration timeout = const Duration(seconds: 3),
  ]) async {
    final client = RemoteTransport.client();
    try {
      final entry = source.entry;
      return await RemoteTransport.json(
        client,
        source.server,
        ['v1', 'books', entry.id, entry.revision, 'progress'],
        maximumBytes: 4096,
        body: value == null
            ? null
            : {
                'version': _version,
                'device': deviceClass,
                'track': value.track,
                'positionMs': value.positionMs,
              },
      ).timeout(timeout);
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _remember(int version, ReadingProgress position) async {
    await _receipt.parent.create(recursive: true);
    final temporary = File('${_receipt.path}.${remoteNonce()}.tmp');
    try {
      await temporary.writeAsString(
        jsonEncode({
          'version': version,
          'device': lastDevice,
          'savedAt': savedAt,
          if (_durations != null) 'durations': _durations,
          'track': position.track,
          'positionMs': position.positionMs,
        }),
        flush: true,
      );
      await temporary.rename(_receipt.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
    _base = position;
    _version = version;
  }

  /// Compare the local save with the last acknowledged position, not wall
  /// clocks or distance through the book. Deliberate rewinds must sync too.
  Future<ReadingProgress> resolve(
    ReadingProgress local,
    ChoosePosition? choose, {
    bool offline = false,
    bool Function()? isCurrent,
  }) async {
    try {
      var needsTracks = false;
      if (await _receipt.exists()) {
        final saved =
            jsonDecode(await _receipt.readAsString()) as Map<String, dynamic>;
        needsTracks = saved['durations'] == null && _durations != null;
        if (_durations == null && saved['durations'] is List) {
          _durations = (saved['durations'] as List).cast<int>();
        }
        _base = _decode(saved, local.speed);
        _origin(saved);
        _version = saved['version'] as int;
      } else if (choose != null && _durations != null) {
        await _remember(0, _base);
      }
      if (offline) {
        status.value = SyncState.offline;
        return local;
      }
      final data = await _exchange();
      if (isCurrent != null && !isCurrent()) return local;
      final online = _decode(data, local.speed);
      _origin(data);
      final version = data['version'] as int;
      final changedHere =
          !_same(local, _base) || (version == 0 && !_same(local, online));
      if (_durations == null) {
        status.value = changedHere && !_same(local, online)
            ? SyncState.conflict
            : SyncState.synced;
        return changedHere ? local : online;
      }
      if (changedHere && !_same(local, online)) {
        final diverged =
            version != 0 && version != _version && !_same(online, _base);
        if (diverged && choose == null) {
          status.value = SyncState.conflict;
          return local;
        }
        if (!diverged || await choose!(local, online)) {
          // A choice can race another device. The server still checks version.
          _version = version;
          _base = online;
          schedule(local);
          return local;
        }
      }
      if (!_same(local, online)) {
        await library.savePosition(source.entry.id, online);
      }
      if (_version != version || !_same(_base, online) || needsTracks) {
        await _remember(version, online);
      }
      status.value = SyncState.synced;
      return _same(local, online) ? local : online;
    } on Object {
      status.value = SyncState.offline;
      return local;
    }
  }

  /// Only move a paused, unmodified session. Never advance its optimistic
  /// version under a concurrent local seek, save, or active playback.
  Future<ReadingProgress?> handoff(
    ReadingProgress local,
    bool Function() idle,
  ) async {
    final expected = _version;
    bool clean() =>
        idle() &&
        !_blocked &&
        _sending == null &&
        _queued == null &&
        _version == expected &&
        _same(local, _base);
    if (!clean()) return null;
    try {
      final update = await _exchange(null, const Duration(seconds: 2));
      if (!clean()) return null;
      final next = _decode(update, local.speed);
      final version = update['version'] as int;
      if (version < expected) return null;
      if (version == expected) {
        if (_same(local, next)) status.value = SyncState.synced;
        return null;
      }
      _origin(update);
      await _remember(version, next);
      status.value = SyncState.synced;
      return _same(local, next) ? null : next;
    } catch (_) {
      if (clean()) status.value = SyncState.offline;
      return null;
    }
  }

  bool hasLocalChanges(ReadingProgress value) => !_same(value, _base);

  /// Call only after the local save succeeds. The position and last receipt
  /// survive restarts, so failed sends can be reconciled on the next open.
  void schedule(ReadingProgress value) {
    if (_blocked) return;
    if (_sending == null &&
        _same(value, _base) &&
        status.value != SyncState.offline) {
      return;
    }
    _queued = value;
    _sending ??= _drain();
  }

  Future<void> _drain() async {
    try {
      while (_queued != null) {
        final local = _queued!;
        _queued = null;
        final retry = status.value == SyncState.offline;
        final unchanged = _same(local, _base);
        if (unchanged && !retry) continue;
        status.value = unchanged ? SyncState.checking : SyncState.saving;
        try {
          // A failed initial read can leave a paused or previewing reader at
          // the last acknowledged position. Probe without publishing that
          // stale position or moving an active reader to another device's save.
          final data = await _exchange(
            unchanged ? null : local,
            Duration(seconds: retry ? 8 : 3),
          );
          final committed = _decode(data, local.speed);
          _origin(data);
          if (unchanged) {
            final version = data['version'] as int;
            if (!_same(committed, local) || version < _version) {
              _blocked = true;
              status.value = SyncState.conflict;
              return;
            }
            if (version != _version) await _remember(version, local);
            status.value = SyncState.synced;
            continue;
          }
          if (data['accepted'] == false) {
            _blocked = true;
            status.value = SyncState.conflict;
            return;
          }
          if (data['accepted'] != true ||
              !_same(committed, local) ||
              (data['version'] as int) < _version) {
            throw const FormatException('Invalid progress acknowledgment');
          }
          await _remember(data['version'] as int, local);
          status.value = SyncState.synced;
        } on Object {
          status.value = SyncState.offline;
        }
      }
    } finally {
      _sending = null;
    }
  }

  Future<void> flush() async {
    while (_sending != null) {
      await _sending;
    }
  }
}
