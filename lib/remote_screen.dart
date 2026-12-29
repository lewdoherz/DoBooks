import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'appearance.dart';
import 'book.dart';
import 'library.dart';
import 'remote_input.dart';
import 'remote_library.dart';
import 'remote_upload.dart';

String _safeMessage(Object error) {
  if (error is RemoteLibraryException) return error.message;
  if (error is FormatException) return error.message;
  return 'This action could not be completed. Check the connection and available storage, then try again.';
}

class RemoteLibrariesScreen extends StatefulWidget {
  const RemoteLibrariesScreen({
    super.key,
    required this.library,
    required this.appearance,
    required this.onRead,
    this.selectBook,
    this.openSavedLibrary = false,
    this.connection,
    this.pinned,
  });

  final bool openSavedLibrary;
  final bool Function(String id)? pinned;
  final RemoteLibrary? connection;
  final BookLibrary library;
  final AppearanceController appearance;
  final Future<void> Function(ReaderBook) onRead;
  final void Function(RemoteServerConfig, RemoteBookEntry)? selectBook;

  @override
  State<RemoteLibrariesScreen> createState() => _RemoteLibrariesScreenState();
}

class _RemoteLibrariesScreenState extends State<RemoteLibrariesScreen> {
  final _invite = TextEditingController();
  RemoteLibrary? _remote;
  String? _updating;
  RemoteServerConfig? _selected;
  bool _busy = true;
  String? _error, _notice;
  Future<void> Function()? _retry;
  int _localRevision = 0;
  final _localCopies = <String, Future<bool>>{};
  final _coverFiles = <String, Future<File?>>{};
  final _primaryFocus = FocusNode(debugLabel: 'Remote library primary action');

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    setState(() {
      _busy = true;
      _error = null;
      _retry = null;
    });
    try {
      final remote =
          widget.connection ?? await RemoteLibrary.open(widget.library);
      if (!mounted) {
        if (widget.connection == null) await remote.close();
        return;
      }
      _remote = remote;
      remote.addListener(_changed);
      if (widget.openSavedLibrary && remote.servers.length == 1) {
        _selected = remote.servers.single;
      }
      setState(() {
        _busy = false;
        _error = null;
        _retry = null;
      });
      _focusPrimary();
      if (_selected case final server?) unawaited(_syncCatalog(server));
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = _message(error);
          _retry = _open;
        });
      }
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _focusPrimary() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_busy) _primaryFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    final remote = _remote;
    if (remote != null) {
      remote.removeListener(_changed);
      if (widget.connection == null) {
        unawaited(remote.close().catchError((Object _) {}));
      }
    }
    _invite.dispose();
    _primaryFocus.dispose();
    super.dispose();
  }

  String _message(Object error) => _safeMessage(error);

  Future<void> _run(
    Future<void> Function() action, {
    String? success,
    String? Function()? result,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
      _retry = null;
    });
    try {
      await action();
      if (mounted) {
        setState(() {
          _notice = result?.call() ?? success;
          _localRevision++;
          _localCopies.clear();
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          if (error is RemoteLibraryException &&
              error.code == 'upload-cancelled') {
            _notice = error.message;
          } else if (error is RemoteLibraryException &&
              error.code == 'cancelled') {
            _notice =
                'Download cancelled. No incomplete copy is available offline.';
          } else {
            _error = _message(error);
            _retry = () => _run(action, success: success, result: result);
          }
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _focusPrimary();
      }
    }
  }

  Future<void> _chooseUpload(RemoteServerConfig server) async {
    if (_busy) return;
    String? path;
    try {
      path = (await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['abook'],
        dialogTitle: 'Upload a prepared book to ${server.name}',
      ))?.path;
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not open the file picker.');
    }
    if (path == null || !mounted || server != _selected) return;
    final file = File(path);
    var added = false;
    await _run(
      () async {
        added = await _remote!.uploadBook(server, file);
      },
      result: () => added
          ? 'Book added to your online library.'
          : 'This book is already in your online library.',
    );
  }

  void _backToServers() {
    if (_remote?.upload != null) return;
    setState(() {
      _selected = null;
      _error = null;
      _notice = null;
      _retry = null;
    });
    _focusPrimary();
  }

  // Let readers open their saved books even when a network check is pending.
  Future<void> _syncCatalog(RemoteServerConfig server) async {
    if (_updating == server.id) return;
    setState(() => _updating = server.id);
    try {
      await _remote!.refresh(server);
    } catch (error) {
      if (mounted && _selected == server && !_busy) {
        setState(() {
          _error = _message(error);
          _retry = () => _refresh(server);
        });
      }
    } finally {
      if (mounted && _updating == server.id) setState(() => _updating = null);
    }
  }

  Future<void> _connect() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = _notice = null;
      _retry = null;
    });
    try {
      final server = await _remote!.connect(_invite.text);
      if (!mounted) return;
      _invite.clear();
      setState(() => _selected = server);
      setState(() => _busy = false);
      await _syncCatalog(server);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error =
              error is RemoteLibraryException && error.code == 'unauthorized'
              ? 'This code has expired or was already used. Get a new invite and try again.'
              : _message(error);
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit([RemoteServerConfig? existing]) async {
    final result = await showDialog<RemoteServerConfig>(
      context: context,
      builder: (_) => _ServerEditor(remote: _remote!, existing: existing),
    );
    if (result != null && mounted) {
      setState(() {
        _selected = result;
        _error = null;
        _notice = 'Library saved. Downloaded copies stay on this device.';
      });
      await _refresh(result);
    }
    _focusPrimary();
  }

  Future<void> _refresh(RemoteServerConfig server) => _run(() async {
    await _remote!.refresh(server);
  }, success: 'Catalog updated.');

  Future<bool> _confirm(String title, String detail, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(child: Text(detail)),
          ),
          actions: [
            RemoteFocusFrame(
              child: TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Keep'),
              ),
            ),
            RemoteFocusFrame(
              child: FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(action),
              ),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _removeServer(RemoteServerConfig server) async {
    if (!await _confirm(
      'Remove ${server.name}?',
      'Removing this connection clears its search cache and ebook-only downloads. Complete books, notes and reading positions stay here.',
      'Remove server',
    )) {
      return;
    }
    await _run(() async {
      await _remote!.removeServer(server.id);
      if (mounted) _selected = null;
    }, success: 'Server removed. Local books and reading positions were kept.');
  }

  Future<void> _read(RemoteServerConfig server, RemoteBookEntry entry) =>
      _run(() async {
        if (widget.selectBook != null) {
          widget.selectBook!(server, entry);
          return;
        }
        final book = await _remote!.openBook(server, entry);
        try {
          if (mounted) await widget.onRead(book);
        } finally {
          await _remote!.releasePlayback(book);
        }
      });

  Future<void> _bookActions(
    RemoteServerConfig server,
    RemoteBookEntry entry,
  ) async {
    final bool local;
    try {
      local = await _remote!.isDownloaded(entry.id);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = _message(error);
          _retry = () => _bookActions(server, entry);
        });
      }
      return;
    }
    if (!mounted) return;
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(entry.title),
        content: SizedBox(
          width: 560,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .5,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (entry.author.isNotEmpty) Text(entry.author),
                  const SizedBox(height: 12),
                  Text(
                    local
                        ? 'Complete local copy available. Read uses that copy without streaming.'
                        : 'Stream without storing the audio, or download a complete copy for offline reading. Streaming needs this server online.',
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Package: ${_bytes(entry.packageBytes)} · Expanded: ${_bytes(entry.expandedBytes)}',
                  ),
                  const SizedBox(height: 16),
                  RemoteFocusFrame(
                    child: FilledButton.icon(
                      autofocus: true,
                      onPressed: () => Navigator.pop(context, 'read'),
                      icon: const Icon(Icons.menu_book),
                      label: Text(local ? 'Read local copy' : 'Stream / read'),
                    ),
                  ),
                  const SizedBox(height: 12),
                  RemoteFocusFrame(
                    child: OutlinedButton.icon(
                      onPressed: () =>
                          Navigator.pop(context, local ? 'remove' : 'download'),
                      icon: Icon(
                        local ? Icons.delete_outline : Icons.download_outlined,
                      ),
                      label: Text(
                        local
                            ? 'Remove local copy'
                            : 'Download for offline use',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          RemoteFocusFrame(
            child: TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Back'),
            ),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'read':
        await _read(server, entry);
      case 'download':
        await _run(() async {
          await _remote!.downloadBook(server, entry);
        }, success: 'Download complete. This book is available offline.');
      case 'remove':
        if (widget.pinned?.call(entry.id) == true) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'This copy is protected. Check your pins in Offline library first.',
              ),
            ),
          );
          return;
        }
        if (await _confirm(
          'Remove local copy?',
          'The downloaded book is deleted from this device. Reading position is kept. The server copy is not changed.',
          'Remove local copy',
        )) {
          await _run(
            () => _remote!.removeDownload(entry.id),
            success: 'Local copy removed. Reading position kept.',
          );
        }
    }
    _focusPrimary();
  }

  Widget _button(
    String label,
    VoidCallback? onPressed, {
    IconData? icon,
    bool primary = false,
  }) => RemoteFocusFrame(
    child: OutlinedButton.icon(
      focusNode: primary ? _primaryFocus : null,
      autofocus: primary,
      onPressed: onPressed,
      icon: Icon(icon ?? Icons.chevron_right),
      label: Text(label),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final remote = _remote;
    final server = _selected;
    final entries = server == null
        ? <RemoteBookEntry>[]
        : remote!.cachedBooks(server.id);
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
      },
      child: Actions(
        actions: {
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) {
              if (server != null) {
                _backToServers();
              } else {
                Navigator.maybePop(context);
              }
              return null;
            },
          ),
        },
        child: PopScope(
          canPop: server == null,
          onPopInvokedWithResult: (didPop, result) {
            if (!didPop && _selected != null) _backToServers();
          },
          child: Scaffold(
            appBar: AppBar(
              leading: server == null
                  ? null
                  : IconButton(
                      tooltip: 'Back to servers',
                      onPressed: _backToServers,
                      icon: const Icon(Icons.arrow_back),
                    ),
              title: Text(server?.name ?? 'Online library'),
            ),
            body: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1050),
                child: Column(
                  children: [
                    if (_busy || _updating == server?.id && server != null)
                      const LinearProgressIndicator(),
                    Expanded(
                      child: CustomScrollView(
                        slivers: [
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(24, 16, 24, 12),
                            sliver: SliverToBoxAdapter(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (server == null) ...[
                                    Text(
                                      'Connect your library',
                                      style: Theme.of(context)
                                          .textTheme
                                          .headlineSmall,
                                    ),
                                    const SizedBox(height: 8),
                                    const Text(
                                      'Paste the address and code from your server once on each device.',
                                    ),
                                    const SizedBox(height: 12),
                                    TextField(
                                      controller: _invite,
                                      key: const ValueKey('library-invite'),
                                      enabled: !_busy && remote != null,
                                      autocorrect: false,
                                      enableSuggestions: false,
                                      textInputAction: TextInputAction.done,
                                      onSubmitted: (_) => _connect(),
                                      decoration: const InputDecoration(
                                        labelText: 'Library invite',
                                        hintText: 'books.example.com 123456',
                                        prefixIcon: Icon(Icons.cloud_outlined),
                                        border: OutlineInputBorder(),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    Wrap(
                                      spacing: 10,
                                      runSpacing: 8,
                                      children: [
                                        FilledButton.icon(
                                          icon: const Icon(Icons.link),
                                          onPressed: _busy || remote == null
                                              ? null
                                              : _connect,
                                          label: const Text('Connect'),
                                        ),
                                        _button(
                                          'Manual setup',
                                          _busy || remote == null
                                              ? null
                                              : () => _edit(),
                                          icon: Icons.tune,
                                        ),
                                      ],
                                    ),
                                  ] else ...[
                                    Text(
                                      server.baseUrl,
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium,
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      entries.any(
                                            (book) => book.syncManifest != null,
                                          )
                                          ? 'Reading progress syncs across your devices. Tap a book to read.'
                                          : 'Tap a book to read. Use the book menu to keep an offline copy.',
                                    ),
                                    if ((_error == null
                                            ? remote?.storage(server)
                                            : null)
                                        case final RemoteStorage storage) ...[
                                      const SizedBox(height: 12),
                                      _ServerStorage(storage),
                                    ],
                                    const SizedBox(height: 12),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 8,
                                      children: [
                                        _button(
                                          'Refresh',
                                          _busy || _updating == server.id
                                              ? null
                                              : () => _refresh(server),
                                          icon: Icons.refresh,
                                          primary: true,
                                        ),
                                        if (Platform.isWindows &&
                                            remote!.canUpload(server))
                                          _button(
                                            'Upload book',
                                            _busy || _updating == server.id
                                                ? null
                                                : () => _chooseUpload(server),
                                            icon: Icons.cloud_upload_outlined,
                                          ),
                                        _button(
                                          'Check connection',
                                          _busy
                                              ? null
                                              : () => _run(
                                                  () => remote!.check(server),
                                                  success:
                                                      'Connection verified.',
                                                ),
                                          icon: Icons.wifi,
                                        ),
                                        _button(
                                          'Edit / pair',
                                          _busy ? null : () => _edit(server),
                                          icon: Icons.edit_outlined,
                                        ),
                                        _button(
                                          'Remove server',
                                          _busy
                                              ? null
                                              : () => _removeServer(server),
                                          icon: Icons.link_off,
                                        ),
                                      ],
                                    ),
                                  ],
                                  if (_error != null)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 12),
                                      child: Semantics(
                                        liveRegion: true,
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              _error!,
                                              style: TextStyle(
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .error,
                                              ),
                                            ),
                                            if (server != null)
                                              const Text(
                                                'Saved books below remain browsable. Local copies can still be read.',
                                              ),
                                            if (_retry != null)
                                              _button(
                                                'Retry',
                                                _busy
                                                    ? null
                                                    : () => _retry?.call(),
                                                icon: Icons.refresh,
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  if (_notice != null)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 12),
                                      child: Semantics(
                                        liveRegion: true,
                                        child: Text(_notice!),
                                      ),
                                    ),
                                  if (!_busy &&
                                      (server == null
                                          ? remote?.servers.isEmpty ?? false
                                          : entries.isEmpty))
                                    Padding(
                                      padding: const EdgeInsets.only(top: 24),
                                      child: Text(
                                        server == null
                                            ? 'For a local PC or a custom name, choose Manual setup.'
                                            : _updating != null
                                            ? 'Looking for books…'
                                            : 'No books yet. Add .abook files on your server and refresh.',
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            sliver: SliverList(
                              delegate: SliverChildBuilderDelegate(
                                (context, index) {
                                  if (server == null) {
                                    final item = remote!.servers[index];
                                    return Padding(
                                      padding: const EdgeInsets.only(
                                        bottom: 12,
                                      ),
                                      child: RemoteFocusFrame(
                                        child: OutlinedButton(
                                          style: OutlinedButton.styleFrom(
                                            alignment: Alignment.centerLeft,
                                            padding: const EdgeInsets.all(20),
                                          ),
                                          onPressed: _busy
                                              ? null
                                              : () {
                                                  setState(() {
                                                    _selected = item;
                                                    _notice = null;
                                                    _error = null;
                                                    _retry = null;
                                                  });
                                                  _focusPrimary();
                                                  if (widget.openSavedLibrary) {
                                                    unawaited(
                                                      _syncCatalog(item),
                                                    );
                                                  }
                                                },
                                          child: ListTile(
                                            contentPadding: EdgeInsets.zero,
                                            title: Text(item.name),
                                            subtitle: Text(item.baseUrl),
                                            trailing: const Icon(
                                              Icons.chevron_right,
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  }
                                  final entry = entries[index];
                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 12),
                                    child: RemoteFocusFrame(
                                      child: OutlinedButton(
                                        key: ValueKey(
                                          'remote-book-${entry.id}',
                                        ),
                                        style: OutlinedButton.styleFrom(
                                          alignment: Alignment.centerLeft,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 16,
                                            vertical: 14,
                                          ),
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(
                                              18,
                                            ),
                                          ),
                                          side: BorderSide(
                                            color: Theme.of(context)
                                                .colorScheme
                                                .outlineVariant,
                                          ),
                                        ),
                                        onPressed: _busy
                                            ? null
                                            : () => _read(server, entry),
                                        child: Row(
                                          children: [
                                            if (entry.coverPath == null)
                                              const Icon(
                                                Icons.auto_stories_outlined,
                                                size: 32,
                                              )
                                            else
                                              SizedBox(
                                                width: 64,
                                                height: 88,
                                                child: FutureBuilder<File?>(
                                                  future: _coverFiles.putIfAbsent(
                                                    '${server.id}/${entry.id}/${entry.revision}',
                                                    () => remote!.covers.load(
                                                      server,
                                                      entry,
                                                    ),
                                                  ),
                                                  builder: (context, snapshot) {
                                                    final file = snapshot.data;
                                                    if (file == null) {
                                                      return const Icon(
                                                        Icons
                                                            .auto_stories_outlined,
                                                      );
                                                    }
                                                    return Image.file(
                                                      file,
                                                      width: 64,
                                                      height: 88,
                                                      cacheWidth: 128,
                                                      cacheHeight: 176,
                                                      semanticLabel:
                                                          'Book artwork',
                                                      fit: BoxFit.contain,
                                                      errorBuilder:
                                                          (
                                                            context,
                                                            error,
                                                            stack,
                                                          ) => const Icon(
                                                            Icons
                                                                .auto_stories_outlined,
                                                          ),
                                                    );
                                                  },
                                                ),
                                              ),
                                            const SizedBox(width: 16),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    entry.title,
                                                    style: Theme.of(context)
                                                        .textTheme
                                                        .titleLarge
                                                        ?.copyWith(
                                                          fontFamily:
                                                              'ReaderSerif',
                                                          fontWeight:
                                                              FontWeight.w600,
                                                        ),
                                                  ),
                                                  if (entry.author.isNotEmpty)
                                                    Text(entry.author),
                                                  FutureBuilder<bool>(
                                                    key: ValueKey(
                                                      '${entry.id}-$_localRevision',
                                                    ),
                                                    future: _localCopies
                                                        .putIfAbsent(
                                                          entry.id,
                                                          () => remote!
                                                              .isDownloaded(
                                                                entry.id,
                                                              ),
                                                        ),
                                                    builder: (_, snapshot) => Text(
                                                      snapshot.data == true
                                                          ? 'Local copy · available offline'
                                                          : 'Remote book · ${_bytes(entry.packageBytes)}',
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            IconButton(
                                              key: ValueKey(
                                                'book-options-${entry.id}',
                                              ),
                                              tooltip: 'Book options',
                                              onPressed: _busy
                                                  ? null
                                                  : () => _bookActions(
                                                      server,
                                                      entry,
                                                    ),
                                              icon: const Icon(Icons.more_vert),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                },
                                childCount: server == null
                                    ? remote?.servers.length ?? 0
                                    : entries.length,
                              ),
                            ),
                          ),
                          const SliverToBoxAdapter(child: SizedBox(height: 24)),
                        ],
                      ),
                    ),
                    if (remote?.upload case final transfer?)
                      _uploadPanel(transfer),
                    if (remote?.download case final status?)
                      _downloadPanel(status),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _uploadPanel(RemoteUpload transfer) {
    final sending = transfer.phase == 'Uploading' && transfer.total > 0;
    final progress = sending ? transfer.sent / transfer.total : null;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    transfer.file.uri.pathSegments.last,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 6),
                  LinearProgressIndicator(value: progress),
                  const SizedBox(height: 6),
                  Text(
                    progress == null
                        ? transfer.phase
                        : 'Uploading · ${(progress * 100).floor()}% · ${(transfer.sent / 1048576).toStringAsFixed(1)} of ${(transfer.total / 1048576).toStringAsFixed(1)} MiB',
                  ),
                ],
              ),
            ),
            if (!transfer.committing)
              TextButton(
                onPressed: transfer.cancelled ? null : transfer.cancel,
                child: const Text('Pause upload'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _downloadPanel(RemoteDownloadStatus status) => Material(
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Download · ${status.phase}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Text(
                  '${_bytes(status.receivedBytes)} / ${_bytes(status.totalBytes)}',
                ),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: status.totalBytes > 0
                      ? (status.receivedBytes / status.totalBytes).clamp(
                          0.0,
                          1.0,
                        )
                      : null,
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          RemoteFocusFrame(
            child: FilledButton(
              onPressed: status.cancelling ? null : _remote!.cancelDownload,
              child: Text(
                status.cancelling ? 'Cancelling…' : 'Cancel download',
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _ServerStorage extends StatelessWidget {
  const _ServerStorage(this.storage);
  final RemoteStorage storage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final free = storage.freeBytes;
    final reserve = storage.reserveBytes;
    final low = free != null && reserve != null && free <= reserve;
    final accent = low ? colors.error : colors.primary;
    return Container(
      decoration: BoxDecoration(
        color: accent.withValues(alpha: .07),
        borderRadius: BorderRadius.circular(16),
      ),
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
      child: Row(
        children: [
          Icon(
            low ? Icons.warning_amber_rounded : Icons.dns_outlined,
            color: accent,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  free == null
                      ? 'Server storage'
                      : '${_bytes(free)} free on server',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  [
                    '${_bytes(storage.cacheBytes)} library cache',
                    if (reserve != null)
                      '${_bytes(reserve)} kept free for other services',
                  ].join('  ·  '),
                  style: theme.textTheme.bodySmall,
                ),
                if (low)
                  Text(
                    'Free up server space before uploading another book.',
                    style: TextStyle(color: accent),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _bytes(int count) {
  if (count >= 1 << 30) return '${(count / (1 << 30)).toStringAsFixed(2)} GiB';
  if (count < 1024) return '$count B';
  if (count < 1024 * 1024) return '${(count / 1024).toStringAsFixed(1)} KiB';
  return '${(count / (1024 * 1024)).toStringAsFixed(1)} MiB';
}

class _ServerEditor extends StatefulWidget {
  const _ServerEditor({required this.remote, this.existing});
  final RemoteLibrary remote;
  final RemoteServerConfig? existing;

  @override
  State<_ServerEditor> createState() => _ServerEditorState();
}

class _ServerEditorState extends State<_ServerEditor> {
  late final _name = TextEditingController(
    text: widget.existing?.name ?? 'Library',
  );
  late final _url = TextEditingController(
    text: widget.existing?.baseUrl ?? 'https://',
  );
  final _code = TextEditingController();
  late bool _http = widget.existing?.allowHttp ?? false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _input(
    String label,
    TextEditingController controller, {
    bool numeric = false,
  }) async {
    final value = await showRemoteInput(
      context,
      label: label,
      value: controller.text,
      numeric: numeric,
    );
    if (value != null && mounted) setState(() => controller.text = value);
  }

  Future<void> _save() async {
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      final url = _url.text.trim();
      final uri = Uri.tryParse(url);
      if (uri == null ||
          !['http', 'https'].contains(uri.scheme) ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment ||
          (uri.path.isNotEmpty && uri.path != '/')) {
        throw const FormatException(
          'Enter a bare http:// or https:// server address with no path, credentials or query.',
        );
      }
      if (uri.scheme == 'http' && !_http) {
        throw const FormatException(
          'HTTP needs explicit trusted-LAN consent below. Use HTTPS on untrusted networks.',
        );
      }
      if (_name.text.trim().isEmpty) {
        throw const FormatException('Enter a library name.');
      }
      final existing = widget.existing;
      RemoteServerConfig saved;
      if (existing != null &&
          _code.text.trim().isEmpty &&
          url == existing.baseUrl) {
        saved = RemoteServerConfig(
          id: existing.id,
          name: _name.text.trim(),
          baseUrl: url,
          token: existing.token,
          serverId: existing.serverId,
          allowHttp: _http,
        );
        await widget.remote.saveServer(saved);
      } else {
        if (!RegExp(r'^\d{6}$').hasMatch(_code.text.trim())) {
          throw const FormatException(
            'Enter the six-digit pairing code shown by the server owner. Changing the address requires pairing again.',
          );
        }
        saved = await widget.remote.pair(
          name: _name.text.trim(),
          baseUrl: url,
          code: _code.text.trim(),
          allowHttp: _http,
          configId: existing?.id,
        );
      }
      if (mounted) Navigator.pop(context, saved);
    } catch (error) {
      if (mounted) setState(() => _error = _safeMessage(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _field(
    String label,
    TextEditingController controller, {
    bool numeric = false,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      TextField(
        controller: controller,
        enabled: !_busy,
        keyboardType: numeric ? TextInputType.number : TextInputType.url,
        inputFormatters: numeric
            ? [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(6),
              ]
            : null,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
        autocorrect: false,
        enableSuggestions: false,
      ),
      const SizedBox(height: 4),
      RemoteFocusFrame(
        child: OutlinedButton.icon(
          autofocus: label == 'Server address',
          onPressed: _busy
              ? null
              : () => _input(label, controller, numeric: numeric),
          icon: const Icon(Icons.dialpad),
          label: Text(
            'On-screen ${numeric ? 'code keypad' : label.toLowerCase()}',
          ),
        ),
      ),
      const SizedBox(height: 12),
    ],
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: Text(
        widget.existing == null ? 'Add remote library' : 'Edit / pair library',
      ),
      content: SizedBox(
        width: 640,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .60,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Use a keyboard or the on-screen buttons. Ask the server owner for a fresh pairing code.',
                ),
                const SizedBox(height: 16),
                _field('Server address', _url),
                _field('Library name', _name),
                _field('Pairing code', _code, numeric: true),
                RemoteFocusFrame(
                  child: CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _http,
                    onChanged: _busy
                        ? null
                        : (value) => setState(() => _http = value ?? false),
                    title: const Text(
                      'Allow unencrypted HTTP on my trusted LAN',
                    ),
                    subtitle: const Text(
                      'HTTP exposes credentials and book content to this network. Use HTTPS elsewhere.',
                    ),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                ),
                if (widget.existing != null)
                  const Text(
                    'Leave the code empty to keep pairing at the same address. Enter a new code to pair again.',
                  ),
                if (_busy) const LinearProgressIndicator(),
                if (_error != null)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        RemoteFocusFrame(
          child: TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ),
        RemoteFocusFrame(
          child: FilledButton(
            onPressed: _busy ? null : _save,
            child: Text(
              widget.existing == null ? 'Pair and save' : 'Save / pair',
            ),
          ),
        ),
      ],
    ),
  );
}
