import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'add_books.dart';
import 'import_planner.dart';
import 'import_queue.dart';
import 'preparation.dart';
import 'standalone.dart';
import 'remote_library.dart';
import 'transfer_queue.dart';

class ImportPulse extends StatelessWidget {
  const ImportPulse(this.queue, this.open, {super.key});
  final ImportQueue queue;
  final VoidCallback? open;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: queue,
    builder: (context, _) {
      final q = queue;
      final failed = q.count(ImportStatus.failed);
      final error = q.storageError != null || failed > 0;
      if (q.pending + q.attention == 0 && !error) {
        return const SizedBox.shrink();
      }
      final c = Theme.of(context).colorScheme;
      final caption = [
        if (q.pending > 0) '${q.pending} ${q.paused ? 'paused' : 'in queue'}',
        if (q.attention > failed) '${q.attention - failed} to review',
        if (failed > 0) '$failed failed',
        if (q.storageError != null) 'Storage error',
      ].join('  ·  ');
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 6, 18, 6),
        child: Material(
          color: error ? c.errorContainer : c.secondaryContainer,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            onTap: open,
            dense: true,
            leading: Icon(
              error
                  ? Icons.error_outline
                  : q.paused
                  ? Icons.pause_circle_outline
                  : Icons.playlist_add_rounded,
            ),
            title: const Text(
              'Imports',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            subtitle: Text(caption),
            trailing: const Icon(Icons.chevron_right_rounded),
          ),
        ),
      );
    },
  );
}

enum _Filter { all, review, queue, history }

class ImportsPage extends StatefulWidget {
  const ImportsPage(this.queue, {super.key, this.remote, this.transfers});
  final ImportQueue queue;
  final RemoteLibrary? remote;
  final VoidCallback? transfers;
  @override
  State<ImportsPage> createState() => _ImportsPageState();
}

class _ImportsPageState extends State<ImportsPage> {
  ImportQueue get q => widget.queue;
  _Filter filter = _Filter.all;
  final _selected = <ImportJob>{};
  bool _picking = false;
  List<RemoteServerConfig> get _servers =>
      widget.remote?.servers.where(widget.remote!.canUpload).toList() ?? [];
  Future<String?> _destination({
    String? folder,
  }) => showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 540),
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
        children: [
          Text(
            folder == null ? 'Import and upload' : 'Automatic publishing',
            style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
              fontFamily: 'ReaderSerif',
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            folder == null
                ? 'Choose a destination for every ready book. Items awaiting review stay here.'
                : 'New books in “${p.basename(folder)}” and its subfolders will upload after import. Existing imports and groups that need review stay local.',
          ),
          const SizedBox(height: 12),
          if (folder != null)
            ListTile(
              leading: const Icon(Icons.computer_outlined),
              title: const Text('This device only'),
              onTap: () => Navigator.pop(ctx, ''),
            ),
          for (final s in _servers)
            ListTile(
              leading: const Icon(Icons.cloud_upload_outlined),
              title: Text(s.name),
              subtitle: Text(Uri.tryParse(s.baseUrl)?.host ?? ''),
              onTap: () => Navigator.pop(ctx, destinationKey(s)),
            ),
          if (_servers.isEmpty)
            const Text('Refresh an upload-enabled library in Transfers.'),
        ],
      ),
    ),
  );
  Widget _watchDestination(String folder) {
    final target = q.publishing[folder];
    final server = widget.remote?.servers
        .where((s) => destinationKey(s) == target)
        .firstOrNull;
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: () async {
          final key = await _destination(folder: folder);
          if (mounted && key != null) {
            await q.setPublishing(folder, key.isEmpty ? null : key);
          }
        },
        icon: Icon(
          target == null
              ? Icons.computer_outlined
              : Icons.cloud_upload_outlined,
          size: 18,
        ),
        label: Text(
          target == null
              ? 'This device only'
              : server == null
              ? 'Library unavailable'
              : 'Publish to ${server.name}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }

  Future<void> _choose({bool folder = false, bool watch = false}) async {
    setState(() => _picking = true);
    try {
      if (folder) {
        final path = await FilePicker.getDirectoryPath(
          dialogTitle: watch ? 'Watch a book folder' : 'Import a folder once',
        );
        if (!mounted || path == null) return;
        if (watch) {
          await q.watch(path);
        } else {
          await q.addPaths([path]);
        }
      } else {
        final files = await FilePicker.pickFiles(
          type: Platform.isAndroid ? FileType.any : FileType.custom,
          allowedExtensions: Platform.isAndroid ? null : bookExtensions,
        );
        if (!mounted || files.isEmpty) return;
        if (Platform.isAndroid) {
          await q.addDocuments(files.map(BookInput.pick).toList());
        } else {
          await q.addPaths(files.map((f) => f.path!).toList());
        }
      }
      if (mounted) setState(() => filter = _Filter.all);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.toString())));
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _order(List<ImportJob> jobs, {bool combine = false}) async {
    final files = jobs.expand((j) => j.group.files).toList();
    final byPath = {for (final file in files) file.path: file};
    final order = await reviewTracks(
      context,
      files.map((f) => BookInput.drop(f.path)).toList(),
      sorted: !combine,
      action: combine ? 'Combine tracks' : 'Import audiobook',
    );
    if (!mounted || order == null) return;
    final arranged = order.map((f) => byPath[f.path]!).toList();
    if (combine) {
      setState(() => _selected.clear());
      await q.combine(jobs, arranged);
    } else {
      await q.approve(jobs.single, order: arranged);
    }
  }

  Future<void> _prepare(ImportJob job) async {
    final files = job.group.files;
    if (files.any((f) => !f.current)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('A source changed. Scan these files again.'),
        ),
      );
      return;
    }
    final output = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => PreparationScreen(
          ebook: files.first.path,
          recordings: files.skip(1).map((f) => f.path).toList(),
        ),
      ),
    );
    if (output != null && mounted) {
      try {
        await q.prepared(job, output);
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not read the prepared file.')),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([q, widget.remote]),
    builder: (context, _) {
      final t = Theme.of(context), c = t.colorScheme;
      final wide = MediaQuery.sizeOf(context).width >= 865;
      final enabled =
          q.available && !_picking && !q.scanning && q.storageError == null;
      final ready = q.count(ImportStatus.ready);
      final done = q.jobs.where((j) => j.finished).length;
      final order = {for (final (i, job) in q.jobs.indexed) job: i};
      final visible =
          q.jobs
              .where(
                (j) => switch (filter) {
                  _Filter.all => true,
                  _Filter.review =>
                    j.editable || j.status == ImportStatus.failed,
                  _Filter.queue =>
                    j.status == ImportStatus.running ||
                        j.status == ImportStatus.waiting,
                  _Filter.history => j.finished,
                },
              )
              .toList()
            ..sort(
              (a, b) => _priority(a) == _priority(b)
                  ? order[a]!.compareTo(order[b]!)
                  : _priority(a).compareTo(_priority(b)),
            );
      final sources = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: c.secondaryContainer.withValues(alpha: .58),
              borderRadius: BorderRadius.circular(22),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.library_add_outlined, color: c.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Bulk import',
                        style: t.textTheme.titleLarge?.copyWith(
                          fontFamily: 'ReaderSerif',
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Review groups and track order. Imports stay on this device unless you choose to upload.',
                  style: t.textTheme.bodyMedium?.copyWith(height: 1.45),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilledButton.icon(
                      onPressed: enabled ? () => _choose() : null,
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('Files'),
                    ),
                    if (Platform.isWindows)
                      OutlinedButton.icon(
                        onPressed: enabled ? () => _choose(folder: true) : null,
                        icon: const Icon(Icons.folder_open_rounded),
                        label: const Text('Folder'),
                      ),
                  ],
                ),
                if (q.scanning) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(),
                ],
                if (q.message != null) ...[
                  const SizedBox(height: 10),
                  Text(q.message!),
                ],
              ],
            ),
          ),
          if (Platform.isWindows) ...[
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Watched folders',
                    style: t.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Import from this folder and its subfolders while DoBooks runs. Files must stop changing first. Uncertain groups wait for review.',
                    style: t.textTheme.bodySmall?.copyWith(
                      height: 1.5,
                      color: c.onSurfaceVariant,
                    ),
                  ),
                  for (final f in q.folders)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Tooltip(
                        message: f,
                        child: Text(
                          p.basename(f),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(q.folderStatus[f] ?? 'Waiting to scan'),
                          if (widget.remote != null) _watchDestination(f),
                        ],
                      ),
                      trailing: IconButton(
                        tooltip: 'Stop watching',
                        onPressed: () => q.forget(f),
                        icon: const Icon(Icons.remove_circle_outline_rounded),
                      ),
                    ),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      TextButton.icon(
                        onPressed: enabled
                            ? () => _choose(folder: true, watch: true)
                            : null,
                        icon: const Icon(Icons.create_new_folder_outlined),
                        label: const Text('Watch folder'),
                      ),
                      if (q.folders.isNotEmpty)
                        IconButton(
                          tooltip: 'Scan now',
                          onPressed: enabled ? q.scanWatched : null,
                          icon: const Icon(Icons.sync_rounded),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      );
      Widget chip(_Filter mode, String label, int n) => ChoiceChip(
        label: Text('$label  $n'),
        showCheckmark: false,
        selected: filter == mode,
        onSelected: (_) => setState(() => filter = mode),
      );
      final heading = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (q.storageError != null)
            ListTile(
              title: Text(q.storageError!, style: TextStyle(color: c.error)),
              trailing: q.available
                  ? TextButton(onPressed: q.persist, child: const Text('Retry'))
                  : null,
            ),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 4,
            children: [
              Text(
                'Import queue',
                style: t.textTheme.headlineMedium?.copyWith(
                  fontFamily: 'ReaderSerif',
                  fontWeight: FontWeight.bold,
                ),
              ),
              if (q.pending > 0 || q.paused)
                TextButton.icon(
                  onPressed: () => q.setPaused(!q.paused),
                  icon: Icon(
                    q.paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                  ),
                  label: Text(q.paused ? 'Resume' : 'Pause after book'),
                ),
              if (done > 0)
                TextButton(
                  onPressed: q.clearFinished,
                  child: const Text('Clear finished'),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 5,
            children: [
              chip(_Filter.all, 'All', q.jobs.length),
              chip(_Filter.review, 'Review', q.attention),
              chip(_Filter.queue, 'Queued', q.pending),
              chip(_Filter.history, 'History', done),
            ],
          ),
          if (q.paused)
            const Padding(
              padding: EdgeInsets.only(top: 10),
              child: Text('Paused · queued books will wait for you to resume.'),
            ),
          if (_selected.isNotEmpty)
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => setState(() => _selected.clear()),
                  child: const Text('Clear selection'),
                ),
                FilledButton.tonal(
                  onPressed: _selected.length > 1
                      ? () => _order(_selected.toList(), combine: true)
                      : null,
                  child: Text('Combine (${_selected.length})'),
                ),
              ],
            )
          else if (ready > 0 &&
              (filter == _Filter.all || filter == _Filter.review))
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton.icon(
                    onPressed: q.storageError == null
                        ? () => q.approveReady()
                        : null,
                    icon: const Icon(Icons.playlist_add_check_rounded),
                    label: Text('Import ready ($ready)'),
                  ),
                  if (_servers.isNotEmpty)
                    FilledButton.tonalIcon(
                      onPressed: q.storageError == null
                          ? () async {
                              final key = await _destination();
                              if (key != null && mounted) {
                                await q.approveReady(destination: key);
                              }
                            }
                          : null,
                      icon: const Icon(Icons.cloud_upload_outlined),
                      label: const Text('Import and upload'),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 14),
        ],
      );
      final feed = ListView.builder(
        padding: EdgeInsets.fromLTRB(
          wide ? 26 : 16,
          wide ? 8 : 12,
          wide ? 22 : 16,
          36,
        ),
        itemCount: visible.isEmpty ? 3 : visible.length + 2,
        itemBuilder: (_, i) {
          if (i == 0) {
            return wide
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: sources,
                  );
          }
          if (i == 1) return heading;
          if (visible.isEmpty) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Column(
                children: [
                  Icon(Icons.inbox_outlined, size: 36, color: c.primary),
                  const SizedBox(height: 8),
                  Text(
                    q.jobs.isEmpty
                        ? 'Choose files to get started.'
                        : 'No books in this view.',
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'EPUB  ·  MP3  ·  M4B  ·  M4A  ·  WAV  ·  .abook',
                    textAlign: TextAlign.center,
                    style: t.textTheme.bodySmall,
                  ),
                ],
              ),
            );
          }
          return _card(visible[i - 2]);
        },
      );
      return Scaffold(
        appBar: AppBar(
          title: const Text('Imports'),
          actions: [
            if (widget.transfers != null)
              IconButton(
                tooltip: 'Transfers',
                onPressed: widget.transfers,
                icon: const Icon(Icons.swap_vert_rounded),
              ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1190),
              child: wide
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          width: 336,
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(18),
                            child: sources,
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

  int _priority(ImportJob job) => switch (job.status) {
    ImportStatus.running => 0,
    ImportStatus.review || ImportStatus.failed => 1,
    ImportStatus.ready => 2,
    ImportStatus.waiting => 3,
    _ => 4,
  };

  Widget _card(ImportJob j) {
    final t = Theme.of(context), c = t.colorScheme;
    final g = j.group, files = g.files, s = j.status;
    final audio = files.every((f) => f.audio);
    final color = s == ImportStatus.failed
        ? c.error
        : s == ImportStatus.review
        ? c.tertiary
        : c.primary;
    final state = switch (s) {
      ImportStatus.review => 'Review',
      ImportStatus.ready => 'Ready',
      ImportStatus.waiting => 'Queued',
      ImportStatus.running => 'Importing',
      ImportStatus.done => j.duplicate ? 'Already here' : 'Added',
      ImportStatus.failed => 'Failed',
      ImportStatus.cancelled => 'Cancelled',
    };
    final label = [
      g.kind,
      if (files.length > 1) '${files.length} files',
      state,
    ].join('  ·  ');
    final busy = _selected.isNotEmpty;
    return Container(
      key: ObjectKey(j),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 14, 10, 10),
      decoration: BoxDecoration(
        color: c.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: c.outlineVariant.withValues(alpha: .64)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 52,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: .1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  g.pair
                      ? Icons.library_music_outlined
                      : audio
                      ? Icons.headphones_rounded
                      : files.first.ext == '.epub'
                      ? Icons.auto_stories_rounded
                      : Icons.inventory_2_outlined,
                  color: color,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      g.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: t.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      label,
                      style: t.textTheme.labelMedium?.copyWith(color: color),
                    ),
                  ],
                ),
              ),
              if (!j.finished)
                IconButton(
                  tooltip: 'Cancel import',
                  onPressed: busy ? null : () => q.cancel(j),
                  icon: const Icon(Icons.close_rounded, size: 19),
                )
              else if (s == ImportStatus.done)
                Icon(Icons.check_circle_outline_rounded, color: color),
            ],
          ),
          if (s == ImportStatus.running)
            const Padding(
              padding: EdgeInsets.only(top: 10),
              child: LinearProgressIndicator(),
            ),
          if (s == ImportStatus.review || s == ImportStatus.failed)
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 8, 4, 2),
              child: Text(
                j.error ?? g.review ?? 'Check this group.',
                style: t.textTheme.bodySmall?.copyWith(color: color),
              ),
            ),
          if (j.editable || s == ImportStatus.failed)
            Wrap(
              spacing: 4,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (s == ImportStatus.failed)
                  TextButton(
                    onPressed: busy ? null : () => q.approve(j),
                    child: const Text('Retry'),
                  )
                else if (g.pair) ...[
                  TextButton(
                    onPressed: busy ? null : () => q.split(j),
                    child: const Text('Keep separate'),
                  ),
                  if (Platform.isWindows)
                    FilledButton.tonal(
                      onPressed: busy ? null : () => _prepare(j),
                      child: const Text('Prepare pair'),
                    ),
                ] else ...[
                  if (files.length > 1)
                    TextButton(
                      onPressed: busy ? null : () => q.split(j),
                      child: const Text('Split'),
                    ),
                  if (audio)
                    FilterChip(
                      selected: _selected.contains(j),
                      label: const Text('Select'),
                      onSelected: (v) => setState(() {
                        if (v) {
                          _selected.add(j);
                        } else {
                          _selected.remove(j);
                        }
                      }),
                    ),
                  if (files.length > 1)
                    TextButton(
                      onPressed: busy ? null : () => _order([j]),
                      child: const Text('Track order'),
                    )
                  else
                    TextButton(
                      onPressed: busy ? null : () => q.approve(j),
                      child: const Text('Import'),
                    ),
                ],
                IconButton(
                  tooltip: 'Source files',
                  icon: const Icon(Icons.info_outline_rounded, size: 19),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: Text(
                        g.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      content: SizedBox(
                        width: 440,
                        height: (files.length * 85.0).clamp(100, 400),
                        child: ListView.builder(
                          itemCount: files.length,
                          itemBuilder: (_, i) => ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(files[i].name),
                            subtitle: Platform.isAndroid
                                ? null
                                : Text(p.dirname(files[i].path)),
                          ),
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('Close'),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
