part of 'listening.dart';

enum ListeningStatus { local, synced, cached, unavailable }

extension ListeningSync on ListeningLog {
  /// Send the original local counters only. The cached contribution from
  /// peers is replaced, never sent back as this installation's listening.
  Future<void> sync(RemoteLibrary remote, List<ShelfItem> shelf) async {
    if (_busy) return;
    _busy = true;
    try {
      await load();
      if (_damaged) return;
      final servers = remote.servers;
      sharedReading =
          servers.isNotEmpty && remote.canSyncActivity(servers.first);
      final shared = shelf.where((e) => e.canSync).toList();
      final active = <String, String>{
        for (final b in shared) listeningKey(b.id): _scope(b),
      };
      _others.removeWhere((key, _) {
        if (active[key] == _scopes[key]) return false;
        _scopes.remove(key);
        _peerReading.remove(key);
        _version++;
        return true;
      });
      if (servers.isEmpty) {
        status = ListeningStatus.local;
        return;
      }
      final available = servers.where(remote.canSyncListening).toList();
      if (available.isEmpty) {
        status = _others.isEmpty
            ? ListeningStatus.unavailable
            : ListeningStatus.cached;
        return;
      }
      if (_device == null) {
        _device = remoteNonce();
        _version++;
      }
      // Do not publish counters before the installation ID is durable.
      await flush();
      if (failed) return;
      var incomplete = false;
      for (final server in available) {
        final matching = shared
            .where((b) => b.source!.server.id == server.id)
            .toList();
        final primary = server.id == servers.first.id;
        try {
          for (
            var offset = 0;
            offset < matching.length || offset == 0;
            offset += listeningBatch
          ) {
            final batch = matching.skip(offset).take(listeningBatch).toList();
            await _exchange(remote, server, batch, primary && offset == 0);
          }
        } catch (_) {
          incomplete = true;
        }
      }
      status = incomplete ? ListeningStatus.cached : ListeningStatus.synced;
    } finally {
      await flush();
      _busy = false;
      _syncChanged();
    }
  }

  String _scope(ShelfItem item) => listeningKey(
    jsonEncode([item.source!.server.serverId, item.source!.entry.revision]),
  );

  Future<void> _exchange(
    RemoteLibrary remote,
    RemoteServerConfig server,
    List<ShelfItem> batch,
    bool primary,
  ) async {
    final scope = listeningKey(server.serverId);
    final attempt = primary && _pendingGoal ? goal : null;
    final local = <String, Map<String, int>>{
      for (final item in batch) listeningKey(item.id): {},
    };
    for (final day in _days.entries) {
      for (final pair in day.value.entries) {
        local[pair.key]?[day.key] = pair.value;
      }
    }
    final includeReading = remote.canSyncActivity(server);
    final attempts = <ActivityKind, int>{
      for (final kind in activityGoals)
        if (primary && includeReading && _targets[kind]!.pending)
          kind: _targets[kind]!.minutes,
    };
    final body = <String, dynamic>{
      if (includeReading) ...{
        'activity': 1,
        'goals': {
          for (final change in attempts.entries)
            change.key.name: {
              'minutes': change.value,
              'version': _targets[change.key]!.scope == scope
                  ? _targets[change.key]!.version
                  : 0,
            },
        },
      },
      'device': _device,
      if (attempt != null) ...{
        'goal': attempt,
        'version': scope == _goalScope ? _goalVersion : 0,
      },
      'books': {
        for (final item in batch)
          item.id: {
            'revision': item.source!.entry.revision,
            'days': local[listeningKey(item.id)],
            if (includeReading)
              'activity':
                  _reading[listeningKey(item.id)] ?? <String, ReadingDay>{},
          },
      },
    };
    if (utf8.encode(jsonEncode(body)).length > listeningRequestLimit &&
        batch.length > 1) {
      final mid = batch.length ~/ 2;
      await _exchange(remote, server, batch.sublist(0, mid), primary);
      await _exchange(remote, server, batch.sublist(mid), false);
      return;
    }
    final client = RemoteTransport.client();
    try {
      final response = await RemoteTransport.json(
        client,
        server,
        ['v1', 'listening'],
        body: body,
        maximumBytes: listeningStoreLimit,
      ).timeout(const Duration(seconds: 8));
      if (!remote.servers.any(
        (s) => s.serverId == server.serverId && s.token == server.token,
      )) {
        return;
      }
      final data = listeningMap(response['books']);
      final minutes = listeningNumber(response['goal'], 1440);
      final version = listeningNumber(response['version']);
      final others = {
        for (final item in batch)
          item: listeningDays(data[item.id], combined: true),
      };
      final peer = includeReading ? listeningMap(response['activity']) : null;
      final reading = {
        if (peer != null)
          for (final item in batch)
            item: readingDays(peer[item.id], combined: true),
      };
      if (primary && includeReading) {
        final targets = listeningMap(response['goals']);
        for (final k in activityGoals) {
          final value = listeningMap(targets[k.name]);
          final next = listeningNumber(value['minutes'], 1440);
          final v = listeningNumber(value['version']);
          final localGoal = _targets[k]!;
          if (localGoal.scope != scope ||
              localGoal.version != v ||
              attempts.containsKey(k) ||
              localGoal.minutes != next) {
            localGoal.scope = scope;
            localGoal.version = v;
            if (!localGoal.pending || localGoal.minutes == attempts[k]) {
              localGoal.conflict =
                  attempts.containsKey(k) && next != attempts[k];
              localGoal.minutes = next;
              localGoal.pending = false;
            }
            _version++;
          }
        }
      }
      for (final entry in others.entries) {
        final key = listeningKey(entry.key.id);
        final text =
            reading[entry.key] ??
            _peerReading[key] ??
            const <String, ReadingDay>{};
        if (mapEquals(_others[key] ?? const <String, int>{}, entry.value) &&
            mapEquals(
              _peerReading[key] ?? const <String, ReadingDay>{},
              text,
            )) {
          continue;
        }
        if (entry.value.isEmpty && text.isEmpty) {
          _peerReading.remove(key);
          _others.remove(key);
          _scopes.remove(key);
        } else {
          _peerReading[key] = text;
          _others[key] = entry.value;
          _scopes[key] = _scope(entry.key);
        }
        _version++;
      }
      if (primary) {
        if (_goalVersion != version ||
            _goalScope != scope ||
            _goal != minutes ||
            attempt != null) {
          _goalScope = scope;
          _goalVersion = version;
          // A newer local edit may have arrived while this request was in flight.
          if (!_pendingGoal || attempt == _goal) {
            goalConflict = attempt != null && attempt != minutes;
            _pendingGoal = false;
            _goal = minutes;
          }
          _version++;
        }
      }
    } finally {
      client.close(force: true);
    }
  }
}
