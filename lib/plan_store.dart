import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'details_store.dart';
import 'library.dart';
import 'reading_plan.dart';
import 'reading_sync.dart';
import 'remote_media.dart';

class PlanRecord {
  final ReadingPlan value;
  final VersionedPlan base;
  final String? binding;
  final VersionedPlan? conflict;
  const PlanRecord({
    this.value = const ReadingPlan(),
    this.base = const VersionedPlan.empty(),
    this.binding,
    this.conflict,
  });
  bool get pending => !value.same(base.value);
  PlanRecord edit(ReadingPlan plan) =>
      PlanRecord(value: plan, base: base, binding: binding, conflict: conflict);
  PlanRecord resolve(bool keepHere) => PlanRecord(
    value: keepHere ? value : conflict!.value,
    base: conflict!,
    binding: binding,
  );
  Map<String, dynamic> toJson() => {
    'value': value,
    'base': base,
    if (binding != null) 'binding': binding,
    if (conflict != null) 'conflict': conflict,
  };

  /// Reconcile independent offline edits. A status and its finish dates travel
  /// together. Two different choices for the same field need explicit input.
  ReadingPlan? merge(ReadingPlan online) {
    final old = base.value;
    bool clash(Object? a, Object? b, Object? c) => a != b && a != c && b != c;
    String reading(ReadingPlan p) => jsonEncode([p.status.name, p.completions]);
    if (clash(old.textPlace, value.textPlace, online.textPlace) ||
        clash(old.rank, value.rank, online.rank) ||
        clash(old.rating, value.rating, online.rating) ||
        clash(reading(old), reading(value), reading(online))) {
      return null;
    }
    final selected = reading(old) == reading(value) ? online : value;
    final rank = old.rank == value.rank ? online.rank : value.rank;
    if (rank != null &&
        (selected.status == ReadingStatus.finished ||
            selected.status == ReadingStatus.abandoned)) {
      return null;
    }
    return selected
        .atText(
          old.textPlace == value.textPlace ? online.textPlace : value.textPlace,
        )
        .place(rank)
        .rate(old.rating == value.rating ? online.rating : value.rating);
  }
}

class PlanStore {
  PlanStore(BookLibrary library)
    : directory = Directory(p.join(library.root.parent.path, 'reading-plans'));
  final Directory directory;
  static final _pattern = RegExp(r'^[0-9a-f]{64}$');
  File _file(String key) {
    if (!_pattern.hasMatch(key)) {
      throw const FormatException('Invalid reading plan reference.');
    }
    return File(p.join(directory.path, '$key.json'));
  }

  Future<PlanRecord> read(String key) async {
    final file = _file(key);
    if (!await file.exists()) return const PlanRecord();
    const invalid = FormatException('Invalid local reading plan.');
    if (await file.length() > 98304) throw invalid;
    final raw = jsonDecode(await file.readAsString());
    if (raw is! Map<String, dynamic>) throw invalid;
    final binding = raw['binding'];
    if (binding != null &&
        (binding is! String || !_pattern.hasMatch(binding))) {
      throw invalid;
    }
    return PlanRecord(
      value: ReadingPlan.parse(raw['value']),
      base: VersionedPlan.parse(raw['base']),
      binding: binding as String?,
      conflict: raw['conflict'] == null
          ? null
          : VersionedPlan.parse(raw['conflict']),
    );
  }

  Future<void> write(String key, PlanRecord record) async {
    final file = _file(key);
    await directory.create(recursive: true);
    final temp = File('${file.path}.${remoteNonce()}.tmp');
    try {
      await temp.writeAsString(jsonEncode(record), flush: true);
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<Map<String, ReadingPlan>> capture(int max) async {
    final result = <String, ReadingPlan>{};
    if (!await directory.exists()) return result;
    var bytes = 0;
    await for (final file in directory.list(followLinks: false)) {
      final key = p.basenameWithoutExtension(file.path);
      if (file is! File ||
          p.extension(file.path) != '.json' ||
          !_pattern.hasMatch(key)) {
        continue;
      }
      bytes += await file.length();
      if (bytes > max) throw const FormatException('Reading backup too large.');
      result[key] = (await read(key)).value;
    }
    return result;
  }

  Future<PlanRecord> exchange(
    String key,
    PlanRecord local,
    SyncSource source,
    bool Function() active, {
    bool probe = false,
  }) async {
    final binding = DetailsStore.binding(source);
    final entry = source.entry;
    if (!active() ||
        entry.planVersion == null ||
        (local.binding != null && binding != local.binding) ||
        (!probe && !local.pending && entry.planVersion == local.base.version)) {
      return local;
    }
    final http = RemoteTransport.client();
    try {
      var current = local;
      // A 0.19 server can sync the queue but cannot acknowledge ebook locations.
      // Project only its supported fields and retain our local location for upgrade.
      final legacy = !entry.textPlaces;
      if (legacy && local.value.textPlace != null) {
        if (local.base.value.textPlace != null || local.conflict != null) {
          return local;
        }
        current = local.edit(local.value.atText(null));
        if (!probe &&
            !current.pending &&
            entry.planVersion == local.base.version) {
          return local;
        }
      }
      for (var attempt = 0; attempt < 2; attempt++) {
        final writing = current.pending && current.conflict == null;
        final raw = await RemoteTransport.json(
          http,
          source.server,
          ['v1', 'books', entry.id, entry.revision, 'plan'],
          body: writing
              ? VersionedPlan(
                  current.base.version,
                  current.value,
                  textDevice: PositionSync.deviceClass,
                ).toJson()
              : null,
          maximumBytes: 32768,
        ).timeout(const Duration(seconds: 6));
        if (!active()) return local;
        final online = VersionedPlan.parse(raw);
        if (online.version < current.base.version) {
          throw const FormatException('Older reading plan.');
        }
        if (!current.pending || online.value.same(current.value)) {
          current = PlanRecord(
            value: online.value,
            base: online,
            binding: binding,
          );
          break;
        }
        if (writing && raw['accepted'] != false) {
          throw const FormatException('Invalid reading plan reply.');
        }
        final merged = current.merge(online.value);
        if (merged == null) {
          current = PlanRecord(
            value: current.value,
            base: current.base,
            binding: binding,
            conflict: online,
          );
          break;
        }
        current = PlanRecord(value: merged, base: online, binding: binding);
        if (!current.pending) break;
      }
      if (legacy && local.value.textPlace != null) {
        current = current.edit(current.value.atText(local.value.textPlace));
      }
      if (active()) {
        await write(key, current);
        return current;
      }
      return local;
    } finally {
      http.close(force: true);
    }
  }
}
