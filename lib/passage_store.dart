import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'annotations.dart';
import 'book.dart';
import 'library.dart';
import 'reading_sync.dart';
import 'remote_library.dart';
import 'remote_media.dart';

// Keep the 0.12 wire format. A standard 32-byte base64url ID cannot
// end in B, C or D. The final character tags a non-default ink while the
// other 42 characters remain random. Recolouring is an ordinary edit.
enum PassageInk {
  jade(''),
  rose('B'),
  sky('C'),
  violet('D');

  const PassageInk(this.tag);
  final String tag;
  String newId() {
    final id = remoteNonce();
    return tag.isEmpty ? id : id.substring(0, 42) + tag;
  }

  static PassageInk ofId(String id) =>
      switch (id.isEmpty ? '' : id[id.length - 1]) {
        'B' => rose,
        'C' => sky,
        'D' => violet,
        _ => jade,
      };
}

enum PassageStatus { local, connected, pending, syncing }

class PassageStore extends ChangeNotifier {
  final File _file;
  final SyncSource? _source;
  final ReaderBook book;
  late final _lengths = {
    for (final block in book.blocks) block.id: block.text.length,
  };
  Annotations _data = const Annotations.empty();
  final _inks = <Passage, PassageInk>{};
  PassageInk ink(Passage mark) => _inks[mark] ?? PassageInk.jade;
  final _byBlock = <String, List<Passage>>{};
  Future<void> _writes = Future.value();
  Future<void>? _sync;
  bool _closed = false, _dirty = false;
  PassageStatus status = PassageStatus.local;
  PassageStore._(this._file, this.book, this._source);

  static Directory directory(BookLibrary library) =>
      Directory(p.join(library.root.parent.path, 'passages'));
  static Future<PassageStore> open(
    BookLibrary library,
    ReaderBook book,
    SyncSource? source,
  ) async {
    final playback = RemoteLibrary.playbackSource[book];
    final digest =
        source?.entry.syncManifest ??
        playback?.entry.revision ??
        await RemoteLibrary.manifestHash(book);
    final key = sha256.convert(utf8.encode(jsonEncode([book.id, digest])));
    final store = PassageStore._(
      File(p.join(directory(library).path, '$key.json')),
      book,
      source?.entry.passages == true ? source : null,
    );
    if (await store._file.exists()) {
      final data = await read(store._file);
      store._validate(data);
      store._index(data);
    }
    if (store._source != null) store.status = PassageStatus.pending;
    return store;
  }

  static Future<Annotations> read(File file) async {
    if (await file.length() > Annotations.maxBytes) {
      throw const FormatException('Saved passages are too large.');
    }
    return Annotations.parse(jsonDecode(await file.readAsString()));
  }

  static Future<void> write(File file, Annotations data) async {
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.${remoteNonce()}.tmp');
    try {
      await tmp.writeAsString(jsonEncode(data), flush: true);
      await tmp.rename(file.path);
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }

  void _validate(Annotations data) {
    for (final mark in data.records.values.whereType<Passage>()) {
      if ((book.tracks.isNotEmpty &&
              (mark.track >= book.tracks.length ||
                  (book.tracks[mark.track].durationMs > 0 &&
                      mark.ms > book.tracks[mark.track].durationMs + 2000))) ||
          (mark.highlight && (_lengths[mark.block] ?? 0) < mark.end)) {
        throw const FormatException(
          'Saved location belongs to another edition.',
        );
      }
    }
  }

  void _index(Annotations data) {
    _data = data;
    _byBlock.clear();
    _inks.clear();
    for (final item in data.records.entries) {
      final m = item.value;
      if (m != null && m.block != null) {
        (_byBlock[m.block!] ??= []).add(m);
        _inks[m] = PassageInk.ofId(item.key);
      }
    }
  }

  List<Passage> highlights(String block) => _byBlock[block] ?? const [];
  List<MapEntry<String, Passage>> get entries =>
      [
        for (final e in _data.records.entries)
          if (e.value != null) MapEntry(e.key, e.value!),
      ]..sort((a, b) {
        final diff = a.value.track.compareTo(b.value.track);
        return diff == 0 ? a.value.ms.compareTo(b.value.ms) : diff;
      });

  Future<void> _commit(
    Annotations Function(Annotations) change, {
    bool local = true,
  }) {
    final task = _writes.then((_) async {
      final next = change(_data);
      _validate(next);
      if (jsonEncode(next) == jsonEncode(_data)) return;
      await write(_file, next);
      _index(next);
      if (local && _source != null) {
        _dirty = true;
        status = PassageStatus.pending;
      }
      if (!_closed) notifyListeners();
    });
    _writes = task.catchError((Object _) {});
    return task;
  }

  Future<void> save(Passage mark, {String? replace, PassageInk? color}) async {
    final ink = color ?? PassageInk.ofId(replace ?? '');
    await _commit((data) => data.change(ink.newId(), mark, replace: replace));
    unawaited(sync());
  }

  Future<void> saveSelection(
    List<Passage> marks, {
    PassageInk color = PassageInk.jade,
  }) async {
    await _commit(
      (data) => data.addAll({for (final mark in marks) color.newId(): mark}),
    );
    unawaited(sync());
  }

  Future<void> remove(String id) async {
    await _commit((data) => data.change(id, null));
    unawaited(sync());
  }

  Future<void> sync() {
    if (_source == null || _closed) return Future.value();
    return _sync ??= _exchange(_source).whenComplete(() {
      _sync = null;
    });
  }

  Future<void> _exchange(SyncSource source) async {
    final client = RemoteTransport.client();
    try {
      do {
        await _writes;
        _dirty = false;
        status = PassageStatus.syncing;
        if (!_closed) notifyListeners();
        final entry = source.entry;
        final result = await RemoteTransport.json(
          client,
          source.server,
          ['v1', 'books', entry.id, entry.revision, 'passages'],
          body: _data.records.isEmpty ? null : _data.toJson(),
          maximumBytes: Annotations.maxBytes,
        ).timeout(const Duration(seconds: 5));
        final incoming = Annotations.parse(result);
        await _commit((data) => data.merge(incoming), local: false);
      } while (_dirty);
      final synced = jsonEncode(_data);
      if (_data.records.isNotEmpty) {
        try {
          await File('${_file.path}.synced').writeAsString(
            sha256.convert(utf8.encode(synced)).toString(),
            flush: true,
          );
        } on FileSystemException {
          // Cleanup remains disabled for this edition without a receipt.
        }
      }
      status = _dirty ? PassageStatus.pending : PassageStatus.connected;
    } catch (_) {
      status = PassageStatus.pending;
    } finally {
      client.close(force: true);
      if (!_closed) notifyListeners();
    }
  }

  Future<void> close() async {
    _closed = true;
    await _writes;
    await _sync;
    dispose();
  }
}
