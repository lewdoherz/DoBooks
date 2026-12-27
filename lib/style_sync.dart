import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'appearance.dart';
import 'reading_style.dart';
import 'remote_library.dart';
import 'remote_media.dart';

enum StyleStatus { off, pending, busy, offline, current, review, unavailable }

/// Connect to one explicitly selected library. A newly paired or replacement
/// library never silently receives settings from an old connection.
class StyleSync extends ChangeNotifier {
  StyleSync(this.controller, this.remote) {
    _last = controller.value.styles;
    controller.addListener(_changed);
    remote.addListener(_availability);
  }
  final AppearanceController controller;
  final RemoteLibrary remote;
  late ReadingStyles _last;
  Timer? _timer;
  bool _closed = false;
  Future<void>? _flight;
  StyleSnapshot? _conflict;
  ReadingStyles? get competing => _conflict?.styles;
  int _epoch = 0;
  StyleStatus _status = StyleStatus.pending;

  List<RemoteServerConfig> get choices =>
      remote.servers.where(remote.canSyncStyles).toList();
  String _scope(RemoteServerConfig server) => sha256
      .convert(utf8.encode(jsonEncode([server.baseUrl, server.serverId])))
      .toString();
  StyleLink get link => controller.value.styleLink;
  RemoteServerConfig? get selected =>
      remote.servers.where((s) => _scope(s) == link.scope).firstOrNull;
  StyleStatus get status {
    if (!link.enabled) return StyleStatus.off;
    if (selected == null || !remote.canSyncStyles(selected!)) {
      return StyleStatus.unavailable;
    }
    if (_conflict != null) return StyleStatus.review;
    return _status;
  }

  void _availability() {
    if (!_closed) notifyListeners();
  }

  void _set(StyleStatus value) {
    if (_closed) return;
    _status = value;
    notifyListeners();
  }

  void _changed() {
    final now = controller.value.styles;
    if (now.same(_last)) return;
    _last = now;
    if (!link.enabled || _closed || now.same(link.base.styles)) return;
    _set(StyleStatus.pending);
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 850), () => unawaited(sync()));
  }

  Future<void> select(RemoteServerConfig? server) async {
    if (server != null && !choices.contains(server)) return;
    _timer?.cancel();
    _epoch++;
    _conflict = null;
    final next = server == null ? const StyleLink() : StyleLink(_scope(server));
    _set(StyleStatus.pending);
    await controller.update(controller.value.copyWith(styleLink: next));
    if (server != null && !_closed) {
      await _flight;
      await sync();
    }
  }

  Future<void> resolve({required bool keepLocal}) async {
    final current = _conflict;
    if (current == null || selected == null || _closed) return;
    final next = StyleLink(link.scope, current);
    _conflict = null;
    _set(StyleStatus.pending);
    final chosen = keepLocal ? controller.value.styles : current.styles!;
    await controller.update(controller.value.applyStyles(chosen, next));
    await _flight;
    await sync();
  }

  Future<void> sync() {
    if (_closed || !link.enabled || _conflict != null) return Future.value();
    final running = _flight;
    if (running != null) return running;
    final server = selected;
    if (server == null || !remote.canSyncStyles(server)) {
      _set(StyleStatus.unavailable);
      return Future.value();
    }
    return _flight = _exchange(
      server,
      _epoch,
    ).whenComplete(() => _flight = null);
  }

  Future<void> _exchange(RemoteServerConfig server, int epoch) async {
    final client = RemoteTransport.client();
    bool current() =>
        !_closed && epoch == _epoch && selected?.token == server.token;
    try {
      _set(StyleStatus.busy);
      for (int attempt = 0; attempt < 3 && current(); attempt++) {
        await controller.flush();
        if (!current()) return;
        final base = link.base;
        final sent = controller.value.styles;
        final dirty = !sent.same(base.styles);
        final response = await RemoteTransport.json(
          client,
          server,
          ['v1', 'appearance'],
          body: {'revision': base.revision, if (dirty) 'styles': sent.toJson()},
          maximumBytes: styleLimit,
        ).timeout(const Duration(seconds: 10));
        if (!current()) return;
        final reply = StyleSnapshot.parse(response);
        final online = reply.styles;
        if (online == null) {
          // A restored server may have no style record yet.
          if (base.revision == 0) throw const FormatException();
          await controller.update(
            controller.value.copyWith(styleLink: StyleLink(link.scope)),
          );
          continue;
        }
        final now = controller.value.styles;
        if (base.revision == reply.revision &&
            now.same(online) &&
            now.same(base.styles)) {
          _set(StyleStatus.current);
          return;
        }
        // Preserve edits made while the request was in flight.
        final merged = sent.same(online) ? now : now.merge(base.styles, online);
        if (merged == null) {
          _conflict = reply;
          _set(StyleStatus.review);
          return;
        }
        final updated = controller.value.applyStyles(
          merged,
          StyleLink(link.scope, reply),
        );
        await controller.update(updated);
        if (!current()) return;
        if (controller.value.styles.same(online)) {
          _set(StyleStatus.current);
          return;
        }
      }
      if (current()) {
        _set(StyleStatus.pending);
        _schedule();
      }
    } catch (_) {
      if (current()) _set(StyleStatus.offline);
    } finally {
      client.close(force: true);
    }
  }

  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    controller.removeListener(_changed);
    remote.removeListener(_availability);
    super.dispose();
  }
}
