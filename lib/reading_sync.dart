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
class ReadingSync {
  final ReaderBook book;
  final BookLibrary library;
  final SyncSource source;
  final File _receipt;
  final status = ValueNotifier(SyncState.checking);
  int _version = 0;
  ReadingProgress _base = const ReadingProgress();
  ReadingProgress? _queued;
  Future<void>? _sending;
  bool _blocked = false;

  ReadingSync._(this.library, this.book, this.source, this._receipt);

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
      if (!book.isRemote) {
        final file = File(p.join(book.directory, 'book.json'));
        final digest = (await sha256.bind(file.openRead()).first).toString();
        matches.removeWhere((item) => item.entry.syncManifest != digest);
      }
      // A matching ID alone is insufficient. Never guess between two accounts.
      if (matches.length != 1) return null;
      final source = matches.single;
      final key = sha256.convert(
        utf8.encode(
          jsonEncode([
            source.server.serverId,
            source.entry.id,
            source.entry.revision,
          ]),
        ),
      );
      final receipt = File(
        p.join(library.root.parent.path, 'sync', '$key.json'),
      );
      return ReadingSync._(library, book, source, receipt);
    } on Object {
      // A damaged catalog must never prevent reading a local book.
      return null;
    }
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
        track >= book.tracks.length ||
        ms is! int ||
        ms < 0 ||
        ms > book.tracks[track].durationMs) {
      throw const FormatException('Bad sync position');
    }
    return ReadingProgress(track: track, positionMs: ms, speed: speed);
  }

  Future<Map<String, dynamic>> _exchange([ReadingProgress? value]) async {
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
                'track': value.track,
                'positionMs': value.positionMs,
              },
      ).timeout(const Duration(seconds: 3));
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
    ChoosePosition choose,
  ) async {
    try {
      if (await _receipt.exists()) {
        final saved =
            jsonDecode(await _receipt.readAsString()) as Map<String, dynamic>;
        _base = _decode(saved, local.speed);
        _version = saved['version'] as int;
      }
      final data = await _exchange();
      final online = _decode(data, local.speed);
      final version = data['version'] as int;
      final changedHere =
          !_same(local, _base) || (version == 0 && !_same(local, online));
      if (changedHere && !_same(local, online)) {
        final diverged =
            version != 0 && version != _version && !_same(online, _base);
        if (!diverged || await choose(local, online)) {
          // A choice can race another device. The server still checks version.
          _version = version;
          _base = online;
          schedule(local);
          return local;
        }
      }
      if (!_same(local, online)) {
        await library.saveProgress(book, online);
      }
      await _remember(version, online);
      status.value = SyncState.synced;
      return online;
    } on Object {
      status.value = SyncState.offline;
      return local;
    }
  }

  /// Call only after the local save succeeds. The position and last receipt
  /// survive restarts, so failed sends can be reconciled on the next open.
  void schedule(ReadingProgress value) {
    if (_blocked) return;
    if (_sending == null && _same(value, _base)) return;
    _queued = value;
    _sending ??= _drain();
  }

  Future<void> _drain() async {
    try {
      while (_queued != null) {
        final local = _queued!;
        _queued = null;
        if (_same(local, _base)) continue;
        status.value = SyncState.saving;
        try {
          final data = await _exchange(local);
          final committed = _decode(data, local.speed);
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
