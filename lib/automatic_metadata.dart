import 'dart:async';

import 'catalog_search.dart';
import 'editions.dart';
import 'metadata.dart';
import 'unified_shelf.dart';

/// Only receipts for new installations enter this in-memory queue. Opening,
/// downloading or refreshing the shelf must never trigger a catalog query.
class AutomaticMetadata {
  AutomaticMetadata(
    this.shelf, {
    required this.idle,
    required this.save,
    this.open = OpenLibrary.new,
    this.delay = const Duration(seconds: 2),
  }) : setting = LookupSetting.imports(shelf.library.root);
  final UnifiedShelf shelf;
  final LookupSetting setting;
  final bool Function() idle;
  final Future<void> Function(MetadataChange) save;
  final OpenLibrary Function() open;
  final Duration delay;
  final _pending = <String>{};
  bool _running = false, _disposed = false, enabled = false;
  Timer? _timer;
  OpenLibrary? _client;

  Future<void> load() async {
    enabled = await setting.read();
  }

  Future<void> enable(bool value) async {
    await setting.write(value);
    enabled = value;
    if (!value) _clear();
  }

  void _clear() {
    _pending.clear();
    _client?.close();
    _client = null;
    _timer?.cancel();
    _timer = null;
  }

  void dispose() {
    _disposed = true;
    _clear();
  }

  void added(String id) {
    if (!enabled || _disposed) return;
    _pending.add(id);
    _schedule();
  }

  void _schedule() {
    if (_disposed || _running || _pending.isEmpty) return;
    _timer ??= Timer(delay, _run);
  }

  Future<void> _run() async {
    _timer = null;
    if (!idle() || shelf.refreshing) {
      _schedule();
      return;
    }
    _running = true;
    final id = _pending.first;
    try {
      final book = shelf.items
          .where((b) => b.local != null && b.id == id)
          .firstOrNull;
      if (book == null || !book.canLink || !book.needsLookup) {
        _pending.remove(id);
        return;
      }
      final client = _client = open();
      bool cancelled() => _disposed || !enabled || client != _client;
      final change = await enrichBook(
        book,
        shelf.items,
        catalog: client,
        cancelled: cancelled,
      );
      if (cancelled()) return;
      if (change != null) {
        if (!idle() || shelf.refreshing) return;
        await save(change);
      }
      _pending.remove(id);
    } catch (_) {
      // Import already succeeded. An unavailable catalog or a concurrent
      // edit leaves this book available for manual review.
      _pending.remove(id);
    } finally {
      _client?.close();
      _client = null;
      _running = false;
      _schedule();
    }
  }
}
