import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'annotations.dart';
import 'book.dart';
import 'book_search.dart';
import 'chapters.dart';
import 'library.dart';
import 'passage_store.dart';
import 'remote_library.dart';
import 'unified_shelf.dart';

class LibraryJump {
  const LibraryJump(
    this.hit, {
    this.play = false,
    this.loop = false,
    this.audio,
  });
  final BookHit? hit;
  final bool play, loop;
  final Passage? audio;
}

typedef LibraryChoice = ({ShelfItem item, LibraryJump target});

class IndexedEdition {
  IndexedEdition(this.item, this.book, this.store);
  final ShelfItem item;
  final ReaderBook book;
  final PassageStore? store;
  late final chapters = ChapterIndex(book);
  late final search = BookSearch(book);
  late final _timings = _mapCues();
  Map<String, List<BookCue>> _mapCues() {
    final map = <String, List<BookCue>>{};
    for (final cue in book.cues) {
      (map[cue.blockId] ??= []).add(cue);
    }
    return map;
  }

  bool timed(BookHit hit) {
    for (var i = hit.first; i <= hit.last; i++) {
      final b = book.blocks[i];
      final (from, to) = hit.range(i, b.text.length)!;
      if (_timings[b.id]?.any((c) => c.start < to && from < c.end) == true) {
        return true;
      }
    }
    return false;
  }

  Iterable<NotebookEntry> saved() sync* {
    for (final e in store?.entries ?? const <MapEntry<String, Passage>>[]) {
      final p = e.value;
      final index = chapters.blocks[p.block];
      yield NotebookEntry(
        this,
        index == null ? null : BookHit(index, p.start, index, p.end),
        id: e.key,
        mark: p,
      );
    }
  }
}

enum NoteKind { all, notes, highlights, ebook, audio, pinned, favorites }

class NotebookEntry {
  NotebookEntry(this.edition, this.hit, {this.id, this.mark});
  final IndexedEdition edition;
  final BookHit? hit;
  final String? id;
  final Passage? mark;
  ShelfItem get item => edition.item;
  String get note => mark?.note ?? '';
  DateTime? get created => PassageId.created(id ?? '');
  PassageInk get ink => PassageInk.ofId(id ?? '');
  bool get pinned => PassageId.pinned(id ?? '');
  bool get favorite => PassageId.favorite(id ?? '');
  bool get ebook => hit != null && PassageId.ebook(id ?? '');
  bool get highlight => mark != null && hit != null && !ebook;
  bool get timed => hit == null || edition.timed(hit!);
  String get label => mark == null
      ? 'Text match'
      : ebook
      ? 'Ebook bookmark'
      : hit == null
      ? 'Audio bookmark'
      : 'Highlight';
  late final String chapter = _chapter();
  String _chapter() {
    final ch = edition.chapters;
    final n = hit != null
        ? ch.forBlock(hit!.first)
        : ch.forAudio(mark!.track, mark!.ms);
    return n == null ? 'Recording' : ch.entries[n].title;
  }

  String get excerpt {
    if (hit == null) return '';
    if (mark == null) return edition.search.snippet(hit!).$2;
    return edition.book.blocks[hit!.first].text.substring(
      mark!.start,
      mark!.end,
    );
  }

  static final _tag = RegExp(r'(?:^|\s)#([\p{L}\p{N}_-]+)', unicode: true);
  Iterable<String> get tags =>
      _tag.allMatches(note).map((m) => m[1]!.toLowerCase());
  bool matches(
    RegExp? pattern,
    NoteKind kind, {
    PassageInk? color,
    String? tag,
    DateTime? since,
  }) {
    if (color != null && (!highlight || ink != color) ||
        tag != null && !tags.contains(tag)) {
      return false;
    }
    if (since != null && (created == null || created!.isBefore(since))) {
      return false;
    }
    final matchesKind = switch (kind) {
      NoteKind.all => true,
      NoteKind.pinned => pinned,
      NoteKind.favorites => favorite,
      NoteKind.audio => hit == null,
      NoteKind.ebook => ebook,
      NoteKind.highlights => highlight,
      NoteKind.notes => note.isNotEmpty,
    };
    return matchesKind &&
        (pattern == null ||
            [
              note,
              chapter,
              item.title,
              item.author,
              excerpt,
            ].any(pattern.hasMatch));
  }
}

String exportNotebook(
  Iterable<NotebookEntry> entries, {
  required bool markdown,
}) {
  final out = StringBuffer(
    markdown ? '# DoBooks Notebook\n\n' : 'DoBooks Notebook\n\n',
  );
  for (final e in entries) {
    out.writeln(
      '${markdown ? '## ' : ''}${e.item.title}${e.item.author.isEmpty ? '' : ' — ${e.item.author}'}',
    );
    final stamp = e.created?.toIso8601String().split('T').first;
    final audio = e.hit == null
        ? ' · File ${e.mark!.track + 1} · ${Duration(milliseconds: e.mark!.ms).toString().split('.').first}'
        : '';
    out.writeln(
      '${e.chapter} · ${e.label}$audio${stamp == null ? '' : ' · $stamp'}\n',
    );
    if (e.excerpt.isNotEmpty) {
      out.writeln(
        '${markdown ? '> ' : ''}${e.excerpt.replaceAll('\n', markdown ? '\n> ' : '\n')}\n',
      );
    }
    if (e.note.isNotEmpty) out.writeln('${e.note}\n');
  }
  return out.toString();
}

/// Borrow the active reader's store. A second writer for the same edition
/// could otherwise overwrite a concurrent merge from another device.
class LibraryIndex {
  LibraryIndex(this.library, this.items, {this.active, this.borrowed});
  final BookLibrary library;
  final List<ShelfItem> items;
  final ShelfItem? active;
  final PassageStore? borrowed;
  final editions = <IndexedEdition>[];
  final missed = <ShelfItem>{};
  final _owned = <PassageStore>[];
  bool closed = false;
  File get _history =>
      File('${library.root.parent.path}/discovery-history.json');
  final history = <String>[];
  Future<void> _historyWrite = Future.value();
  Future<void> remember(String? value) {
    if (value == null) {
      history.clear();
    } else {
      final q = value.trim();
      if (q.isEmpty || q.length > 320) return Future.value();
      history.remove(q);
      history.insert(0, q);
      if (history.length > 8) history.removeLast();
    }
    _historyWrite = _historyWrite.then((_) async {
      try {
        if (history.isEmpty) {
          if (await _history.exists()) await _history.delete();
        } else {
          await _history.writeAsString(jsonEncode(history));
        }
      } on FileSystemException {
        /* History is optional. */
      }
    });
    return _historyWrite;
  }

  Future<void> load(void Function() changed) async {
    _listener = changed;
    try {
      if (await _history.length() <= 32768) {
        final raw = jsonDecode(await _history.readAsString());
        if (raw is List && history.isEmpty) {
          history.addAll(
            raw.whereType<String>().where((q) => q.length <= 320).take(8),
          );
        }
      }
    } catch (_) {
      /* An absent history never blocks a search. */
    }
    final waiting = <PassageStore>[];
    // Show stored notes and searchable editions ahead of any network waits.
    final cached = <ShelfItem>[], online = <ShelfItem>[];
    for (final item in items.where((b) => b.local == null)) {
      if (closed) return;
      final src = item.source!;
      final available = await item.remote!.cachedText(src.server, src.entry);
      (available ? cached : online).add(item);
    }
    for (final item in [
      ...items.where((i) => i.local != null),
      ...cached,
      ...online,
    ]) {
      if (closed) return;
      try {
        final same =
            active != null &&
            active!.key == item.key &&
            active!.source?.entry.revision == item.source?.entry.revision;
        final src = item.source;
        final book =
            (same ? borrowed?.book : null) ??
            item.local ??
            await item.remote!.indexBook(src!.server, src.entry);
        if (closed) return;
        PassageStore? store;
        try {
          if (same) {
            store = borrowed;
          } else {
            final sync =
                item.canSync &&
                (item.local == null ||
                    await RemoteLibrary.manifestHash(book) ==
                        src!.entry.syncManifest);
            store = await PassageStore.open(library, book, sync ? src : null);
            if (closed) {
              await store.close();
              return;
            }
            _owned.add(store);
          }
        } catch (_) {
          missed.add(item);
        }
        editions.add(IndexedEdition(item, book, store));
        if (store != null) {
          store.addListener(changed);
          if (!same && store.status == PassageStatus.pending) {
            waiting.add(store);
          }
        }
      } catch (_) {
        missed.add(item);
      }
      if (!closed) changed();
      await Future<void>.delayed(Duration.zero);
    }
    for (int i = 0; !closed && i < waiting.length; i += 3) {
      await Future.wait(waiting.skip(i).take(3).map((s) => s.sync()));
    }
  }

  Iterable<NotebookEntry> find(
    String query, {
    ShelfItem? book,
    String? author,
  }) sync* {
    for (final e in editions) {
      if (book != null && book != e.item ||
          author != null && e.item.author != author) {
        continue;
      }
      for (final hit in e.search.find(query)) {
        yield NotebookEntry(e, hit);
      }
    }
  }

  Future<void>? _closing;
  void Function()? _listener;
  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    if (closed) return;
    closed = true;
    for (final e in editions) {
      e.store?.removeListener(_listener!);
    }
    await Future.wait([
      _historyWrite,
      for (final store in _owned) store.close(),
    ]);
  }
}
