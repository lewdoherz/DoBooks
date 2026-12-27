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

/// The server treats passage IDs as opaque. Retain the 43-character envelope
/// and colour suffixes. A dated record contains a format marker, UTC epoch
/// milliseconds and 174 random bits. Older IDs have no reliable creation date.
class PassageId {
  static final _pattern = RegExp(r'^DB23[0-9a-z]{9}[a-zA-Z0-9_-]{29}[BCDFH]$');
  // Preserve the 0.23 envelope and colour/ebook suffix for earlier readers.
  // Tagged entries retain 132 random bits and the original creation time.
  static String _flag(String id) =>
      _pattern.hasMatch(id) && id.startsWith('-dbk24', 13) ? id[19] : '';
  static bool pinned(String id) => const {'P', 'B'}.contains(_flag(id));
  static bool favorite(String id) => const {'S', 'B'}.contains(_flag(id));
  static bool ebook(String id) => id.endsWith('F') && _pattern.hasMatch(id);
  static DateTime? created(String id) {
    if (!_pattern.hasMatch(id)) return null;
    final stamp = int.parse(id.substring(4, 13), radix: 36);
    return DateTime.fromMillisecondsSinceEpoch(stamp);
  }

  static String make({
    String? previous,
    PassageInk? ink,
    bool ebookMark = false,
    bool? pin,
    bool? star,
  }) {
    final date = created(previous ?? '') ?? DateTime.now();
    final stamp = date.millisecondsSinceEpoch.toRadixString(36).padLeft(9, '0');
    final color = ink ?? PassageInk.ofId(previous ?? '');
    // F is outside the possible last characters of a 32-byte base64url ID.
    final suffix = ebookMark || ebook(previous ?? '')
        ? 'F'
        : color.tag.isEmpty
        ? 'H'
        : color.tag;
    final top = pin ?? pinned(previous ?? '');
    final liked = star ?? favorite(previous ?? '');
    final flag = top ? (liked ? 'B' : 'P') : (liked ? 'S' : '');
    final prefix = flag.isEmpty ? '' : '-dbk24$flag';
    return 'DB23$stamp$prefix${remoteNonce().substring(0, 29 - prefix.length)}$suffix';
  }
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
  final _ebook = <Passage>{};
  bool isBookmark(Passage mark) => !mark.highlight || _ebook.contains(mark);
  String? bookmarkAt(Passage place) {
    for (final e in _data.records.entries) {
      final mark = e.value;
      if (mark == null || !isBookmark(mark)) continue;
      if (place.block != null
          ? place.block == mark.block && place.start == mark.start
          : mark.block == null &&
                mark.track == place.track &&
                mark.ms == place.ms) {
        return e.key;
      }
    }
    return null;
  }

  /// Save a short excerpt for context. Only the block and character offset
  /// determine the location. No cue is needed, even in an untimed chapter.
  Passage? page(int index, int offset) {
    for (int i = index; i < book.blocks.length; i++) {
      final b = book.blocks[i], text = b.text;
      if (text.isEmpty) continue;
      var start = i == index ? offset.clamp(0, text.length - 1) : 0;
      if (start > 0 && text.codeUnitAt(start) & 0xfc00 == 0xdc00) start--;
      var end = (start + 150).clamp(0, text.length);
      if (end < text.length && text.codeUnitAt(end) & 0xfc00 == 0xdc00) end--;
      return Passage(track: 0, ms: 0, block: b.id, start: start, end: end);
    }
    return null;
  }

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
    _ebook.clear();
    for (final item in data.records.entries) {
      final m = item.value;
      if (m != null && m.block != null) {
        if (PassageId.ebook(item.key)) {
          _ebook.add(m);
          continue;
        }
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

  // Preserve IDs, including their ink and bookmark flags. A tombstone on
  // this edition is an intentional deletion and must never be resurrected.
  Map<String, Passage> missingPassages(Map<String, Passage> incoming) => {
    for (final entry in incoming.entries)
      if (!_data.records.containsKey(entry.key)) entry.key: entry.value,
  };

  Future<void> addMissing(Map<String, Passage> incoming) =>
      _commit((data) => data.addAll(missingPassages(incoming)));

  Future<String> save(
    Passage mark, {
    String? replace,
    PassageInk? color,
    bool ebook = false,
    String? restore,
    bool? pin,
    bool? star,
  }) async {
    final id = PassageId.make(
      previous: replace ?? restore,
      ink: color,
      ebookMark: ebook,
      pin: pin,
      star: star,
    );
    await _commit((data) => data.change(id, mark, replace: replace));
    unawaited(sync());
    return id;
  }

  Future<void> saveSelection(
    List<Passage> marks, {
    PassageInk color = PassageInk.jade,
  }) async {
    await _commit(
      (data) => data.addAll({
        for (final mark in marks) PassageId.make(ink: color): mark,
      }),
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
