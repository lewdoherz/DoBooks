import 'dart:async';

import 'package:flutter/material.dart';

import 'book.dart';
import 'import_queue.dart';
import 'offline_rules.dart';
import 'remote_library.dart';
import 'transfer_queue.dart';

class UploadStrip extends StatelessWidget {
  const UploadStrip(this.queue, this.open, {super.key});
  final TransferQueue queue;
  final VoidCallback open;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: queue,
    builder: (context, _) {
      final q = queue;
      if (q.outstanding == 0 && q.storageError == null) {
        return const SizedBox.shrink();
      }
      final c = Theme.of(context).colorScheme;
      final op = q.operation;
      final issue = q.failed > 0 || q.storageError != null;
      final status =
          q.storageError ??
          (q.paused
              ? 'Uploads paused'
              : q.active?.title ??
                    (issue ? 'Uploads need attention' : 'Waiting to upload'));
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 6, 18, 4),
        child: Material(
          color: issue ? c.errorContainer : c.secondaryContainer,
          borderRadius: BorderRadius.circular(17),
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            onTap: open,
            dense: true,
            leading: Icon(
              issue
                  ? Icons.error_outline
                  : q.paused
                  ? Icons.pause_circle_outline
                  : Icons.cloud_upload_outlined,
            ),
            title: Text(
              status,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            subtitle: Text(
              [
                '${q.outstanding} pending',
                if (q.failed > 0) '${q.failed} failed',
                if (op != null && op.total > 0)
                  '${(100 * op.sent / op.total).floor()}%',
              ].join('  ·  '),
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
          ),
        ),
      );
    },
  );
}

enum _View { library, uploads }

enum _Match { missing, online, review }

class TransfersPage extends StatefulWidget {
  const TransfersPage({
    super.key,
    required this.queue,
    required this.imports,
    required this.remote,
    required this.openImports,
    required this.openDownloads,
    required this.connect,
    required this.locals,
    this.initial = const {},
    this.showQueue = false,
    this.downloadCount,
  });
  final TransferQueue queue;
  final ImportQueue imports;
  final RemoteLibrary remote;
  final Future<void> Function() openImports, openDownloads, connect;
  final List<ReaderBook> Function() locals;
  final Set<String> initial;
  final bool showQueue;
  final int Function()? downloadCount;
  @override
  State<TransfersPage> createState() => _TransfersPageState();
}

class _TransfersPageState extends State<TransfersPage> {
  TransferQueue get q => widget.queue;
  RemoteLibrary get remote => widget.remote;
  late _View view;
  final selected = <String>{};
  final search = TextEditingController();
  String? key, notice;
  bool loading = false, saving = false, disabled = false;
  int generation = 0;
  final matches = <String, _Match>{};
  late List<ReaderBook> local;
  RemoteServerConfig? get dest =>
      remote.servers.where((s) => destinationKey(s) == key).firstOrNull;

  @override
  void initState() {
    super.initState();
    key = remote.servers.isEmpty ? null : destinationKey(remote.servers.first);
    selected.addAll(widget.initial);
    local = widget.locals();
    view = widget.showQueue ? _View.uploads : _View.library;
    unawaited(_refresh());
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final epoch = ++generation;
    final server = dest;
    local = widget.locals();
    final books = local;
    if (server == null) {
      setState(() {
        loading = false;
        matches.clear();
      });
      return;
    }
    setState(() {
      loading = true;
      notice = null;
    });
    String? error;
    var readOnly = false;
    try {
      await remote.refresh(server);
      if (!remote.canUpload(server)) {
        readOnly = true;
        error = 'Uploads are disabled for this library.';
      }
    } on RemoteLibraryException catch (e) {
      error = e.code == 'network'
          ? 'Offline · showing the last saved catalog. Queued uploads will retry.'
          : e.message;
    }
    if (!mounted || generation != epoch) return;
    final catalog = {for (final b in remote.cachedBooks(server.id)) b.id: b};
    final next = <String, _Match>{};
    for (final b in books) {
      final entry = catalog[b.id];
      if (entry == null) {
        next[b.id] = _Match.missing;
        continue;
      }
      try {
        next[b.id] =
            entry.syncManifest != null &&
                entry.syncManifest == await RemoteLibrary.manifestHash(b)
            ? _Match.online
            : _Match.review;
      } catch (_) {
        next[b.id] = _Match.review;
      }
      if (!mounted || generation != epoch) return;
    }
    setState(() {
      matches
        ..clear()
        ..addAll(next);
      if (readOnly) selected.clear();
      selected.removeWhere(
        (id) => next[id] != _Match.missing || q.contains(id, key!),
      );
      loading = false;
      notice = error;
      disabled = readOnly;
    });
  }

  Future<void> _send() async {
    final target = key;
    if (disabled || target == null || loading || saving || dest == null) return;
    setState(() => saving = true);
    try {
      await q.enqueue(
        target,
        local
            .where(
              (b) =>
                  selected.contains(b.id) &&
                  matches[b.id] == _Match.missing &&
                  !q.contains(b.id, target),
            )
            .toList(),
      );
      if (mounted) {
        setState(() {
          view = _View.uploads;
          selected.clear();
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => notice = 'Unable to queue these copies. Check the installed files and available storage.',
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _open(Future<void> Function() page) async {
    await page();
    if (!mounted) return;
    if (dest == null) {
      key = remote.servers.isEmpty
          ? null
          : destinationKey(remote.servers.first);
      selected.clear();
    }
    await _refresh();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([q, remote, widget.imports]),
    builder: (context, _) {
      final t = Theme.of(context), c = t.colorScheme;
      final wide = MediaQuery.sizeOf(context).width >= 900;
      final server = dest;
      final entries = server == null
          ? <RemoteBookEntry>[]
          : remote.cachedBooks(server.id);
      final space = entries.fold<int>(0, (n, b) => n + b.packageBytes);
      final term = search.text.trim().toLowerCase();
      final books = local
          .where((b) => '${b.title} ${b.author}'.toLowerCase().contains(term))
          .toList();
      final online = {for (final b in entries) b.id};
      bool eligible(ReaderBook b) =>
          !loading &&
          !saving &&
          key != null &&
          !disabled &&
          matches[b.id] == _Match.missing &&
          !online.contains(b.id) &&
          !q.contains(b.id, key!);
      final missing = books.where(eligible).map((b) => b.id).toSet();
      final all = missing.isNotEmpty && selected.containsAll(missing);
      final list = view == _View.library;
      final items = [
        ...q.jobs.where((j) => !j.finished),
        ...q.jobs.reversed.where((j) => j.finished),
      ];
      final pending = widget.imports.pending + widget.imports.attention;
      final downloads = widget.downloadCount?.call() ?? 0;
      final side = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              color: c.secondaryContainer.withValues(alpha: .58),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.cloud_outlined, color: c.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        server?.name ?? 'Online library',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: t.textTheme.titleLarge?.copyWith(
                          fontFamily: 'ReaderSerif',
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (remote.servers.isNotEmpty)
                      PopupMenuButton<String>(
                        tooltip: 'Choose library',
                        onSelected: (v) {
                          key = v;
                          selected.clear();
                          unawaited(_refresh());
                        },
                        enabled: !saving,
                        itemBuilder: (_) => [
                          for (final s in remote.servers)
                            CheckedPopupMenuItem(
                              value: destinationKey(s),
                              checked: key == destinationKey(s),
                              child: Text(s.name),
                            ),
                        ],
                        icon: const Icon(Icons.expand_more_rounded),
                      ),
                  ],
                ),
                if (server == null) ...[
                  const SizedBox(height: 6),
                  const Text(
                    'Connect a library to share books across devices.',
                  ),
                  TextButton(
                    onPressed: () => _open(widget.connect),
                    child: const Text('Connect library'),
                  ),
                ] else ...[
                  const SizedBox(height: 8),
                  Text(
                    '${entries.length} online  ·  ${formatBytes(space)} in books',
                    style: t.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    '${local.length} installed on this device',
                    style: t.textTheme.bodySmall,
                  ),
                  if (loading) ...[
                    const SizedBox(height: 10),
                    const LinearProgressIndicator(),
                  ],
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              TextButton.icon(
                onPressed: () => _open(widget.openImports),
                icon: const Icon(Icons.library_add_outlined, size: 20),
                label: Text(pending == 0 ? 'Imports' : 'Imports · $pending'),
              ),
              TextButton.icon(
                onPressed: () => _open(widget.openDownloads),
                icon: const Icon(Icons.download_for_offline_outlined, size: 20),
                label: Text(
                  downloads == 0
                      ? 'Downloads & storage'
                      : 'Downloads · $downloads',
                ),
              ),
            ],
          ),
          if (remote.download case final d?) ...[
            Text(
              'Downloading · ${formatBytes(d.receivedBytes)} of ${formatBytes(d.totalBytes)}',
            ),
            LinearProgressIndicator(
              value: d.totalBytes > 0 ? d.receivedBytes / d.totalBytes : null,
            ),
          ],
        ],
      );
      final header = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 5,
            children: [
              for (final v in _View.values)
                ChoiceChip(
                  showCheckmark: false,
                  selected: view == v,
                  label: Text(
                    v == _View.library
                        ? 'On device'
                        : 'Uploads  ${q.outstanding}',
                  ),
                  onSelected: (_) {
                    setState(() => view = v);
                    if (v == _View.library) unawaited(_refresh());
                  },
                ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            list ? 'Upload books' : 'Upload queue',
            style: t.textTheme.headlineMedium?.copyWith(
              fontFamily: 'ReaderSerif',
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          if (q.storageError != null)
            ListTile(
              title: Text(q.storageError!, style: TextStyle(color: c.error)),
              trailing: TextButton(
                onPressed: q.persist,
                child: const Text('Retry'),
              ),
            ),
          if (notice != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(notice!, style: TextStyle(color: c.error)),
            ),
          if (list) ...[
            if (server != null)
              Text(
                'Select local books for ${server.name}. Matching editions are skipped. Existing copies stay in place.',
                style: t.textTheme.bodyMedium?.copyWith(
                  color: c.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
            const SizedBox(height: 12),
            TextField(
              controller: search,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded),
                hintText: 'Search installed books',
                isDense: true,
                filled: true,
                fillColor: c.surfaceContainerLow,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton.icon(
                  onPressed: missing.isEmpty
                      ? null
                      : () => setState(() {
                          if (all) {
                            selected.removeAll(missing);
                          } else {
                            selected.addAll(missing);
                          }
                        }),
                  icon: Icon(
                    all ? Icons.deselect_rounded : Icons.select_all_rounded,
                  ),
                  label: Text(
                    all
                        ? 'Deselect shown'
                        : 'Select missing (${missing.length})',
                  ),
                ),
                if (selected.isNotEmpty)
                  TextButton(
                    onPressed: saving ? null : () => setState(selected.clear),
                    child: const Text('Clear'),
                  ),
              ],
            ),
          ] else ...[
            Wrap(
              spacing: 8,
              children: [
                if (q.outstanding > 0 || q.paused)
                  FilledButton.tonalIcon(
                    onPressed: () => q.setPaused(!q.paused),
                    icon: Icon(
                      q.paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                    ),
                    label: Text(q.paused ? 'Resume uploads' : 'Pause uploads'),
                  ),
                if (items.any((j) => j.finished))
                  TextButton(
                    onPressed: q.clear,
                    child: const Text('Clear finished'),
                  ),
              ],
            ),
            if (q.paused)
              const Text('Paused · your queue is saved on this device.'),
          ],
          const SizedBox(height: 10),
        ],
      );
      final count = list ? books.length : items.length;
      final feed = ListView.builder(
        key: ValueKey(view),
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 32),
        itemCount: count == 0 ? 3 : count + 2,
        itemBuilder: (_, i) {
          if (i == 0) {
            return wide
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: side,
                  );
          }
          if (i == 1) return header;
          if (count == 0) {
            return Padding(
              padding: const EdgeInsets.all(22),
              child: Center(
                child: Text(
                  list
                      ? local.isEmpty
                            ? 'Import a book to get started.'
                            : 'No matches.'
                      : 'No uploads yet.',
                ),
              ),
            );
          }
          if (!list) return _job(items[i - 2]);
          final b = books[i - 2];
          final queued = key != null && q.contains(b.id, key!);
          final label = server == null
              ? 'On this device'
              : queued
              ? 'In upload queue'
              : loading
              ? 'Checking edition…'
              : matches[b.id] == _Match.review
              ? 'Different or unverified edition'
              : online.contains(b.id)
              ? 'Already online'
              : 'On this device only';
          return _book(b, label, eligible(b), queued);
        },
      );
      return Scaffold(
        appBar: AppBar(
          title: const Text('Transfers'),
          actions: [
            IconButton(
              tooltip: 'Refresh library',
              onPressed: loading ? null : () => _refresh(),
              icon: const Icon(Icons.sync_rounded),
            ),
          ],
        ),
        bottomNavigationBar: !list || selected.isEmpty
            ? null
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 8, 18, 12),
                  child: Center(
                    heightFactor: 1,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 540),
                      child: FilledButton.icon(
                        onPressed:
                            disabled ||
                                !q.available ||
                                loading ||
                                saving ||
                                server == null
                            ? null
                            : _send,
                        icon: const Icon(Icons.cloud_upload_outlined),
                        label: Text(
                          'Queue ${selected.length} for ${server?.name ?? "upload"}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: wide
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          width: 322,
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(16),
                            child: side,
                          ),
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(child: feed),
                      ],
                    )
                  : feed,
            ),
          ),
        ),
      );
    },
  );

  Widget _book(ReaderBook b, String status, bool enabled, bool queued) {
    final t = Theme.of(context), c = t.colorScheme;
    final checked = selected.contains(b.id) && enabled;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: checked ? c.secondaryContainer : c.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(15),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          contentPadding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
          leading: Icon(
            !b.format.audio
                ? Icons.auto_stories_rounded
                : !b.format.text
                ? Icons.headphones_rounded
                : Icons.library_music_outlined,
            color: c.primary,
          ),
          title: Text(
            b.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: t.textTheme.titleMedium?.copyWith(
              fontFamily: 'ReaderSerif',
              fontWeight: FontWeight.bold,
            ),
          ),
          subtitle: Text(
            [if (b.author.isNotEmpty) b.author, status].join('  ·  '),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: enabled
              ? Checkbox(value: checked, onChanged: (_) => _toggle(b.id))
              : Padding(
                  padding: const EdgeInsets.all(10),
                  child: Icon(
                    queued
                        ? Icons.schedule_rounded
                        : status == 'Already online'
                        ? Icons.cloud_done_outlined
                        : Icons.info_outline_rounded,
                    color: c.onSurfaceVariant,
                    size: 20,
                  ),
                ),
          onTap: enabled
              ? () => _toggle(b.id)
              : queued
              ? () => setState(() => view = _View.uploads)
              : null,
        ),
      ),
    );
  }

  void _toggle(String id) => setState(() {
    if (!selected.add(id)) selected.remove(id);
  });

  Widget _job(UploadTask j) {
    final t = Theme.of(context), c = t.colorScheme;
    final op = q.active == j ? q.operation : null;
    final state = switch (j.state) {
      UploadState.preparing => 'Checking and packaging',
      UploadState.queued => q.paused ? 'Paused' : 'Queued',
      UploadState.uploading => op?.phase ?? 'Uploading',
      UploadState.retrying => 'Waiting to retry · ${j.attempts} of 4',
      UploadState.failed => 'Needs attention',
      UploadState.complete => j.existed ? 'Already online' : 'Uploaded',
      UploadState.cancelled => 'Cancelled',
    };
    final retry =
        j.state == UploadState.failed || j.state == UploadState.retrying;
    final color = j.state == UploadState.failed ? c.error : c.primary;
    final label = [
      q.server(j.target)?.name ?? 'Unpaired library',
      state,
      if (op != null && op.total > 0)
        '${formatBytes(op.sent)} of ${formatBytes(op.total)}',
    ].join('  ·  ');
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        color: c.surfaceContainerLowest,
        border: Border.all(color: c.outlineVariant.withValues(alpha: .6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                j.finished
                    ? j.state == UploadState.complete
                          ? Icons.cloud_done_outlined
                          : Icons.cancel_outlined
                    : retry
                    ? Icons.cloud_off_outlined
                    : Icons.cloud_upload_outlined,
                color: color,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      j.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: t.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      label,
                      style: t.textTheme.bodySmall?.copyWith(color: color),
                    ),
                  ],
                ),
              ),
              if (!j.finished)
                IconButton(
                  tooltip: 'Cancel upload',
                  onPressed: op?.committing == true ? null : () => q.cancel(j),
                  icon: const Icon(Icons.close_rounded, size: 19),
                ),
            ],
          ),
          if (q.active == j) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: op != null && op.total > 0 ? op.sent / op.total : null,
              borderRadius: BorderRadius.circular(6),
            ),
          ],
          if (retry) ...[
            const SizedBox(height: 10),
            Text(j.error ?? state, style: t.textTheme.bodySmall),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => q.retry(j),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Retry now'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
