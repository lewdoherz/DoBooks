import 'dart:async';
import 'dart:io';

import 'book.dart';
import 'library.dart';
import 'reading_sync.dart';
import 'remote_library.dart';

enum ShelfFilter { all, inProgress, onDevice, online }

enum ShelfSort { recent, title, author }

/// Catalog records are deliberately separate from playable books. Opening a
/// stream is the only operation that fetches its manifest and creates a bridge.
class ShelfItem {
  final ReaderBook? local;
  final SyncSource? source;
  final bool ambiguous;
  final bool differentEdition;
  final RemoteLibrary? remote;
  ReadingProgress progress;
  SyncState? status;
  List<int>? durations;
  late final Future<File?> artwork = source == null || local != null
      ? Future.value()
      : remote!.covers.load(source!.server, source!.entry);

  ShelfItem({
    this.local,
    this.source,
    this.remote,
    this.ambiguous = false,
    this.differentEdition = false,
    this.progress = const ReadingProgress(),
  }) : assert(local != null || source != null),
       durations = local?.tracks.map((t) => t.durationMs).toList();

  String get id => local?.id ?? source!.entry.id;
  String get key =>
      local != null ? 'local:$id' : 'online:${source!.server.id}:$id';
  String get title => local?.title ?? source!.entry.title;
  String get author => local?.author ?? source!.entry.author;
  bool get started => progress.track > 0 || progress.positionMs > 0;
  bool get finished =>
      durations != null &&
      progress.track == durations!.length - 1 &&
      durations!.last > 0 &&
      progress.positionMs >= durations!.last;
  bool get canSync =>
      source?.entry.syncManifest != null && !ambiguous && !differentEdition;
  String get location {
    if (differentEdition) {
      return source?.entry.syncManifest == null
          ? 'Unverified edition'
          : 'Different edition';
    }
    if (ambiguous && source != null) return source!.server.name;
    if (source == null) return 'On device';
    return local == null ? 'Stream' : 'Available offline';
  }

  static List<ShelfItem> filter(
    List<ShelfItem> items,
    String query,
    ShelfFilter filter,
    ShelfSort sort,
    String? recent,
  ) {
    final terms = query.trim().toLowerCase().split(RegExp(r'\s+'));
    final visible = items.where((item) {
      final match = switch (filter) {
        ShelfFilter.all => true,
        ShelfFilter.inProgress => item.started && !item.finished,
        ShelfFilter.onDevice => item.local != null,
        ShelfFilter.online => item.source != null,
      };
      final text = '${item.title} ${item.author}'.toLowerCase();
      return match && terms.every(text.contains);
    }).toList();
    visible.sort((a, b) {
      if (sort == ShelfSort.recent) {
        if ((a.key == recent) != (b.key == recent)) {
          return a.key == recent ? -1 : 1;
        }
        if (a.started != b.started) return a.started ? -1 : 1;
      }
      if (sort == ShelfSort.author) {
        final diff = a.author.toLowerCase().compareTo(b.author.toLowerCase());
        if (diff != 0) return diff;
      }
      final diff = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      return diff != 0 ? diff : a.key.compareTo(b.key);
    });
    return visible;
  }
}

class UnifiedShelf {
  final BookLibrary library;
  UnifiedShelf(this.library);

  final _hashes = Expando<Future<String?>>();
  int _cursor = 0;
  int _epoch = 0;
  final _writes = <Future<void>>{};
  bool refreshing = false;
  bool offline = false;
  List<ShelfItem> items = [];
  String? recent;

  Future<String?> _hash(ReaderBook book) async {
    try {
      return await RemoteLibrary.manifestHash(book);
    } catch (_) {
      return null;
    }
  }

  Future<void> merge(
    List<ReaderBook> locals,
    RemoteLibrary? remote, {
    bool reload = false,
  }) async {
    final epoch = _epoch;
    final previous = {for (final item in items) item.key: item};
    final grouped = <String, List<SyncSource>>{};
    if (remote != null) {
      for (final server in remote.servers) {
        for (final entry in remote.cachedBooks(server.id)) {
          grouped.putIfAbsent(entry.id, () => []).add((
            server: server,
            entry: entry,
          ));
        }
      }
    }
    final next = <ShelfItem>[];
    final localIds = locals.map((b) => b.id).toSet();
    for (final local in locals) {
      final sources = grouped[local.id];
      SyncSource? paired;
      if (sources != null &&
          sources.length == 1 &&
          sources.single.entry.syncManifest != null &&
          await (_hashes[local] ??= _hash(local)) ==
              sources.single.entry.syncManifest) {
        paired = grouped.remove(local.id)!.single;
      }
      next.add(
        ShelfItem(
          local: local,
          source: paired,
          remote: remote,
          ambiguous: (sources?.length ?? 0) > 1,
        ),
      );
    }
    for (final group in grouped.values) {
      for (final source in group) {
        next.add(
          ShelfItem(
            source: source,
            remote: remote,
            ambiguous: group.length > 1,
            differentEdition:
                localIds.contains(source.entry.id) && group.length == 1,
          ),
        );
      }
    }
    for (final item in next) {
      if (epoch != _epoch) return;
      final old = previous[item.key];
      if (!reload &&
          old != null &&
          old.source?.entry.revision == item.source?.entry.revision &&
          old.source?.server.serverId == item.source?.server.serverId) {
        item.progress = old.progress;
        item.status = old.status;
        item.durations ??= old.durations;
      } else if (!item.differentEdition) {
        try {
          item.progress = item.local != null
              ? await library.progress(item.local!)
              : await library.savedPosition(item.id);
        } catch (_) {
          // Keep the title visible. The reader reports an invalid local save.
        }
      }
    }
    if (epoch != _epoch) return;
    if (reload || recent == null || !next.any((i) => i.key == recent)) {
      final latest = next.any((i) => i.local == null)
          ? await library.mostRecentId(next.map((i) => i.id))
          : await library.mostRecent(locals);
      if (epoch != _epoch) return;
      recent = next.where((i) => i.id == latest).firstOrNull?.key;
    }
    items = next;
  }

  /// Invalidate in-flight catalog requests before a reader or import starts.
  /// A position transaction already committing must finish before handoff.
  Future<void> suspend() async {
    _epoch++;
    refreshing = false;
    await Future.wait(_writes.toList());
  }

  Future<void> refresh(
    RemoteLibrary remote,
    List<ReaderBook> locals,
    void Function() changed,
  ) async {
    if (refreshing || remote.servers.isEmpty) return;
    final epoch = _epoch;
    bool current() => epoch == _epoch;
    refreshing = true;
    changed();
    var failed = false;
    final online = <String>{};
    try {
      for (final server in remote.servers) {
        if (!current()) return;
        try {
          await remote.refresh(server, current: current);
          online.add(server.id);
        } catch (_) {
          failed = true;
        }
      }
      if (!current()) return;
      await merge(locals, remote);
      if (!current()) return;
      changed();
      final candidates = items
          .where((i) => i.canSync && online.contains(i.source!.server.id))
          .toList();
      if (candidates.isEmpty) return;
      // Bound each pass and rotate through large catalogs, keeping the current
      // book responsive even with thousands of titles.
      final batch = <ShelfItem>{
        ...candidates.where((i) => i.key == recent),
        for (var j = 0; j < candidates.length && j < 24; j++)
          candidates[(_cursor + j) % candidates.length],
      }.toList();
      _cursor = (_cursor + 24) % candidates.length;
      final moved = <ShelfItem>[];
      Future<void> reconcile(ShelfItem item) async {
        final sync = PositionSync(library, item.source!, item.local?.tracks);
        final old = item.progress;
        final saved = item.local == null
            ? await library.savedPosition(item.id)
            : await library.progress(item.local!);
        if (!current()) return;
        final progress = await sync.resolve(saved, null, isCurrent: current);
        await sync.flush();
        if (!current()) return;
        item.status = sync.status.value;
        if (item.status == SyncState.offline) failed = true;
        item.progress = progress;
        item.durations = sync.durations;
        if (progress.track != old.track ||
            progress.positionMs != old.positionMs) {
          moved.add(item);
        }
      }

      for (var j = 0; j < batch.length && current(); j += 3) {
        final work = batch.skip(j).take(3).map(reconcile).toList();
        _writes.addAll(work);
        try {
          await Future.wait(work);
        } finally {
          _writes.removeAll(work);
        }
      }
      if (current() && moved.isNotEmpty) {
        if (moved.length == 1) {
          recent = moved.single.key;
        } else {
          recent ??= items
              .where((i) => i.started && !i.finished)
              .firstOrNull
              ?.key;
        }
      }
    } catch (_) {
      failed = true;
    } finally {
      if (current()) {
        offline = failed;
        refreshing = false;
        changed();
      }
    }
  }
}
