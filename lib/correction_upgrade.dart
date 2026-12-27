import 'dart:convert';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

import 'annotations.dart';
import 'editions.dart';
import 'passage_store.dart';
import 'remote_library.dart';
import 'standalone.dart';
import 'unified_shelf.dart';

/// Only a direct timing revision can inherit offsets without fuzzy matching.
/// Never trust a package's parent label alone.
bool correctionOf(ShelfItem parent, ShelfItem child) {
  final alignment = child.local?.alignment;
  return parent.id != child.id &&
      parent.related(child) &&
      parent.local != null &&
      alignment?['engine'] == 'corrected' &&
      alignment?['parent'] == parent.id;
}

Future<void> _verify(
  String root,
  String parent,
  String child,
  String sourceHash,
  String outputHash,
) => Isolate.run(() async {
  const mismatch = FormatException(
    'The text or recording differs. Use the individual position tools instead.',
  );
  final source = await inspectLocalEdition(root, parent, sourceHash);
  final target = await inspectLocalEdition(root, child, outputHash);
  final a = jsonDecode(utf8.decode(source.manifest));
  final b = jsonDecode(utf8.decode(target.manifest));
  final info = b['alignment'];
  if (info is! Map ||
      info['engine'] != 'corrected' ||
      info['parent'] != parent ||
      info['parentHash'] != sourceHash ||
      jsonEncode(a['blocks']) != jsonEncode(b['blocks']) ||
      jsonEncode(a['tracks']) != jsonEncode(b['tracks'])) {
    throw mismatch;
  }
  for (final path
      in (a['tracks'] as List).map((t) => t['path'] as String).toSet()) {
    final x = source.assets[path]!, y = target.assets[path]!;
    if (await x.length() != await y.length()) throw mismatch;
    final digests = await Future.wait([
      for (final file in [x, y]) sha256.bind(file.openRead()).first,
    ]);
    if (digests.first != digests.last) throw mismatch;
  }
});

/// A review snapshots only additions. Reopening a partially completed review
/// skips positions already set and passages already copied or removed.
class CorrectionUpgrade {
  final Editions editions;
  final ShelfItem source, target;
  final String _parentHash, _childHash;
  final PlaceCopy? reading, listening;
  final Map<String, Passage> passages;
  CorrectionUpgrade._(
    this.editions,
    this.source,
    this.target,
    this._parentHash,
    this._childHash,
    this.reading,
    this.listening,
    this.passages,
  );
  bool get empty => reading == null && listening == null && passages.isEmpty;
  static void _ready(Editions model, ShelfItem from, ShelfItem to) {
    if (!correctionOf(from, to) ||
        !from.canLink ||
        !to.canLink ||
        !model.shelf.items.contains(from) ||
        !model.shelf.items.contains(to)) {
      throw const FormatException(
        'Install and link both copies, then review their details.',
      );
    }
    if (from.source != null &&
        to.source != null &&
        from.source!.server.id != to.source!.server.id) {
      throw const FormatException('Use copies from the same online library.');
    }
  }

  static Future<T> _notes<T>(
    Editions model,
    ShelfItem item,
    Future<T> Function(PassageStore) action,
  ) async {
    final store = await PassageStore.open(
      model.shelf.library,
      item.local!,
      item.source,
    );
    try {
      await store.sync();
      if (store.status == PassageStatus.pending) {
        throw const FormatException(
          'Reconnect and sync the Notebook before continuing.',
        );
      }
      return await action(store);
    } finally {
      await store.close();
    }
  }

  static Future<CorrectionUpgrade> review(
    Editions model,
    ShelfItem from,
    ShelfItem to,
  ) async {
    _ready(model, from, to);
    final a = await RemoteLibrary.manifestHash(from.local!);
    final b = await RemoteLibrary.manifestHash(to.local!);
    if (to.local!.alignment['parentHash'] != a) {
      throw const FormatException(
        'This correction belongs to a different revision.',
      );
    }
    await _verify(model.shelf.library.root.path, from.id, to.id, a, b);
    final reading = from.plan.textPlace != null && to.plan.textPlace == null
        ? (PlaceCopy(from, to, to.local!)..reading = from.plan.textPlace)
        : null;
    if (reading != null) {
      final p = reading.reading!;
      final block = from.local!.blocks.elementAtOrNull(p.block);
      if (block == null ||
          p.offset > block.text.length ||
          !from.canPlan ||
          !to.canPlan ||
          from.planRecord.conflict != null ||
          to.planRecord.conflict != null) {
        throw const FormatException('Review the saved reading place first.');
      }
    }
    final listening = from.started && !to.started
        ? await model.preview(from, to, text: false)
        : null;
    final marks = await _notes(
      model,
      from,
      (store) async => Map.fromEntries(store.entries),
    );
    final missing = await _notes(
      model,
      to,
      (store) async => store.missingPassages(marks),
    );
    return CorrectionUpgrade._(
      model,
      from,
      to,
      a,
      b,
      reading,
      listening,
      Map.unmodifiable(missing),
    );
  }

  Future<void> apply({
    required bool read,
    required bool listen,
    required bool notebook,
  }) async {
    _ready(editions, source, target);
    if (await RemoteLibrary.manifestHash(source.local!) != _parentHash ||
        await RemoteLibrary.manifestHash(target.local!) != _childHash) {
      throw const FormatException('Edition changed. Review the update again.');
    }
    if (notebook && passages.isNotEmpty) {
      await _notes(editions, source, (store) async {
        final now = Map.fromEntries(store.entries);
        for (final entry in passages.entries) {
          if (jsonEncode(now[entry.key]) != jsonEncode(entry.value)) {
            throw const FormatException(
              'Notebook changed. Review the update again.',
            );
          }
        }
      });
    }
    if (listen && listening != null) await editions.apply(listening!);
    if (read && reading != null) await editions.apply(reading!);
    if (notebook && passages.isNotEmpty) {
      await _notes(editions, target, (store) async {
        await store.addMissing(passages);
        await store.sync();
        if (store.status == PassageStatus.pending) {
          throw const FormatException(
            'Passages saved on this device. Open the Notebook when connected to finish syncing.',
          );
        }
      });
    }
  }
}
