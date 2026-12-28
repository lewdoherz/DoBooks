import 'dart:async';
import 'dart:io';

import 'book.dart';
import 'book_details.dart';
import 'book_names.dart';
import 'details_store.dart';
import 'edition_defaults.dart';
import 'library.dart';
import 'reading_sync.dart';
import 'reading_plan.dart';
import 'plan_store.dart';
import 'remote_library.dart';

enum ShelfFilter {
  all,
  inProgress,
  onDevice,
  online,
  favorites,
  unread,
  finished,
  duplicates,
  want,
  hold,
  abandoned,
  upNext,
  ebooks,
  audiobooks,
  paired,
}

enum ShelfSort { recent, title, author, series }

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
  bool reconciled = false;
  String? lastDevice;
  int addedAt = 0;
  int savedAt = 0;
  List<int>? durations;
  late final Future<File?> artwork = source == null || local != null
      ? Future.value()
      : _artwork();
  Future<File?> _artwork() async {
    final src = source!;
    final file = remote!.savedCover(src.server, src.entry);
    if (file != null && await file.exists()) return file;
    return remote!.covers.load(src.server, src.entry);
  }

  ShelfItem({
    this.local,
    this.source,
    this.remote,
    this.ambiguous = false,
    this.differentEdition = false,
    this.progress = const ReadingProgress(),
  }) : assert(local != null || source != null),
       durations = local?.tracks.map((t) => t.durationMs).toList();

  BookFormat get format => local?.format ?? source!.entry.format;
  String get id => local?.id ?? source!.entry.id;
  late final String key = local != null
      ? 'local:$id'
      : 'online:${source!.server.id}:$id';
  PlanRecord planRecord = const PlanRecord();
  bool planError = false;
  ReadingPlan get plan => planRecord.value;
  bool get queued => plan.rank != null;
  bool get canPlan => !ambiguous && !differentEdition && !planError;
  ReadingStatus get readingStatus => plan.status != ReadingStatus.automatic
      ? plan.status
      : atEnd
      ? ReadingStatus.finished
      : started || plan.textPlace != null
      ? ReadingStatus.reading
      : ReadingStatus.automatic;
  String get readingLabel =>
      readingStatus == ReadingStatus.automatic ? 'Unread' : readingStatus.label;
  bool get finished => readingStatus == ReadingStatus.finished;

  ShelfRecord record = const ShelfRecord();
  String? detailsKey;
  EditionDetails? detailsConflict;
  bool detailsError = false;
  BookDetails get details => record.value;
  String get originalTitle => local?.title ?? source!.entry.title;
  String get originalAuthor => local?.author ?? source!.entry.author;
  String get title => details.title ?? originalTitle;
  String get author => details.author ?? originalAuthor;
  bool get syncDetails =>
      canSync &&
      source!.entry.detailsVersion != null &&
      (record.binding == null ||
          record.binding == DetailsStore.binding(source!));
  bool get ebookOffline =>
      source != null &&
      !differentEdition &&
      !ambiguous &&
      (remote?.hasEbook(source!.server, source!.entry) ?? false);
  bool get readableOffline => local != null || ebookOffline;
  bool get started => progress.track > 0 || progress.positionMs > 0;
  bool get atEnd =>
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
    return local != null
        ? 'Available offline'
        : ebookOffline
        ? 'Ebook offline'
        : !format.audio
        ? 'Online'
        : 'Stream';
  }

  // Keep normalized strings across shelf repaints. Catalog metadata is
  // immutable for the lifetime of a row. Edits replace the details object.
  _ShelfLabels? _labels;
  _ShelfLabels get _index {
    final cached = _labels;
    if (cached != null && identical(cached.details, details)) return cached;
    return _labels = _ShelfLabels(this);
  }

  String get normalizedTitle => _index.normalizedTitle;
  String get normalizedAuthor => _index.normalizedAuthor;
  String? get familyKey => _index.family;
  Set<String> get _matchKeys => _index.keys;

  /// Group candidates without pairwise comparisons across the entire shelf.
  static Set<ShelfItem> duplicateItems(List<ShelfItem> items) {
    final first = <String, ShelfItem>{};
    final duplicates = <ShelfItem>{};
    // Only retain extra members for linked groups. If a separate copy
    // turns up later, every member of the first group is also a match.
    final linked = <String, List<ShelfItem>>{};
    final mixed = <String>{};
    void check(String key, ShelfItem item) {
      final previous = first[key];
      if (previous == null) {
        first[key] = item;
      } else if (previous != item) {
        final group = item.details.editionGroup;
        if (group != null && group == previous.details.editionGroup) {
          (linked[key] ??= []).add(item);
        } else {
          if (previous.details.editionGroup != null) mixed.add(key);
          duplicates
            ..add(previous)
            ..add(item);
        }
      }
    }

    for (final item in items) {
      final labels = item._index;
      check(labels.idKey, item);
      if (labels.names.key case final name?) check(name, item);
      if (labels.originalKey case final original?) check(original, item);
    }
    for (final entry in linked.entries) {
      // A match on a different key must not implicate a linked sibling.
      if (mixed.contains(entry.key)) duplicates.addAll(entry.value);
    }
    return duplicates;
  }

  List<ShelfItem> similar(List<ShelfItem> items) {
    final keys = _matchKeys;
    return items
        .where(
          (b) =>
              b != this &&
              (details.editionGroup == null ||
                  details.editionGroup != b.details.editionGroup) &&
              b._matchKeys.any(keys.contains),
        )
        .toList();
  }

  static int compareQueue(ShelfItem a, ShelfItem b) {
    final diff = a.plan.rank!.compareTo(b.plan.rank!);
    return diff == 0 ? a.id.compareTo(b.id) : diff;
  }

  static List<ShelfItem> filter(
    List<ShelfItem> items,
    String query,
    ShelfFilter filter,
    ShelfSort sort,
    String? recent, {
    String? collection,
    String? series,
  }) {
    final needle = query.trim().toLowerCase();
    final terms = needle.isEmpty
        ? const <String>[]
        : needle.split(RegExp(r'\s+'));
    final seriesName = series?.toLowerCase();
    final duplicates = filter == ShelfFilter.duplicates
        ? duplicateItems(items)
        : null;
    final visible = items.where((item) {
      final match = switch (filter) {
        ShelfFilter.all => true,
        ShelfFilter.ebooks => item.format == BookFormat.ebook,
        ShelfFilter.audiobooks => item.format == BookFormat.audiobook,
        ShelfFilter.paired => item.format == BookFormat.paired,
        ShelfFilter.duplicates => duplicates!.contains(item),
        ShelfFilter.favorites => item.details.favorite,
        ShelfFilter.unread => item.readingStatus == ReadingStatus.automatic,
        ShelfFilter.want => item.readingStatus == ReadingStatus.want,
        ShelfFilter.hold => item.readingStatus == ReadingStatus.hold,
        ShelfFilter.abandoned => item.readingStatus == ReadingStatus.abandoned,
        ShelfFilter.upNext => item.queued,
        ShelfFilter.finished => item.finished,
        ShelfFilter.inProgress => item.readingStatus == ReadingStatus.reading,
        ShelfFilter.onDevice => item.readableOffline,
        ShelfFilter.online => item.source != null,
      };
      if (!match) return false;
      if (collection != null && !item.details.contains(collection)) {
        return false;
      }
      if (series != null && item._index.series != seriesName) {
        return false;
      }
      return terms.isEmpty || item._index.matches(terms);
    }).toList();
    visible.sort((a, b) {
      if (filter == ShelfFilter.upNext) return compareQueue(a, b);
      if (series != null || sort == ShelfSort.series) {
        final x = a.details, y = b.details;
        if (x.series.isEmpty != y.series.isEmpty) {
          return x.series.isEmpty ? 1 : -1;
        }
        final order = a._index.series.compareTo(b._index.series);
        if (order != 0) return order;
        final volume = (x.number ?? double.infinity).compareTo(
          y.number ?? double.infinity,
        );
        if (volume != 0) return volume;
      } else if (sort == ShelfSort.recent) {
        if ((a.key == recent) != (b.key == recent)) {
          return a.key == recent ? -1 : 1;
        }
        if (a.started != b.started) return a.started ? -1 : 1;
      }
      if (sort == ShelfSort.author) {
        final diff = a._index.writer.compareTo(b._index.writer);
        if (diff != 0) return diff;
      }
      final diff = a._index.name.compareTo(b._index.name);
      return diff != 0 ? diff : a.key.compareTo(b.key);
    });
    return visible;
  }
}

/// Derived lazily. No references to the shelf, recording or network client.
class _ShelfLabels {
  _ShelfLabels(ShelfItem item)
    : id = item.id,
      originalTitle = item.originalTitle,
      originalAuthor = item.originalAuthor,
      details = item.details;
  final String id, originalTitle, originalAuthor;
  final BookDetails details;
  String get title => details.title ?? originalTitle;
  String get author => details.author ?? originalAuthor;
  late final name = title.toLowerCase();
  late final writer = author.toLowerCase();
  late final series = details.series.toLowerCase();
  late final names = CatalogNames(title, author);
  String get normalizedTitle => names.normalizedTitle;
  String get normalizedAuthor => names.normalizedAuthor;
  String? get family => names.family;
  late final idKey = 'id:$id';
  late final originalKey = title == originalTitle && author == originalAuthor
      ? null
      : bookNameKey(originalTitle, originalAuthor);
  late final keys = <String>{idKey, ?originalKey, ?names.key};

  late final String? extra = _extra();
  String? _extra() {
    if (details.title == null &&
        details.author == null &&
        details.series.isEmpty &&
        details.number == null &&
        details.narrator.isEmpty &&
        details.collections.isEmpty) {
      return null;
    }
    return [
      if (details.title != null) originalTitle,
      if (details.author != null) originalAuthor,
      details.seriesLabel,
      details.narrator,
      ...details.collections,
    ].join(' ').toLowerCase();
  }

  bool matches(List<String> terms) {
    for (final term in terms) {
      if (!name.contains(term) &&
          !writer.contains(term) &&
          !(extra?.contains(term) ?? false)) {
        return false;
      }
    }
    return true;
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

  late final defaults = EditionDefaults(library);
  late final _details = DetailsStore(library);
  late final _plans = PlanStore(library);

  List<ShelfItem> get queue =>
      items.where((i) => i.queued && i.canPlan).toList()
        ..sort(ShelfItem.compareQueue);
  ShelfItem? live(ShelfItem book) => items
      .where(
        (i) =>
            i.id == book.id &&
            i.source?.server.id == book.source?.server.id &&
            i.source?.entry.revision == book.source?.entry.revision,
      )
      .firstOrNull;

  ShelfItem? nextVolume(ShelfItem book) {
    final series = book.details.series.trim().toLowerCase();
    final number = book.details.number;
    if (series.isEmpty || number == null || !book.canPlan) return null;
    final later =
        items
            .where(
              (i) =>
                  i.id != book.id &&
                  i.details.series.toLowerCase() == series &&
                  i.details.number != null &&
                  i.details.number! > number &&
                  !i.finished,
            )
            .toList()
          ..sort((a, b) => a.details.number!.compareTo(b.details.number!));
    if (later.isEmpty ||
        later.length > 1 &&
            later[0].details.number == later[1].details.number) {
      return null;
    }
    final next = later.first;
    return eligibleNext(next) ? next : null;
  }

  bool eligibleNext(ShelfItem i) =>
      i.canPlan &&
      !i.finished &&
      i.planRecord.conflict == null &&
      i.readingStatus != ReadingStatus.abandoned &&
      i.readingStatus != ReadingStatus.hold;
  ShelfItem? following(ShelfItem book) =>
      queue.where((i) => i.id != book.id && eligibleNext(i)).firstOrNull ??
      nextVolume(book);

  Future<void> _serial = Future.value();
  Future<void> _mutate(Future<void> Function() action) {
    final task = _serial.then((_) => action());
    _serial = task.catchError((Object _) {});
    return task;
  }

  Future<void> _store(ShelfItem item, PlanRecord record) async {
    if (!items.contains(item) || !item.canPlan) {
      throw const FormatException('Refresh the shelf and check this edition.');
    }
    final key = item.detailsKey ?? await _key(item);
    await _plans.write(key, record);
    item.planRecord = record;
  }

  Future<void> saveTextPlace(
    ShelfItem book,
    TextPlace place,
    TextPlace? previous,
  ) => _mutate(() async {
    final item = live(book);
    if (item == null) throw const FormatException('Refresh the library first.');
    final record = item.planRecord;
    if (record.value.textPlace == place) return;
    final edited = record.value.atText(place);
    // A background refresh may have received a different place mid-session.
    // Preserve both choices until the user resolves them from the shelf.
    if (record.conflict == null &&
        record.value.textPlace != previous &&
        record.base.value.textPlace != previous) {
      await _store(
        item,
        PlanRecord(
          value: edited,
          base: record.base,
          binding: record.binding,
          conflict: record.base,
        ),
      );
    } else {
      await _store(item, record.edit(edited));
    }
  });

  Future<void> changePlan(
    ShelfItem book,
    ReadingPlan Function(ReadingPlan) change, {
    bool? keepHere,
  }) => _mutate(() async {
    final item = live(book);
    if (item == null) throw const FormatException('Refresh the library first.');
    var record = item.planRecord;
    if (record.conflict != null) {
      if (keepHere == null) {
        throw const FormatException(
          'Choose which reading status to keep first.',
        );
      }
      record = record.resolve(keepHere);
    }
    final value = ReadingPlan.parse(change(record.value).toJson());
    if (keepHere == null && value.same(record.value)) return;
    await _store(item, record.edit(value));
  });

  Future<void> move(ShelfItem book, int? index) => _mutate(() async {
    final item = live(book);
    if (item == null || !item.canPlan || item.planRecord.conflict != null) {
      throw const FormatException(
        'Check this edition and its reading status first.',
      );
    }
    if (index == null) {
      await _store(item, item.planRecord.edit(item.plan.place(null)));
      return;
    }
    final rest = queue..remove(item);
    final at = index.clamp(0, rest.length);
    const gap = ReadingPlan.stride;
    final before = at == 0 ? null : rest[at - 1].plan.rank!;
    final after = at == rest.length ? null : rest[at].plan.rank!;
    final rank = before == null
        ? (after ?? gap) - gap
        : after == null
        ? before + gap
        : before + ((after - before) ~/ 2);
    // Equal ranks can be created by two offline additions. Repair only if a
    // move into this particular gap cannot be represented by one integer.
    if (rank.abs() > ReadingPlan.limit || before != null && rank <= before) {
      if (rest.any((b) => b.planRecord.conflict != null)) {
        throw const FormatException(
          'Resolve the queue conflict before reordering.',
        );
      }
      rest.insert(at, item);
      for (final (i, b) in rest.indexed) {
        if (b.plan.rank != i * gap) {
          await _store(b, b.planRecord.edit(b.plan.place(i * gap)));
        }
      }
    } else {
      await _store(item, item.planRecord.edit(item.plan.place(rank)));
    }
  });

  /// During playback the reader owns position sync. Refresh only the plans
  /// of known editions, leaving the live player and its shelf objects intact.
  Future<void> refreshPlans(RemoteLibrary remote) async {
    final epoch = _epoch;
    bool current() => epoch == _epoch;
    for (final server in remote.servers.toList()) {
      if (!current()) return;
      final entries = await remote.refresh(server, current: current);
      final latest = {for (final e in entries) e.id: e};
      for (final book in items) {
        if (!current()) return;
        final source = book.source;
        if (source == null || source.server.id != server.id || !book.canSync) {
          continue;
        }
        final entry = latest[book.id];
        if (entry == null ||
            entry.planVersion == null ||
            entry.revision != source.entry.revision) {
          continue;
        }
        if (entry.planVersion != book.planRecord.base.version ||
            book.planRecord.pending) {
          await exchangePlan(book, probe: true);
        }
      }
    }
  }

  Future<void> exchangePlan(ShelfItem item, {bool probe = false}) =>
      _mutate(() async {
        if (!item.canSync || !item.canPlan || !items.contains(item)) return;
        final source = item.source!;
        final version = source.entry.planVersion;
        if (version == null ||
            !probe &&
                !item.planRecord.pending &&
                version == item.planRecord.base.version) {
          return;
        }
        final epoch = _epoch;
        final key = item.detailsKey ?? await _key(item);
        item.planRecord = await _plans.exchange(
          key,
          item.planRecord,
          source,
          () => _epoch == epoch && items.contains(item),
          probe: probe,
        );
      });
  Future<String> _key(ShelfItem item) async {
    final entry = item.source?.entry;
    final manifest =
        entry?.syncManifest ??
        entry?.revision ??
        await (_hashes[item.local!] ??= _hash(item.local!));
    if (manifest == null) {
      throw const FormatException('Could not verify this edition.');
    }
    return item.detailsKey = editionKey(item.id, manifest);
  }

  /// Serialize background enrichment with position writes. A refresh or an
  /// editor opening the shelf waits for pending writes through suspend().
  Future<void> saveImportedDetails(
    ShelfItem book,
    BookDetails before,
    BookDetails next,
  ) => _mutate(() async {
    final current = live(book);
    if (current == null ||
        current.local == null ||
        current.local != book.local ||
        current.ambiguous ||
        current.differentEdition ||
        current.detailsConflict != null ||
        current.detailsError ||
        !current.details.same(before) ||
        current.syncDetails &&
            current.source!.entry.detailsVersion != current.record.version) {
      return;
    }
    await saveDetails(current, next);
  });

  Future<void> saveDetails(
    ShelfItem item,
    BookDetails next, {
    bool? keepDevice,
  }) async {
    if (!items.contains(item) || item.detailsError) {
      throw const FormatException('Reload the shelf before editing.');
    }
    final conflict = item.detailsConflict;
    if (conflict != null && keepDevice == null) {
      throw const FormatException(
        'Resolve the two versions in Edit book details first.',
      );
    }
    final key = item.detailsKey ?? await _key(item);
    final value = BookDetails.parse(next.toJson());
    final record = conflict == null
        ? item.record.edit(value)
        : ShelfRecord(
            version: conflict.version,
            binding: DetailsStore.binding(item.source!),
            pending: keepDevice!,
            value: keepDevice ? value : conflict.value,
          );
    if (conflict == null && item.details.same(value)) return;
    await _details.write(key, record);
    item.record = record;
    item.detailsConflict = null;
  }

  Future<void> _exchange(ShelfItem item, bool Function() current) async {
    if (!item.syncDetails ||
        item.detailsError ||
        item.detailsConflict != null) {
      return;
    }
    final source = item.source!;
    if (!item.record.pending &&
        item.record.version == source.entry.detailsVersion) {
      return;
    }
    final key = item.detailsKey ?? await _key(item);
    final result = await _details.sync(
      key,
      item.record,
      source,
      active: current,
    );
    item.record = result.record;
    item.detailsConflict = result.conflict;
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
    await _serial;
    final havePlans = _plans.directory.existsSync();
    final haveDetails = _details.directory.existsSync();
    if (haveDetails) await defaults.load();
    final large =
        next.length >= 128 && (reload || previous.length < next.length);
    final planKeys = large && havePlans
        ? await BookLibrary.recordNames(_plans.directory)
        : null;
    final detailKeys = large && haveDetails
        ? await BookLibrary.recordNames(_details.directory)
        : null;
    final positionKeys = large && next.any((b) => b.local == null)
        ? await library.positionCandidates()
        : null;
    for (final item in next) {
      if (epoch != _epoch) return;
      final old = previous[item.key];
      if (!reload &&
          old != null &&
          old.local == item.local &&
          old.source?.entry.revision == item.source?.entry.revision &&
          old.source?.server.serverId == item.source?.server.serverId) {
        item.planRecord = old.planRecord;
        item.planError = old.planError;
        item.record = old.record;
        if (old.originalTitle == item.originalTitle &&
            old.originalAuthor == item.originalAuthor) {
          item._labels = old._labels;
        }
        item.detailsKey = old.detailsKey;
        item.detailsConflict = old.detailsConflict;
        item.detailsError = old.detailsError;
        item.progress = old.progress;
        item.status = old.status;
        item.lastDevice = old.lastDevice;
        item.addedAt = old.addedAt;
        item.savedAt = old.savedAt;
        item.durations ??= old.durations;
      } else {
        if (havePlans && item.canPlan) {
          try {
            final key = await _key(item);
            if (planKeys == null || planKeys.contains(key)) {
              item.planRecord = await _plans.read(key);
            }
          } catch (_) {
            item.planError = true;
          }
        }
        if (haveDetails) {
          try {
            final key = item.detailsKey ?? await _key(item);
            if (detailKeys == null || detailKeys.contains(key)) {
              item.record = await _details.read(key);
            }
          } catch (_) {
            item.detailsError = true;
          }
        }
        if (item.differentEdition) continue;
        if (item.local == null &&
            positionKeys != null &&
            !positionKeys.contains(item.id.toLowerCase())) {
          continue;
        }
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
    await _serial;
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
        ...candidates
            .where(
              (i) =>
                  i.source!.entry.planVersion != null &&
                  (i.planRecord.pending ||
                      i.source!.entry.planVersion != i.planRecord.base.version),
            )
            .take(24),
        ...candidates
            .where(
              (i) =>
                  i.record.pending &&
                  i.syncDetails &&
                  i.detailsConflict == null,
            )
            .take(4),
        for (var j = 0; j < candidates.length && j < 24; j++)
          candidates[(_cursor + j) % candidates.length],
      }.toList();
      _cursor = (_cursor + 24) % candidates.length;
      final moved = <ShelfItem>[];
      Future<void> reconcile(ShelfItem item) async {
        try {
          await exchangePlan(item);
          if (!current()) return;
          await _exchange(item, current);
        } catch (_) {
          failed = true;
        }
        if (!current()) return;
        if (!item.format.audio) {
          item.status = SyncState.synced;
          item.reconciled = true;
          return;
        }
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
        item.reconciled = item.status == SyncState.synced;
        item.lastDevice = sync.lastDevice;
        item.savedAt = sync.savedAt;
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
        if (moved.length == 1 || moved.any((b) => b.savedAt > 0)) {
          moved.sort((a, b) => b.savedAt.compareTo(a.savedAt));
          recent = moved.first.key;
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
