import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'details_store.dart';
import 'download_info.dart';
import 'library.dart';
import 'passage_store.dart';
import 'reading_sync.dart';
import 'unified_shelf.dart';

const gib = 1024 * 1024 * 1024;
String formatBytes(int n) => n == 0
    ? '0 MB'
    : n < 1048576
    ? '${(n / 1024).ceil()} KB'
    : n < gib
    ? '${(n / 1048576).ceil()} MB'
    : '${(n / gib).toStringAsFixed(1)} GB';

String downloadId(ShelfItem book) {
  final source = book.source!;
  return DownloadInfo.key(
    source.server.serverId,
    book.id,
    source.entry.revision,
  );
}

class OfflineRules {
  final int ahead, limitMB, cleanupDays;
  final bool wifiOnly;
  final Set<String> pins, groups;
  const OfflineRules({
    this.ahead = 1,
    this.limitMB = 0,
    this.cleanupDays = 0,
    this.wifiOnly = true,
    this.pins = const {},
    this.groups = const {},
  });
  static const limits = [
    0,
    256,
    512,
    1024,
    2048,
    4096,
    8192,
    16384,
    32768,
    65536,
  ];
  static const days = [0, 1, 3, 7, 14, 30];
  static String groupId(String kind, String name) =>
      '$kind/${name.trim().toLowerCase()}';
  static const all = 'Library/';
  bool matchesGroup(ShelfItem b) =>
      groups.contains(all) ||
      groups.contains(groupId('Series', b.details.series)) ||
      b.details.collections.any(
        (name) => groups.contains(groupId('Collection', name)),
      );
  bool pinned(ShelfItem b) =>
      b.source != null && (pins.contains(downloadId(b)) || matchesGroup(b));
  int get limit => limitMB * 1048576;
  OfflineRules copy({
    int? ahead,
    int? limitMB,
    int? cleanupDays,
    bool? wifiOnly,
    Set<String>? pins,
    Set<String>? groups,
  }) => OfflineRules(
    ahead: ahead ?? this.ahead,
    limitMB: limitMB ?? this.limitMB,
    cleanupDays: cleanupDays ?? this.cleanupDays,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    pins: pins ?? this.pins,
    groups: groups ?? this.groups,
  );
  OfflineRules toggle(String key, {bool group = false}) {
    final next = {...group ? groups : pins};
    if (!next.remove(key)) next.add(key);
    return group ? copy(groups: next) : copy(pins: next);
  }

  Map<String, dynamic> toJson() => {
    'ahead': ahead,
    'limitMB': limitMB,
    'cleanupDays': cleanupDays,
    'wifiOnly': wifiOnly,
    'pins': pins.toList(),
    'groups': groups.toList(),
  };
  factory OfflineRules.parse(dynamic json) {
    if (json is! Map ||
        ![1, 2, 3].contains(json['ahead']) ||
        !limits.contains(json['limitMB']) ||
        !days.contains(json['cleanupDays']) ||
        json['wifiOnly'] is! bool ||
        json['pins'] is! List ||
        json['groups'] is! List) {
      throw const FormatException('Invalid offline settings.');
    }
    return OfflineRules(
      ahead: json['ahead'],
      limitMB: json['limitMB'],
      cleanupDays: json['cleanupDays'],
      wifiOnly: json['wifiOnly'],
      pins: Set<String>.from(json['pins']),
      groups: Set<String>.from(json['groups']),
    );
  }

  /// Count titles already available toward the listening window. Never jump
  /// past a disputed series number to fill a vacant slot.
  List<ShelfItem> window(UnifiedShelf shelf, ShelfItem? current) {
    final next = <ShelfItem>[];
    final seen = {if (current != null) current.id};
    for (final item in shelf.queue.where(shelf.eligibleNext)) {
      if (seen.add(item.id)) next.add(item);
      if (next.length >= ahead) return next;
    }
    var last = next.lastOrNull ?? current;
    while (last != null && next.length < ahead) {
      final b = shelf.nextVolume(last);
      if (b == null || !seen.add(b.id)) break;
      next.add(b);
      last = b;
    }
    return next;
  }

  List<ShelfItem> targets(
    UnifiedShelf shelf,
    ShelfItem? current, {
    required bool smart,
  }) {
    final result = <ShelfItem>{};
    if (smart) result.addAll(window(shelf, current));
    if (pins.isNotEmpty || groups.isNotEmpty) {
      final pinnedBooks = shelf.items.where(pinned).toList();
      result.addAll(
        ShelfItem.filter(
          pinnedBooks,
          '',
          ShelfFilter.all,
          ShelfSort.series,
          null,
        ),
      );
    }
    return result
        .where(
          (b) =>
              b.local == null &&
              b.source != null &&
              !b.differentEdition &&
              !b.ambiguous &&
              b.canPlan &&
              !b.detailsError &&
              b.detailsConflict == null &&
              b.planRecord.conflict == null,
        )
        .toList();
  }

  bool expired(ShelfItem book, DateTime now) {
    final last = book.plan.completions.lastOrNull;
    return cleanupDays > 0 &&
        last != null &&
        book.finished &&
        !book.queued &&
        !pinned(book) &&
        last <=
            now.subtract(Duration(days: cleanupDays)).millisecondsSinceEpoch;
  }
}

class StorageSnapshot {
  final Map<String, int> sizes;
  final Set<String> managed;
  final int? free;
  final bool complete;
  const StorageSnapshot(this.sizes, this.managed, this.free, this.complete);
  int get used => sizes.values.fold(0, (a, b) => a + b);
  static Future<StorageSnapshot> scan(
    BookLibrary lib,
    List<ShelfItem> books,
  ) async {
    final sizes = <String, int>{}, managed = <String>{};
    var complete = true;
    for (final b in books) {
      if (b.local == null) continue;
      try {
        final dir = Directory(b.local!.directory);
        final data = await DownloadInfo.inspect(dir);
        sizes[b.key] = data.bytes;
        if (b.canSync &&
            await DownloadInfo.matches(
              dir,
              downloadId(b),
              digest: data.digest,
            )) {
          managed.add(b.key);
        }
      } catch (_) {
        complete = false;
      }
    }
    int? free;
    try {
      free = await lib.freeBytes();
    } catch (_) {}
    return StorageSnapshot(sizes, managed, free, complete);
  }
}

/// Preferences are per installation and deliberately excluded from reading backups.
class DeviceStorage {
  final BookLibrary library;
  DeviceStorage(this.library);
  File get file => DownloadInfo.settings(library.root);
  OfflineRules rules = const OfflineRules();
  bool invalid = false;
  Future<void>? _loading;
  Future<void> load() => _loading ??= _load();
  Future<void> _load() async {
    try {
      if (await file.exists()) {
        if (await file.length() > 2097152) throw const FormatException();
        rules = OfflineRules.parse(jsonDecode(await file.readAsString()));
      }
    } catch (_) {
      invalid = true;
    }
  }

  Future<void> save(OfflineRules value) async {
    await load();
    final tmp = File('${file.path}.tmp');
    final text = jsonEncode(value);
    if (utf8.encode(text).length > 2097152) {
      throw const FormatException('Too many offline rules.');
    }
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(file.path);
    rules = value;
    invalid = false;
  }

  Future<bool> automaticNetwork() async =>
      !invalid && (!rules.wifiOnly || await library.suitableForDownload());
  bool clean(ShelfItem b) =>
      !invalid &&
      b.local != null &&
      b.canSync &&
      b.canPlan &&
      !b.record.pending &&
      !b.detailsError &&
      b.detailsConflict == null &&
      !b.planRecord.pending &&
      b.planRecord.conflict == null &&
      b.status == SyncState.synced &&
      !rules.pinned(b);

  /// Fail closed if a passage has never synced or was changed after the last receipt.
  Future<bool> safeToRemove(ShelfItem b) async {
    if (!clean(b)) return false;
    final source = b.source!;
    final key = editionKey(b.id, source.entry.syncManifest!);
    final notes = File(
      p.join(PassageStore.directory(library).path, '$key.json'),
    );
    if (await notes.exists()) {
      if (!source.entry.passages) return false;
      final receipt = File('${notes.path}.synced');
      if (!await receipt.exists() ||
          await receipt.length() != 64 ||
          await receipt.readAsString() !=
              (await sha256.bind(notes.openRead()).first).toString()) {
        return false;
      }
    }
    return true;
  }

  Future<bool> release(ShelfItem b, bool Function() idle) async {
    if (!await safeToRemove(b) || !idle()) return false;
    return library.removeVerifiedDownload(
      b.id,
      downloadId(b),
      () => idle() && clean(b),
    );
  }
}
