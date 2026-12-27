import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'bookshelf.dart';
import 'offline_rules.dart';
import 'storage_page.dart';
import 'appearance.dart';
import 'remote_library.dart';
import 'unified_shelf.dart';

/// Downloads are installs, one at a time. Never remove earlier installs if
/// the device runs out of space or the next book is interrupted.
class OfflineQueue extends ChangeNotifier {
  OfflineQueue(this.remote, this.books, {this.onFinished});
  final VoidCallback? onFinished;
  bool retrying = false;
  final RemoteLibrary remote;
  final List<ShelfItem> books;
  final completed = <ShelfItem>{};
  final selected = <ShelfItem>{};
  ShelfItem? active;
  String? error;
  bool _cancelled = false, _disposed = false;
  int total = 0, finished = 0;
  bool get running => active != null;
  bool ready(ShelfItem b) => b.local != null || completed.contains(b);
  bool eligible(ShelfItem b) =>
      !ready(b) && b.source != null && !b.differentEdition && !b.ambiguous;
  int get packageBytes =>
      selected.fold(0, (n, b) => n + b.source!.entry.packageBytes);
  int get expandedBytes =>
      selected.fold(0, (n, b) => n + b.source!.entry.expandedBytes);
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  // No pairing token, title or filesystem path belongs in this receipt.
  File get _receipt =>
      File(p.join(remote.library.root.parent.path, 'pending-downloads.json'));
  String _key(ShelfItem item) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            item.source!.server.serverId,
            item.id,
            item.source!.entry.revision,
          ]),
        ),
      )
      .toString();

  Future<void> restore() async {
    try {
      if (!await _receipt.exists() || await _receipt.length() > 2097152) return;
      final raw = jsonDecode(await _receipt.readAsString());
      if (raw is! List || _disposed || running) return;
      final pending = raw.whereType<String>().toSet();
      selected.addAll(
        books.where((item) => eligible(item) && pending.contains(_key(item))),
      );
      _changed();
    } on Object {
      // An unreadable pending list does not affect installed books.
    }
  }

  Future<void> persist() async {
    if (selected.isEmpty) {
      if (await _receipt.exists()) await _receipt.delete();
      return;
    }
    final temp = File('${_receipt.path}.tmp');
    await temp.writeAsString(
      jsonEncode(selected.where(eligible).map(_key).toList()),
      flush: true,
    );
    await temp.rename(_receipt.path);
  }

  void toggle(Iterable<ShelfItem> items, bool include) {
    if (running) return;
    error = null;
    total = 0;
    if (include) {
      selected.addAll(items.where(eligible));
    } else {
      selected.removeAll(items);
    }
    _changed();
  }

  bool automatic = false;
  Future<void> run({Future<bool> Function(ShelfItem)? allowAutomatic}) async {
    if (running || _disposed || selected.isEmpty) return;
    automatic = allowAutomatic != null;
    final pending = selected.where(eligible).toList();
    total = pending.length;
    finished = 0;
    _cancelled = false;
    error = null;
    try {
      for (final book in pending) {
        if (_cancelled || _disposed) break;
        active = book;
        _changed();
        if (_cancelled || _disposed) break;
        if (allowAutomatic != null && !await allowAutomatic(book)) break;
        if (!automatic && finished == 0) await persist();
        if (_cancelled || _disposed) break;
        final src = book.source!;
        // Cancellation can arrive while the library is still checking
        // for a local copy, before it exposes the transfer handle.
        void cancelPending() {
          if (_cancelled && remote.download?.bookId == book.id) {
            remote.cancelDownload();
          }
        }

        remote.addListener(cancelPending);
        try {
          try {
            await remote.downloadBook(src.server, src.entry);
          } on RemoteLibraryException catch (e) {
            if (e.code != 'network' || _cancelled || _disposed) rethrow;
            retrying = true;
            _changed();
            await Future<void>.delayed(const Duration(seconds: 2));
            if (_cancelled || _disposed) break;
            if (allowAutomatic != null && !await allowAutomatic(book)) break;
            retrying = false;
            _changed();
            if (_cancelled || _disposed) break;
            await remote.downloadBook(src.server, src.entry);
          }
        } finally {
          remote.removeListener(cancelPending);
        }
        completed.add(book);
        selected.remove(book);
        finished++;
      }
    } on RemoteLibraryException catch (e) {
      if (!_cancelled) error = '${active!.title} · ${e.message}';
    } catch (_) {
      error = 'Download stopped. Check the connection and available storage.';
    } finally {
      try {
        if (automatic) {
          selected.clear();
        } else {
          await persist();
        }
      } catch (_) {
        error ??= 'Could not save the pending download list.';
      }
      active = null;
      retrying = false;
      _changed();
      if (!_disposed) onFinished?.call();
    }
  }

  void stop() {
    if (!running || _cancelled) return;
    _cancelled = true;
    remote.cancelDownload();
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    super.dispose();
  }
}

String _size(int bytes) {
  if (bytes < 1048576) return '${(bytes / 1024).ceil()} KB';
  if (bytes == 0) return '0 MB';
  if (bytes < 1048576) return '${(bytes / 1024).ceil()} KB';
  if (bytes >= 1073741824) {
    return '${(bytes / 1073741824).toStringAsFixed(1)} GB';
  }
  return '${(bytes / 1048576).ceil()} MB';
}

typedef _Group = ({String label, String kind});

class OfflineLibraryPage extends StatefulWidget {
  const OfflineLibraryPage({
    super.key,
    required this.remote,
    required this.books,
    this.sharedQueue,
    this.storage,
    this.appearance,
    this.playing,
    this.miniPlayer,
    this.collection,
    this.series,
  });
  final RemoteLibrary remote;
  final List<ShelfItem> books;
  final String? collection, series;
  final OfflineQueue? sharedQueue;
  final DeviceStorage? storage;
  final AppearanceController? appearance;
  final String? playing;
  final Widget? miniPlayer;
  @override
  State<OfflineLibraryPage> createState() => _OfflineState();
}

class _OfflineState extends State<OfflineLibraryPage> {
  late final queue =
      widget.sharedQueue ?? OfflineQueue(widget.remote, widget.books);
  bool _saving = false;
  Future<void> _toggle(String id, {bool group = false}) async {
    final device = widget.storage!;
    if (_saving || queue.running) return;
    setState(() => _saving = true);
    try {
      await device.save(device.rules.toggle(id, group: group));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save offline settings.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _storage() async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => StoragePage(
          storage: widget.storage!,
          remote: widget.remote,
          books: widget.books,
          playing: widget.playing,
          appearance: widget.appearance!,
        ),
      ),
    );
    if (!mounted) return;
    if (changed == true) {
      Navigator.pop(context);
      return;
    }
    setState(() {});
  }

  Future<void> _textAction(
    Future<void> Function() operation, [
    String? message,
  ]) async {
    setState(() => _saving = true);
    try {
      await operation();
      if (mounted && message != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not update the ebook. Check the connection and storage.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _keepText(bool enabled) => _textAction(() async {
    final r = widget.remote;
    await r.setKeepEbooks(enabled);
    if (enabled && mounted) {
      final installed = {
        for (final i in widget.books)
          if (i.local != null || i.ambiguous || i.differentEdition) i.id,
      };
      await r.prepareReading(
        installed: installed,
        network: widget.storage?.automaticNetwork,
        allowed: () => mounted && r.keepEbooks,
      );
    }
  });
  Widget _textButton(ShelfItem b, bool running) {
    final src = b.source!, r = widget.remote;
    final queued = r.queuedEbook(src.server, src.entry);
    final remove = b.ebookOffline || queued;
    final pending = r.savingEbook(src.server, src.entry);
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
        ),
        onPressed:
            pending ||
                running ||
                _saving ||
                (remove && (r.keepEbooks || widget.playing == b.id))
            ? null
            : () => _textAction(
                () => remove
                    ? r.removeEbook(src.server, src.entry)
                    : r.saveEbook(src.server, src.entry),
                queued
                    ? 'Retry cancelled.'
                    : remove
                    ? 'Offline ebook removed. Notes and progress are kept.'
                    : 'Ebook ready. Narration streams when you listen.',
              ),
        icon: Icon(
          remove
              ? Icons.menu_book_rounded
              : Icons.download_for_offline_outlined,
          size: 17,
        ),
        label: Text(
          pending
              ? 'Saving ebook…'
              : queued
              ? 'Cancel retry'
              : remove
              ? (r.keepEbooks || widget.playing == b.id
                    ? 'Ebook offline'
                    : 'Remove ebook')
              : 'Read offline',
        ),
      ),
    );
  }

  final _sizes = <String, Future<int>>{};
  Future<int> _installedSize(String path) async {
    var bytes = 0;
    await for (final file in Directory(
      path,
    ).list(recursive: true, followLinks: false)) {
      if (file is File) bytes += await file.length();
    }
    return bytes;
  }

  static const all = (label: 'All books', kind: '');
  late _Group group = widget.collection != null
      ? (label: widget.collection!, kind: 'Collection')
      : widget.series != null
      ? (label: widget.series!, kind: 'Series')
      : all;
  late final groups = <_Group>{
    all,
    for (final book in widget.books) ...[
      for (final c in book.details.collections) (label: c, kind: 'Collection'),
      if (book.details.series.isNotEmpty)
        (label: book.details.series, kind: 'Series'),
    ],
  };

  @override
  void dispose() {
    if (widget.sharedQueue == null) queue.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([queue, widget.remote]),
    builder: (context, _) => _page(context),
  );

  Widget _page(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final running = queue.running;
    final visible = widget.books
        .where(
          (b) => switch (group.kind) {
            'Series' =>
              b.details.series.toLowerCase() == group.label.toLowerCase(),
            'Collection' => b.details.contains(group.label),
            _ => true,
          },
        )
        .toList();
    final rules = widget.storage?.rules;
    final groupKey = group == all
        ? OfflineRules.all
        : OfflineRules.groupId(group.kind, group.label);
    final choices = visible.where(queue.eligible).toList();
    final allSelected = choices.every(queue.selected.contains);
    final available = visible.where(queue.ready).length;
    final textCount = visible
        .where((b) => !queue.ready(b) && b.ebookOffline)
        .length;
    final n = queue.selected.length;
    final transfer = widget.remote.download;
    final fraction = transfer == null || transfer.totalBytes == 0
        ? 0.0
        : transfer.receivedBytes / transfer.totalBytes;
    final status = queue.retrying
        ? 'Retrying'
        : switch (transfer?.phase) {
            'checking' => 'Checking space',
            'verifying' => 'Verifying',
            'importing' => 'Installing',
            _ => 'Downloading',
          };
    final done = queue.total > 0 && queue.finished == queue.total;
    return PopScope(
      canPop: !running || widget.sharedQueue != null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && running) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Stop the downloads before leaving. Completed books will stay on this device.',
              ),
            ),
          );
        }
      },
      child: Scaffold(
        bottomNavigationBar: widget.miniPlayer,
        appBar: AppBar(
          title: const Text('Offline library'),
          actions: [
            if (rules != null && widget.appearance != null)
              IconButton(
                tooltip: 'Storage and downloads',
                onPressed: running || _saving ? null : _storage,
                icon: const Icon(Icons.tune_rounded),
              ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 800),
              child: Column(
                children: [
                  Expanded(
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 18),
                      itemCount: visible.length + 1,
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Container(
                                decoration: BoxDecoration(
                                  color: colors.primary.withValues(alpha: .09),
                                  borderRadius: BorderRadius.circular(22),
                                ),
                                padding: const EdgeInsets.all(18),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Icon(
                                          Icons.offline_pin_outlined,
                                          color: colors.primary,
                                          size: 30,
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Text(
                                            '$available of ${visible.length} offline',
                                            style: const TextStyle(
                                              fontFamily: 'ReaderSerif',
                                              fontWeight: FontWeight.bold,
                                              fontSize: 23,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 12),
                                    LinearProgressIndicator(
                                      value: visible.isEmpty
                                          ? 0
                                          : available / visible.length,
                                      minHeight: 6,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    const SizedBox(height: 12),
                                    Text(
                                      choices.isEmpty &&
                                              available == visible.length
                                          ? 'All these books are ready to open without a connection.'
                                          : 'Check a book for text and audio. Use Read offline for just the ebook and illustrations.',
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 12),
                              Wrap(
                                alignment: WrapAlignment.spaceBetween,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  if (groups.length > 1)
                                    PopupMenuButton<_Group>(
                                      enabled: !running,
                                      tooltip: 'Choose collection or series',
                                      onSelected: (g) =>
                                          setState(() => group = g),
                                      itemBuilder: (_) => [
                                        for (final g in groups)
                                          PopupMenuItem(
                                            value: g,
                                            child: Text(
                                              g == all
                                                  ? g.label
                                                  : '${g.kind} · ${g.label}',
                                            ),
                                          ),
                                      ],
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 14,
                                          horizontal: 4,
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Flexible(
                                              child: Text(
                                                group.label,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style:
                                                    theme.textTheme.titleMedium,
                                              ),
                                            ),
                                            const Icon(
                                              Icons.expand_more_rounded,
                                            ),
                                          ],
                                        ),
                                      ),
                                    )
                                  else
                                    Text(
                                      'All books',
                                      style: theme.textTheme.titleMedium,
                                    ),
                                  if (choices.isNotEmpty)
                                    TextButton(
                                      onPressed: running
                                          ? null
                                          : () => queue.toggle(
                                              choices,
                                              !allSelected,
                                            ),
                                      child: Text(
                                        allSelected
                                            ? 'Clear selection'
                                            : 'Select all',
                                      ),
                                    ),
                                ],
                              ),
                              if (rules != null) ...[
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    if (visible.any((b) => b.source != null))
                                      TextButton.icon(
                                        onPressed:
                                            running ||
                                                _saving ||
                                                widget.storage!.invalid
                                            ? null
                                            : () => _toggle(
                                                groupKey,
                                                group: true,
                                              ),
                                        icon: Icon(
                                          rules.groups.contains(groupKey)
                                              ? Icons.push_pin
                                              : Icons.push_pin_outlined,
                                          size: 18,
                                        ),
                                        label: Text(
                                          rules.groups.contains(groupKey)
                                              ? 'Unpin ${group == all ? "library" : group.kind.toLowerCase()}'
                                              : 'Keep ${group == all ? "library" : group.kind.toLowerCase()} offline',
                                        ),
                                      ),
                                    TextButton.icon(
                                      onPressed: running || _saving
                                          ? null
                                          : _storage,
                                      icon: const Icon(
                                        Icons.storage_rounded,
                                        size: 18,
                                      ),
                                      label: const Text('Storage'),
                                    ),
                                  ],
                                ),
                                if (rules.groups.contains(groupKey))
                                  const Text(
                                    'New books in this group will download automatically.',
                                  ),
                              ],
                              if (visible.any((b) => b.source != null)) ...[
                                SwitchListTile.adaptive(
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  title: const Text('Keep all ebooks offline'),
                                  subtitle: Text(
                                    '${_size(widget.remote.ebookBytes)} in ebooks  ·  $textCount text only here. Applies to the whole library.',
                                  ),
                                  value: widget.remote.keepEbooks,
                                  onChanged: _saving || running
                                      ? null
                                      : _keepText,
                                ),
                                if (widget.remote.activeStorage)
                                  const LinearProgressIndicator(),
                                if (widget.remote.ebookFailures > 0)
                                  const Text(
                                    'Some books are waiting for a connection. DoBooks will retry automatically.',
                                  ),
                              ],
                              const SizedBox(height: 8),
                            ],
                          );
                        }
                        final b = visible[index - 1],
                            ready = queue.ready(b),
                            allowed = queue.eligible(b);
                        final selected = queue.selected.contains(b);
                        return Card(
                          elevation: 0,
                          color: selected
                              ? colors.primary.withValues(alpha: .09)
                              : colors.surfaceContainerLow,
                          child: ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            leading: SizedBox(
                              width: 37,
                              child: FittedBox(child: ShelfCover(book: b)),
                            ),
                            title: Text(
                              b.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontFamily: 'ReaderSerif',
                                fontSize: 17,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            subtitle: ready
                                ? FutureBuilder<int>(
                                    future: b.local == null
                                        ? null
                                        : _sizes.putIfAbsent(
                                            b.local!.directory,
                                            () => _installedSize(
                                              b.local!.directory,
                                            ),
                                          ),
                                    builder: (context, snapshot) {
                                      final bytes =
                                          snapshot.data ??
                                          b.source?.entry.expandedBytes;
                                      return Text(
                                        bytes == null
                                            ? 'Available offline'
                                            : 'Available offline · ${_size(bytes)}',
                                      );
                                    },
                                  )
                                : Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        allowed
                                            ? (b.ebookOffline
                                                  ? '${_size(widget.remote.storedBytes(b.source!.server, b.source!.entry))} ebook${b.format.audio ? "  ·  Stream audio" : ""}'
                                                  : '${_size(b.source!.entry.packageBytes)} · ${b.author}')
                                            : 'Check for a different edition or duplicate',
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      if (allowed && b.format.text)
                                        _textButton(b, running),
                                    ],
                                  ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (rules != null &&
                                    b.source != null &&
                                    !b.ambiguous &&
                                    !b.differentEdition)
                                  IconButton(
                                    tooltip: rules.matchesGroup(b)
                                        ? 'Kept by group'
                                        : rules.pinned(b)
                                        ? 'Unpin book'
                                        : 'Keep offline',
                                    onPressed:
                                        running ||
                                            _saving ||
                                            rules.matchesGroup(b) ||
                                            widget.storage!.invalid
                                        ? null
                                        : () => _toggle(downloadId(b)),
                                    icon: Icon(
                                      rules.pinned(b)
                                          ? Icons.push_pin_rounded
                                          : Icons.push_pin_outlined,
                                      color: rules.pinned(b)
                                          ? colors.primary
                                          : null,
                                    ),
                                  ),
                                ready
                                    ? Icon(
                                        Icons.offline_pin_rounded,
                                        color: colors.primary,
                                      )
                                    : allowed
                                    ? Checkbox(
                                        value: selected,
                                        onChanged: running
                                            ? null
                                            : (v) =>
                                                  queue.toggle([b], v == true),
                                      )
                                    : const Icon(Icons.info_outline_rounded),
                              ],
                            ),
                            onTap: allowed && !running && !_saving
                                ? () => queue.toggle([b], !selected)
                                : null,
                          ),
                        );
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 10, 18, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (running) ...[
                          Text(
                            '$status ${queue.finished + 1} of ${queue.total} · ${queue.active!.title}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 8),
                          LinearProgressIndicator(
                            value: (queue.finished + fraction) / queue.total,
                          ),
                          const SizedBox(height: 8),
                          if (widget.sharedQueue != null)
                            TextButton.icon(
                              onPressed: () => Navigator.pop(context),
                              icon: const Icon(Icons.library_books_rounded),
                              label: const Text('Keep downloading on shelf'),
                            ),
                          OutlinedButton(
                            onPressed: queue.stop,
                            child: const Text('Stop downloads'),
                          ),
                        ] else ...[
                          if (queue.error != null)
                            Text(
                              queue.error!,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: colors.error),
                            ),
                          if (n > 0)
                            Text(
                              '${_size(queue.packageBytes)} to download · ${_size(queue.expandedBytes)} installed',
                              style: theme.textTheme.bodySmall,
                              textAlign: TextAlign.center,
                            ),
                          if (done)
                            const Text(
                              'Download complete',
                              textAlign: TextAlign.center,
                            ),
                          if (!done && queue.total > 0 && queue.error == null)
                            Text(
                              'Stopped · ${queue.finished} of ${queue.total} saved',
                              textAlign: TextAlign.center,
                            ),
                          const SizedBox(height: 6),
                          if (n > 0 || choices.isNotEmpty)
                            FilledButton.icon(
                              onPressed: n == 0 ? null : queue.run,
                              icon: const Icon(Icons.download_rounded),
                              label: Text(
                                n == 0
                                    ? 'Download selected'
                                    : 'Download $n ${n == 1 ? "book" : "books"}',
                              ),
                            ),
                          if (n == 0 && choices.isEmpty)
                            FilledButton(
                              onPressed: () => Navigator.pop(context),
                              child: const Text('Done'),
                            ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
