import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'appearance.dart';
import 'appearance_panel.dart';
import 'backup.dart';
import 'book.dart';
import 'bookshelf.dart';
import 'branding.dart';
import 'library.dart';
import 'preparation.dart';
import 'reader.dart';
import 'reading_sync.dart';
import 'remote_screen.dart';
import 'windows_terms.dart';

Future<void> main(List<String> arguments) => launchReader(arguments);

Future<void> launchReader(
  List<String> arguments, {
  Widget Function(Directory)? serverScreenBuilder,
}) async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final library = await BookLibrary.open();
    final appearance = await AppearanceController.load(
      File('${library.root.parent.path}/appearance.json'),
    );
    registerReaderFontLicenses();
    if (Platform.isWindows && !await requestWindowsTermsAcceptance()) return;
    runApp(
      ReaderApp(
        library: library,
        appearance: appearance,
        initialPackage: arguments.isEmpty ? null : arguments.first,
        serverScreenBuilder: serverScreenBuilder,
      ),
    );
  } catch (error) {
    runApp(
      MaterialApp(
        home: Scaffold(
          body: Center(child: SelectableText('Cannot start $appName: $error')),
        ),
      ),
    );
  }
}

class ReaderApp extends StatelessWidget {
  final BookLibrary library;
  final AppearanceController appearance;
  final String? initialPackage;
  final Widget Function(Directory)? serverScreenBuilder;
  const ReaderApp({
    super.key,
    required this.library,
    required this.appearance,
    this.initialPackage,
    this.serverScreenBuilder,
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: appearance,
    builder: (context, _) => MaterialApp(
      title: appName,
      debugShowCheckedModeBanner: false,
      theme: appearance.value.theme(Brightness.light),
      darkTheme: appearance.value.theme(Brightness.dark),
      themeMode: appearance.value.themeMode,
      home: LibraryScreen(
        library: library,
        appearance: appearance,
        initialPackage: initialPackage,
        serverScreenBuilder: serverScreenBuilder,
      ),
    ),
  );
}

class LibraryScreen extends StatefulWidget {
  final BookLibrary library;
  final AppearanceController appearance;
  final String? initialPackage;
  final Widget Function(Directory)? serverScreenBuilder;
  const LibraryScreen({
    super.key,
    required this.library,
    required this.appearance,
    this.initialPackage,
    this.serverScreenBuilder,
  });
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  List<ReaderBook> _books = [];
  final Map<String, Future<ReadingProgress>> _positions = {};
  String? _recent;
  bool _busy = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    if (widget.initialPackage != null) {
      await _import(() => widget.library.importPackage(widget.initialPackage!));
    } else {
      await _refresh();
    }
  }

  Future<void> _refresh() async {
    try {
      final books = await widget.library.books();
      final recent = await widget.library.mostRecent(books);
      if (mounted) {
        setState(() {
          _books = books;
          _recent = recent;
          _positions.clear();
          _error = widget.library.warnings.isEmpty
              ? null
              : widget.library.warnings.join('\n');
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choosePackage() async {
    try {
      // Android document providers frequently label .abook as application/zip
      // or application/octet-stream. Validate the actual package, not its MIME.
      final result = await FilePicker.pickFile(
        type: Platform.isAndroid ? FileType.any : FileType.custom,
        allowedExtensions: Platform.isAndroid ? null : ['abook'],
      );
      if (result != null) {
        await _import(() => widget.library.importPickedPackage(result));
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _import(Future<ReaderBook> Function() operation) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    ReaderBook? imported;
    try {
      imported = await operation();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
    final error = _error;
    await _refresh();
    if (error != null && mounted) setState(() => _error = error);
    if (imported != null && mounted) await _read(imported);
  }

  bool _opening = false;

  Future<bool> _choosePlace(
    ReadingProgress device,
    ReadingProgress online,
  ) async {
    if (!mounted) throw StateError('Reader closed');
    String label(ReadingProgress value) {
      final time = Duration(milliseconds: value.positionMs);
      return 'Track ${value.track + 1} · ${time.toString().split('.').first}';
    }

    final useDevice = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Where should we resume?'),
        content: const Text(
          'Both places have changed. Choose the position to use across your devices.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('This device · ${label(device)}'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text('Online library · ${label(online)}'),
          ),
        ],
      ),
    );
    if (useDevice == null) throw StateError('Choice deferred');
    return useDevice;
  }

  Future<void> _read(ReaderBook book) async {
    if (_opening) return;
    _opening = true;
    try {
      ReaderBook? next = book;
      while (next != null && mounted) {
        final current = next!;
        next = null;
        await _openReader(current, (target) => next = target);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      _opening = false;
    }
  }

  Future<void> _openReader(
    ReaderBook book,
    ValueChanged<ReaderBook> switchBook,
  ) async {
    final local = await widget.library.progress(book);
    final sync = await ReadingSync.find(widget.library, book);
    final progress = sync == null
        ? local
        : await sync.resolve(local, _choosePlace);
    if (!mounted) return;
    _positions[book.id] = Future.value(progress);
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ReaderScreen(
          book: book,
          progress: progress,
          appearance: widget.appearance,
          syncStatus: sync?.status,
          shelf: _books,
          switchBook: switchBook,
          onProgress: (value) async {
            await widget.library.saveProgress(book, value);
            _positions[book.id] = Future.value(value);
            sync?.schedule(value);
          },
        ),
      ),
    );
    if (sync != null) {
      await sync.flush();
      if (mounted &&
          (sync.status.value == SyncState.conflict ||
              sync.status.value == SyncState.offline)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              sync.status.value == SyncState.conflict
                  ? 'Another device moved. Both places are saved. Choose one when you reopen the book.'
                  : 'Saved on this device. Reopen the book online to sync your place.',
            ),
          ),
        );
      }
    }
    if (mounted) {
      setState(() {
        _recent = book.id;
      });
    }
  }

  Future<void> _backup(String action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    String? note;
    try {
      if (action == 'save' || action == 'export') {
        final backup = await ReadingBackup.capture(
          widget.library,
          _books,
          widget.appearance.value,
        );
        if (action == 'save') {
          final saved = await FilePicker.saveFile(
            fileName: ReadingBackup.filename,
            bytes: backup.encode(),
            mimeType: 'application/json',
            dialogTitle: 'Save positions and appearance',
          );
          if (saved != null) note = 'Reading positions and appearance saved.';
        } else {
          final dir = await FilePicker.getDirectoryPath(
            dialogTitle: 'Choose a folder for your backup',
          );
          if (dir == null) return;
          final folder = await backup.exportFolder(Directory(dir), _books);
          note =
              'Saved ${_books.length} books and reading data in ${folder.path}';
        }
      } else {
        final selected = await FilePicker.pickFile(
          type: Platform.isAndroid ? FileType.any : FileType.custom,
          allowedExtensions: Platform.isAndroid ? null : ['json'],
        );
        if (selected == null) return;
        final data = await ReadingBackup.read(
          selected.readAsByteStream().cast<List<int>>(),
        );
        if (!mounted) return;
        final approved = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Restore reading data?'),
            content: Text(
              'Restore appearance and replace ${data.positions.length} saved positions by book ID? Your books and connections will stay on this device.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Restore'),
              ),
            ],
          ),
        );
        if (approved != true || !mounted) return;
        await data.restore(widget.library, _books, widget.appearance);
        _positions.clear();
        note =
            'Reading data restored. Open the matching .abook files to resume.';
      }
      if (mounted && note != null) {
        messenger.showSnackBar(SnackBar(content: Text(note)));
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not complete the backup operation. Check the selected file and storage space.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remoteLibraries() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => RemoteLibrariesScreen(
          library: widget.library,
          appearance: widget.appearance,
          onRead: _read,
          openSavedLibrary: true,
        ),
      ),
    );
    if (mounted) await _refresh();
  }

  Future<void> _hostLibrary() async {
    final builder = widget.serverScreenBuilder;
    if (builder == null) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => builder(widget.library.root.parent)),
    );
  }

  Future<void> _prepare() async {
    final output = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const PreparationScreen()),
    );
    if (output != null && mounted) {
      await _import(() => widget.library.importPackage(output));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final empty = _books.isEmpty && !_busy;
    final desk = useReadingDesk(context);
    final current =
        _books.where((b) => b.id == _recent).firstOrNull ?? _books.firstOrNull;
    final others = _books.where((b) => b != current).toList();
    Future<ReadingProgress> position(ReaderBook book) =>
        _positions.putIfAbsent(book.id, () => widget.library.progress(book));
    final actions = [
      FilledButton.icon(
        onPressed: _busy ? null : _choosePackage,
        icon: const Icon(Icons.add_rounded),
        label: const Text('Open reading book'),
      ),
      OutlinedButton.icon(
        onPressed: _busy ? null : _remoteLibraries,
        icon: const Icon(Icons.cloud_outlined, size: 19),
        label: const Text('Online library'),
      ),
      if (Platform.isWindows)
        OutlinedButton.icon(
          onPressed: _busy ? null : _prepare,
          icon: const Icon(Icons.auto_awesome),
          label: const Text('Prepare on this PC'),
        ),
    ];
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Icon(Icons.auto_stories_rounded, size: 26, color: colors.primary),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                appName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.primary,
                  fontFamily: 'ReaderSerif',
                  fontWeight: FontWeight.bold,
                  fontSize: 21,
                  letterSpacing: -.5,
                ),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Appearance',
            onPressed: () => showAppearancePanel(context, widget.appearance),
            icon: const Text(
              'Aa',
              style: TextStyle(
                fontFamily: 'ReaderSerif',
                fontSize: 20,
                letterSpacing: -.7,
              ),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'Library tools',
            onSelected: (action) {
              switch (action) {
                case 'save':
                case 'restore':
                case 'export':
                  _backup(action);
                case 'host':
                  _hostLibrary();
                case 'about':
                  showLicensePage(
                    context: context,
                    applicationName: appName,
                    applicationVersion: appVersion,
                  );
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'save',
                enabled: !_busy,
                child: const Text('Back up reading data'),
              ),
              PopupMenuItem(
                value: 'restore',
                enabled: !_busy,
                child: const Text('Restore reading data'),
              ),
              if (Platform.isWindows)
                PopupMenuItem(
                  value: 'export',
                  enabled: !_busy && _books.isNotEmpty,
                  child: const Text('Export books and reading data'),
                ),
              if (widget.serverScreenBuilder != null)
                PopupMenuItem(
                  value: 'host',
                  enabled: !_busy,
                  child: const Text('Host on this PC'),
                ),
              const PopupMenuItem(
                value: 'about',
                child: Text('About $appName'),
              ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: desk ? 1280 : 960),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final narrow = constraints.maxWidth < 540;
                return CustomScrollView(
                  slivers: [
                    if (_busy)
                      const SliverToBoxAdapter(
                        child: LinearProgressIndicator(),
                      ),
                    if (_error != null)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: SelectableText(
                            _error!,
                            style: TextStyle(color: colors.error),
                          ),
                        ),
                      ),
                    if (empty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Container(
                            constraints: const BoxConstraints(maxWidth: 470),
                            padding: const EdgeInsets.fromLTRB(28, 24, 28, 56),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const LibraryIllustration(),
                                const SizedBox(height: 24),
                                const Text(
                                  'Read along',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontFamily: 'ReaderSerif',
                                    fontSize: 34,
                                    height: 1.2,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  Platform.isWindows
                                      ? 'Pair an EPUB with its audiobook, or open a prepared .abook file to follow the narration.'
                                      : 'Open an .abook file to listen and follow each word as it’s read aloud.',
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodyLarge?.copyWith(
                                    color: colors.onSurfaceVariant,
                                    height: 1.55,
                                  ),
                                ),
                                const SizedBox(height: 28),
                                for (final action in actions)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 12),
                                    child: SizedBox(width: 270, child: action),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      )
                    else if (current != null) ...[
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(20, 24, 20, 16),
                        sliver: SliverToBoxAdapter(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                desk ? 'Reading desk' : 'Bookshelf',
                                style: const TextStyle(
                                  fontFamily: 'ReaderSerif',
                                  fontSize: 32,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 16),
                              if (narrow && actions.length == 2)
                                Row(
                                  children: [
                                    Expanded(child: actions.first),
                                    const SizedBox(width: 8),
                                    IconButton.outlined(
                                      tooltip: 'Online library',
                                      onPressed: _busy
                                          ? null
                                          : _remoteLibraries,
                                      icon: const Icon(
                                        Icons.cloud_outlined,
                                        size: 21,
                                      ),
                                    ),
                                  ],
                                )
                              else
                                Wrap(
                                  spacing: 10,
                                  runSpacing: 10,
                                  children: actions,
                                ),
                              const SizedBox(height: 8),
                            ],
                          ),
                        ),
                      ),
                      if (desk)
                        SliverFillRemaining(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              DeskRail(
                                books: _books,
                                selected: current,
                                onSelect: (value) {
                                  setState(() => _recent = value.id);
                                },
                              ),
                              Expanded(
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.all(24),
                                  child: ContinueBook(
                                    wide: true,
                                    book: current,
                                    progress: position(current),
                                    onOpen: _busy ? null : () => _read(current),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      else ...[
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                          sliver: SliverToBoxAdapter(
                            child: ContinueBook(
                              book: current,
                              progress: position(current),
                              onOpen: _busy ? null : () => _read(current),
                            ),
                          ),
                        ),
                        if (others.isNotEmpty)
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(22, 0, 16, 14),
                            sliver: SliverToBoxAdapter(
                              child: Text(
                                'On your shelf',
                                style: theme.textTheme.titleLarge,
                              ),
                            ),
                          ),
                        SliverPadding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          sliver: SliverList.builder(
                            itemCount: others.length,
                            itemBuilder: (context, index) {
                              final book = others[index];
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 14),
                                child: ShelfBook(
                                  key: ValueKey(book.id),
                                  book: book,
                                  progress: position(book),
                                  onTap: _busy ? null : () => _read(book),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
