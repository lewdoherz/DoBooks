import 'dart:io';
import 'dart:async';
import 'dart:convert';

import 'remote_library.dart';
import 'unified_shelf.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'notebook.dart';
import 'desk_notebook.dart';
import 'notebook_page.dart';

import 'appearance.dart';
import 'style_sync.dart';
import 'appearance_panel.dart';
import 'backup.dart';
import 'book.dart';
import 'bookshelf.dart';
import 'book_details.dart';
import 'book_page.dart';
import 'editions.dart';
import 'linked_preparation.dart';
import 'editions_page.dart';
import 'catalog_search.dart';
import 'catalog_page.dart';
import 'shelf_catalog.dart';
import 'detail_editor.dart';
import 'branding.dart';
import 'add_books.dart';
import 'import_queue.dart';
import 'imports_page.dart';
import 'transfer_queue.dart';
import 'transfers_page.dart';
import 'standalone.dart';
import 'library.dart';
import 'library_review.dart';
import 'metadata_page.dart';
import 'automatic_metadata.dart';
import 'listening.dart';
import 'listening_panel.dart';
import 'offline_library.dart';
import 'offline_rules.dart';
import 'shelf_activity.dart';
import 'activity_panel.dart';
import 'recent_books.dart';
import 'preparation.dart';
import 'preparation_queue.dart';
import 'synchronization_workspace.dart';
import 'timing_draft.dart';
import 'timing_editor.dart';
import 'alignment_page.dart';
import 'alignment_review.dart';
import 'reader.dart';
import 'playback_session.dart';
import 'reading_sync.dart';
import 'reading_plan.dart';
import 'plan_panel.dart';
import 'queue_strip.dart';
import 'passage_store.dart';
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

class _LibraryScreenState extends State<LibraryScreen>
    with WidgetsBindingObserver {
  List<ReaderBook> _books = [];
  late final _shelf = UnifiedShelf(widget.library);
  late final _listening = ListeningLog(widget.library.root);
  RemoteLibrary? _remote;
  StyleSync? _styles;
  Future<void>? _connecting;
  Timer? _timer;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _shelfScroll = ScrollController();

  void _focusSearch() {
    if (!_searchFocus.canRequestFocus || !_shelfScroll.hasClients) return;
    _shelfScroll.jumpTo(0);
    _searchFocus.requestFocus();
    _search.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _search.text.length,
    );
  }

  void _clearSearch() {
    setState(() => _search.clear());
    _searchFocus.unfocus();
  }

  ShelfFilter _filter = ShelfFilter.all;
  ShelfSort _sort = ShelfSort.recent;
  bool _busy = true, _managing = false, _foreground = true;
  String? _selected, _error, _uploadTo;
  bool _includeStandalone = false;
  late final _transfers = TransferQueue(
    widget.library,
    onPublished: _didPublish,
  );
  Timer? _uploadRefresh;
  void _didPublish() {
    if (!mounted) return;
    _uploadRefresh?.cancel();
    _uploadRefresh = Timer(const Duration(milliseconds: 700), () {
      if (mounted) unawaited(_sync());
    });
  }

  final _selectedUploads = <String>{};
  bool _selectCovers = false;
  bool get _pickingBooks => _selectCovers || _selectedUploads.isNotEmpty;
  void _endSelection() {
    _selectCovers = false;
    _selectedUploads.clear();
  }

  void _toggleUpload(ShelfItem b) => setState(() {
    if (!_selectedUploads.add(b.id)) _selectedUploads.remove(b.id);
  });
  Future<void> _showTransfers({bool uploads = false}) async {
    await _connect();
    if (!mounted) return;
    final api = _remote;
    if (api == null) {
      _message('Could not open your saved libraries.');
      return;
    }
    final initial = Set<String>.of(_selectedUploads);
    if (_pickingBooks) setState(_endSelection);
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => TransfersPage(
          queue: _transfers,
          remote: api,
          imports: _imports,
          showQueue: uploads,
          initial: initial,
          locals: () => _books,
          openImports: () async {
            await _imports.load();
            if (mounted) {
              await Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (page) => ImportsPage(
                    _imports,
                    remote: api,
                    transfers: () => Navigator.pop(page),
                  ),
                ),
              );
            }
          },
          connect: _remoteLibraries,
          openDownloads: _offlineLibrary,
          downloadCount: () => _downloads?.selected.length ?? 0,
        ),
      ),
    );
    if (mounted) unawaited(_sync());
  }

  late final AutomaticMetadata _enrichment = AutomaticMetadata(
    _shelf,
    idle: () =>
        mounted &&
        _foreground &&
        !_busy &&
        !_transfer &&
        !_batch &&
        !_managing &&
        !_imports.working &&
        _importRefresh?.isActive != true,
    save: (change) async {
      await _shelf.saveImportedDetails(
        change.book,
        change.before,
        change.after,
      );
      _changed();
    },
  );
  late final _lookupReady = _enrichment.load();
  void _newBook(String id) {
    unawaited(
      _lookupReady.then((_) {
        if (mounted) _enrichment.added(id);
      }),
    );
  }

  late final _preparations = PreparationQueue(widget.library.root);
  late final _imports = ImportQueue(
    widget.library,
    onImported: _importsChanged,
    onNewBook: _newBook,
    publish: _transfers.enqueueInstalled,
  );
  Timer? _importRefresh;
  void _importsChanged() {
    if (!mounted) return;
    _importRefresh?.cancel();
    if (_locked || _opening || !_foreground) {
      _importRefresh = Timer(const Duration(seconds: 2), _importsChanged);
    } else {
      setState(() => _busy = true);
      unawaited(_refresh());
    }
  }

  Future<void> _showImports([List<String>? paths]) async {
    await _imports.load();
    if (!mounted) return;
    if (paths != null) unawaited(_imports.addPaths(paths));
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            ImportsPage(_imports, remote: _remote, transfers: _showTransfers),
      ),
    );
  }

  Future<void> _toggleDensity() async {
    try {
      await widget.appearance.update(
        widget.appearance.value.copyWith(
          compactCovers: !widget.appearance.value.compactCovers,
        ),
      );
      _changed();
    } catch (_) {
      _message('Could not save the cover size.');
    }
  }

  File get _preference =>
      File('${widget.library.root.parent.path}/upload-after-preparation.json');
  bool get _manualUpload =>
      _remote?.upload != null && _remote?.upload != _transfers.operation;
  bool get _transfer => _remote?.download != null || _manualUpload;
  PlaybackSession? _session;
  Widget? _activeReader;
  bool get _mini => _session?.collapsed == true;
  bool _active(ShelfItem item) {
    final book = _session?.item;
    return _mini &&
        book != null &&
        book.id == item.id &&
        book.source?.server.id == item.source?.server.id &&
        book.source?.entry.revision == item.source?.entry.revision;
  }

  bool get _locked =>
      _busy || (_opening && !_mini) || _transfer || _batch || _managing;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    PositionSync.deviceClass = !Platform.isAndroid
        ? 'PC'
        : MediaQuery.sizeOf(context).shortestSide >= 600
        ? 'Tablet'
        : 'Phone';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (Platform.isWindows) _drop.setMethodCallHandler(_onFiles);
    _listening.onGoalChanged = _syncListening;
    unawaited(_listening.load().then((_) => _changed()));
    _initialize();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _importRefresh?.cancel();
    _styles?.dispose();
    _remote?.removeListener(_changed);
    _enrichment.dispose();
    _preparations.dispose();
    _imports.dispose();
    _uploadRefresh?.cancel();
    _transfers.dispose();
    _downloads?.dispose();
    _session?.finish();
    if (Platform.isWindows) _drop.setMethodCallHandler(null);
    _listening.onGoalChanged = null;
    _searchFocus.dispose();
    _shelfScroll.dispose();
    _search.dispose();
    unawaited(_shelf.suspend());
    unawaited(_remote?.close());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) unawaited(_sync());
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _initialize() async {
    if (widget.initialPackage != null) {
      await _refresh();
      if (!mounted) return;
      await _import(() => widget.library.importPackage(widget.initialPackage!));
    } else {
      await _refresh();
    }
    if (mounted && Platform.isWindows) unawaited(_preparations.load());
    if (mounted) unawaited(_imports.load());
    if (mounted) await _connect();
  }

  Future<void> _connect() => _connecting ??= _loadRemote();

  Future<void> _loadRemote() async {
    try {
      final remote = await RemoteLibrary.open(widget.library);
      if (!mounted) {
        await remote.close();
        return;
      }
      _remote = remote;
      _styles = StyleSync(widget.appearance, remote);
      remote.addListener(_changed);
      await _transfers.attach(remote);
      if (!mounted) return;
      if (Platform.isWindows && await _preference.exists()) {
        try {
          final data = jsonDecode(await _preference.readAsString());
          _includeStandalone = data['standalone'] == true;
          _uploadTo = remote.servers
              .where(
                (s) =>
                    s.id == data['id'] &&
                    s.serverId == data['serverId'] &&
                    s.baseUrl == data['origin'],
              )
              .firstOrNull
              ?.id;
        } on Object {
          _uploadTo = null;
          _message(
            'Could not read your upload preference. Automatic uploads are off.',
          );
        }
      }
      if (!mounted) return;
      if (remote.servers.isNotEmpty && !_managing) {
        await _shelf.merge(_books, remote);
        if (mounted && _downloads == null && remote.servers.isNotEmpty) {
          final queue = _queue(remote);
          await queue.restore();
        }
        _changed();
      }
      if (!mounted) return;
      _timer = Timer.periodic(
        const Duration(seconds: 45),
        (_) => unawaited(_sync()),
      );
      unawaited(_sync());
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Cannot read the saved online library. Local books are still available.',
        );
      }
    }
  }

  Future<void> _sync() async {
    if (!mounted || !_foreground || _busy || _transfer || _batch || _managing) {
      return;
    }
    if (_opening) {
      _session?.checkPosition?.call();
      if (_session != null) await _pushPlans(refresh: true);
      unawaited(_cacheNext());
      _syncListening();
      return;
    }
    final remote = _remote;
    if (remote == null) return;
    if (_shelf.refreshing) return;
    await _shelf.refresh(remote, _books, _changed);
    unawaited(_dates.observe(_shelf.items));
    unawaited(_prepareReading(remote));
    _syncListening();
    unawaited(_cacheNext(cleanup: true));
  }

  Future<void> _prepareReading(RemoteLibrary remote) async {
    if (_shelf.offline || remote.indexing || remote.servers.isEmpty) return;
    try {
      await _storage.load();
      await remote.prepareReading(
        installed: {
          for (final i in _shelf.items)
            if (i.local != null || i.ambiguous || i.differentEdition) i.id,
        },
        network: _storage.automaticNetwork,
        allowed: () =>
            mounted &&
            _foreground &&
            !_managing &&
            !_busy &&
            !_opening &&
            !_transfer &&
            !_batch,
      );
    } catch (_) {
      /* Retry during the next successful catalog refresh. */
    }
  }

  void _syncListening() {
    final remote = _remote;
    if (mounted && remote != null && !_managing) {
      unawaited(_styles?.sync());
      unawaited(_listening.sync(remote, _shelf.items));
    }
  }

  Widget? _playerForPage(BuildContext page) => !_mini
      ? null
      : MiniPlayer(
          _session!,
          onOpen: () {
            Navigator.pop(page);
            _session?.expand();
          },
        );

  OfflineQueue? _downloads;
  bool get _batch => _downloads?.running == true;
  bool get _canRead =>
      !_busy && !_managing && (!_opening || _mini) && !_manualUpload;
  bool get _canManageQueue => !_locked || (_batch && !_managing && !_busy);

  OfflineQueue _queue(RemoteLibrary remote) {
    final previous = _downloads;
    if (previous != null && previous.running) return previous;
    final queue = OfflineQueue(
      remote,
      _shelf.items,
      onFinished: () => unawaited(_afterBatch()),
    );
    if (previous != null) {
      for (final prior in previous.selected) {
        final same = _shelf.items.where(
          (b) =>
              b.id == prior.id &&
              b.source?.server.id == prior.source?.server.id &&
              b.source?.entry.revision == prior.source?.entry.revision,
        );
        queue.toggle(same, true);
      }
      previous.dispose();
    }
    queue.addListener(_changed);
    return _downloads = queue;
  }

  Future<void> _afterBatch() async {
    if (!mounted || _managing) return;
    final queue = _downloads!;
    setState(() => _busy = true);
    await _refresh();
    if (!mounted) return;
    if (queue.automatic && queue.error == null) {
      unawaited(_sync());
      return;
    }
    _message(
      queue.error ??
          (queue.selected.isEmpty
              ? 'Available offline on this device.'
              : 'Downloads stopped. Saved books remain available.'),
    );
    unawaited(_sync());
  }

  Future<void> _offlineLibrary({
    String? withSeries,
    bool selectGroup = false,
    String? withCollection,
  }) async {
    if (!_canManageQueue) return;
    setState(() => _managing = true);
    try {
      await _connect();
      await _shelf.suspend();
      if (!mounted) return;
      final remote = _remote;
      if (remote == null) {
        _message('Could not open the offline library.');
        return;
      }
      await _storage.load();
      if (!mounted) return;
      final queue = _queue(remote);
      if (selectGroup && withSeries != null) {
        queue.toggle(
          queue.books.where(
            (b) => b.details.series.toLowerCase() == withSeries.toLowerCase(),
          ),
          true,
        );
      }
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (page) => OfflineLibraryPage(
            sharedQueue: queue,
            miniPlayer: _playerForPage(page),
            books: queue.books,
            remote: remote,
            storage: _storage,
            appearance: widget.appearance,
            playing: _session?.item.id,
            collection: withSeries == null
                ? (withCollection ?? _collection)
                : null,
            series: withCollection == null ? (withSeries ?? _series) : null,
          ),
        ),
      );
      if (mounted && !queue.running) {
        try {
          await queue.persist();
        } catch (_) {
          _message('Could not save the pending downloads.');
        }
        await _refresh();
      }
    } finally {
      _managing = false;
      _changed();
      if (mounted) unawaited(_sync());
    }
  }

  Future<void> _refresh() async {
    try {
      await _shelf.suspend();
      final books = await widget.library.books();
      if (!mounted) return;
      await _shelf.merge(books, _remote, reload: true);
      unawaited(_dates.observe(_shelf.items));
      if (mounted) {
        setState(() {
          _books = books;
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

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  late final _storage = DeviceStorage(widget.library);
  bool _prefetching = false;
  DateTime? _pauseAutomatic;
  Future<void> _cacheNext({bool cleanup = false}) async {
    bool ready() =>
        mounted &&
        _foreground &&
        !_busy &&
        !_managing &&
        !_transfer &&
        !_batch &&
        _remote != null;
    if (_prefetching || !ready() || _downloads?.selected.isNotEmpty == true) {
      return;
    }
    _prefetching = true;
    try {
      await _storage.load();
      if (!ready() || _storage.invalid) return;
      final rules = _storage.rules;
      final smart = widget.appearance.value.downloadNext;
      final playing = _session?.item;
      final current = playing == null
          ? _shelf.items
                .where((b) => b.key == _shelf.recent && b.started)
                .firstOrNull
          : _shelf.live(playing);
      if (cleanup &&
          rules.cleanupDays > 0 &&
          !_shelf.offline &&
          !_opening &&
          !_shelf.refreshing) {
        final now = DateTime.now();
        final candidates = _shelf.items
            .where(
              (b) => b.reconciled && rules.expired(b, now) && _storage.clean(b),
            )
            .toList();
        if (candidates.isNotEmpty) {
          setState(() => _busy = true);
          var removed = 0;
          try {
            for (final b in candidates) {
              if (b.format.text && _remote!.keepEbooks && !b.ebookOffline) {
                final source = b.source!;
                await _remote!.saveEbook(
                  source.server,
                  source.entry,
                  local: b.local,
                );
              }
              if (await _storage.release(
                b,
                () =>
                    mounted &&
                    _foreground &&
                    !_opening &&
                    !_managing &&
                    !_transfer &&
                    !_shelf.refreshing &&
                    _shelf.items.contains(b),
              )) {
                removed++;
              }
            }
          } finally {
            if (mounted && removed > 0) {
              await _refresh();
              _message(
                'Cleared $removed finished ${removed == 1 ? "download" : "downloads"}.',
              );
            } else if (mounted) {
              setState(() => _busy = false);
            }
          }
        }
      }
      if (!ready() ||
          _pauseAutomatic?.isAfter(DateTime.now()) == true ||
          (!smart && rules.pins.isEmpty && rules.groups.isEmpty)) {
        return;
      }
      final targets = rules.targets(_shelf, current, smart: smart);
      if (targets.isEmpty || !await _storage.automaticNetwork()) return;
      var room = rules.limit;
      if (room != 0) {
        final stats = await StorageSnapshot.scan(widget.library, _shelf.items);
        if (!stats.complete) return;
        room -= stats.used;
      }
      if (!ready() ||
          _downloads?.selected.isNotEmpty == true ||
          _storage.rules != rules) {
        return;
      }
      final wanted = <ShelfItem>[];
      for (final item in targets) {
        if (!_shelf.items.contains(item)) return;
        final bytes = item.source!.entry.expandedBytes;
        if (rules.limit > 0 && room < bytes) continue;
        room -= bytes;
        wanted.add(item);
      }
      if (wanted.isEmpty) return;
      final q = _queue(_remote!);
      q.toggle(wanted, true);
      await q.run(
        allowAutomatic: (book) async =>
            mounted &&
            _foreground &&
            _storage.rules == rules &&
            (rules.pinned(book) || widget.appearance.value.downloadNext) &&
            await _storage.automaticNetwork(),
      );
      if (q.finished < q.total) {
        _pauseAutomatic = DateTime.now().add(
          Duration(minutes: q.error == null ? 30 : 5),
        );
      }
    } catch (_) {
      _pauseAutomatic = DateTime.now().add(const Duration(minutes: 5));
    } finally {
      _prefetching = false;
    }
  }

  Future<void> _download(ShelfItem item) async {
    final remote = _remote, source = item.source;
    if (remote == null || source == null || _locked || item.local != null) {
      return;
    }
    setState(() => _busy = true);
    await _shelf.suspend();
    if (!mounted) return;
    final queue = _queue(remote);
    queue.toggle(queue.selected.toList(), false);
    queue.toggle([item], true);
    setState(() => _busy = false);
    if (queue.selected.isEmpty) {
      _message('Check the edition and library before downloading.');
      return;
    }
    await queue.run();
  }

  Future<void> _setUploadTarget(String id, {bool standalone = false}) async {
    final selected = _remote?.servers.where((s) => s.id == id).firstOrNull;
    try {
      if (selected == null) {
        if (await _preference.exists()) await _preference.delete();
      } else {
        await _preference.writeAsString(
          jsonEncode({
            'id': id,
            'serverId': selected.serverId,
            'origin': selected.baseUrl,
            'standalone': standalone,
          }),
          flush: true,
        );
      }
      if (mounted) {
        setState(() {
          _uploadTo = selected?.id;
          _includeStandalone = standalone;
        });
      }
      _message(
        selected == null
            ? 'Automatic uploads off.'
            : standalone
            ? 'New preparations and standalone imports will upload to ${selected.name}.'
            : 'Only new preparations will upload to ${selected.name}.',
      );
    } catch (_) {
      _message('Could not save your upload preference.');
    }
  }

  Future<void> _publish(ReaderBook book, {bool standalone = false}) async {
    final remote = _remote;
    if (remote == null || _uploadTo == null) return;
    final server = remote.servers.where((s) => s.id == _uploadTo).firstOrNull;
    if (server == null) return;
    try {
      final preference = jsonDecode(await _preference.readAsString());
      if ((standalone && preference['standalone'] != true) ||
          preference['serverId'] != server.serverId ||
          preference['origin'] != server.baseUrl ||
          preference['id'] != server.id) {
        return;
      }
      await _queueUpload(book, server);
    } catch (_) {
      _message('Saved locally. Retry in Transfers.');
    }
  }

  Future<void> _queueUpload(ReaderBook book, RemoteServerConfig server) async {
    try {
      final n = await _transfers.enqueue(destinationKey(server), [book]);
      _message(
        n == 0 ? 'Already in the upload queue.' : 'Queued for ${server.name}.',
      );
    } catch (_) {
      _message('Could not queue this book. Check Transfers.');
    }
  }

  static const _drop = MethodChannel('dobooks/drop');

  Future<void> _onFiles(MethodCall call) async {
    if (call.method != 'files' ||
        !mounted ||
        _locked ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final paths = (call.arguments as List).cast<String>();
    if (paths.length > 1 ||
        (paths.isNotEmpty && await Directory(paths.single).exists())) {
      if (mounted) await _showImports(paths);
      return;
    }
    if (paths.isEmpty) return;
    final input = BookInput.drop(paths.single);
    if (input.extension == '.abook') {
      await _import(() => widget.library.importPackage(paths.single));
    } else if (input.extension == '.epub' ||
        audioExtensions.any((ext) => input.extension == '.$ext')) {
      await _standalone([input]);
    } else {
      _message('Drop EPUB, audio or .abook files, or a book folder.');
    }
  }

  Future<void> _standalone(List<BookInput> files) async {
    if (files.isEmpty || !mounted) return;
    final sources = files.length == 1
        ? files
        : await reviewTracks(context, files);
    if (!mounted || sources == null) return;
    await _import(() async {
      final book = await importStandalone(widget.library, sources);
      if (Platform.isWindows && _includeStandalone && mounted) {
        await _publish(book, standalone: true);
      }
      return book;
    });
  }

  Future<void> _addBooks() async {
    final choice = await showAddBooks(context);
    if (!mounted || choice == null) return;
    if (choice == AddChoice.synchronization) {
      if (_opening) {
        _message('Close the mini-player before opening Synchronization.');
        return;
      }
      return _synchronization();
    }
    if (choice == AddChoice.bulk) return _showImports();
    if (choice == AddChoice.prepared) return _choosePackage();
    if (choice == AddChoice.pair) return _prepare();
    final audio = choice == AddChoice.audio;
    try {
      final settings = Platform.isAndroid ? FileType.any : FileType.custom;
      final extensions = Platform.isAndroid
          ? null
          : audio
          ? audioExtensions
          : ['epub'];
      final files = audio
          ? await FilePicker.pickFiles(
              type: settings,
              allowedExtensions: extensions,
            )
          : [
              ?await FilePicker.pickFile(
                type: settings,
                allowedExtensions: extensions,
              ),
            ];
      if (!mounted || files.isEmpty) return;
      final inputs = files.map(BookInput.pick).toList();
      if (inputs.any(
        (f) => audio
            ? !audioExtensions.any((ext) => f.extension == '.$ext')
            : f.extension != '.epub',
      )) {
        _message(
          audio ? 'Choose MP3, M4B, M4A or WAV files.' : 'Choose an EPUB file.',
        );
        return;
      }
      await _standalone(inputs);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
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

  Future<void> _import(
    Future<ReaderBook> Function() operation, {
    String? prepared,
    LinkedPreparation? linked,
  }) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final existing = _books.map((b) => b.id).toSet();
    ReaderBook? imported;
    try {
      await _shelf.suspend();
      imported = await operation();
      if (prepared != null && linked == null && mounted) {
        await _publish(imported);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
    final error = _error;
    await _refresh();
    if (error != null && mounted) setState(() => _error = error);
    if (imported != null && mounted) {
      final match = _shelf.items
          .where((s) => s.local != null && s.id == imported!.id)
          .firstOrNull;
      if (linked != null) {
        if (match == null || existing.contains(imported.id)) {
          _message('Check the imported edition on your shelf before linking.');
          return;
        }
        await _organize(() async {
          await linked.attach(_shelf, match);
          if (mounted) {
            setState(() => _selected = match.key);
            _message('Read & Listen edition added and linked.');
            await _publish(imported!);
          }
        });
        return;
      }
      if (match != null && !existing.contains(imported.id)) {
        _newBook(imported.id);
      }
      if (match != null && existing.contains(imported.id)) {
        _message('Already on this device. Opening your existing copy.');
      } else if (match != null && match.similar(_shelf.items).isNotEmpty) {
        final review = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Possible duplicate'),
            content: Text(
              'Another copy may match “${match.title}”. Both books are still available.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Open book'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Compare copies'),
              ),
            ],
          ),
        );
        if (!mounted || review == null) return;
        if (review) {
          await _details(match);
          return;
        }
      }
      await _read(imported);
    }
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
    final active = RemoteLibrary.playbackSource[book];
    final match = _shelf.items
        .where(
          (i) =>
              i.id == book.id &&
              (active == null
                  ? i.local != null
                  : i.source?.server.id == active.server.id &&
                        i.source?.entry.revision == active.entry.revision),
        )
        .firstOrNull;
    await _readItem(match ?? ShelfItem(local: book), opened: book);
  }

  Future<void> _openMode(ShelfItem item, ReaderMode mode) async {
    if (!_canRead || _mini) return;
    final write = widget.appearance.update(
      widget.appearance.value.copyWith(readerMode: mode),
    );
    unawaited(
      write.catchError((Object _) {
        if (mounted) _message('Could not save the preferred reading mode.');
      }),
    );
    await _readItem(item, mode: mode);
  }

  int _passageRefresh = 0;
  void _selectBookOnShelf(ShelfItem book) {
    setState(() => _selected = book.key);
    if (_canRead) unawaited(_details(book));
  }

  final _discoverMemory = NotebookMemory();
  LibraryChoice? _pendingVisit;
  Future<void> _discover(bool saved, {ShelfItem? only}) async {
    if (!_canRead || _batch || _transfer) return;
    setState(() => _managing = true);
    LibraryIndex? index;
    LibraryChoice? choice;
    try {
      await _shelf.suspend();
      if (!mounted) return;
      final reader = _activeReader as ReaderScreen?;
      final view = index = LibraryIndex(
        widget.library,
        only == null ? List.of(_shelf.items) : [only],
        active: _session?.item,
        borrowed: reader?.passages,
      );
      choice = await Navigator.push<LibraryChoice>(
        context,
        MaterialPageRoute(
          // A Notebook undo/save message is scoped to this route, so it
          // never flies into the shelf or the still-mounted mini-player.
          builder: (page) => ScaffoldMessenger(
            child: NotebookPage(
              index: view,
              memory: only == null ? _discoverMemory : null,
              saved: saved,
              initial: saved ? '' : _search.text,
              activity: () => showActivity(page, _listening, _shelf.items),
              player: _mini
                  ? (c) => _playerForPage(c) ?? const SizedBox.shrink()
                  : null,
            ),
          ),
        ),
      );
    } finally {
      await index?.close();
      _passageRefresh++;
      if (mounted) setState(() => _managing = false);
    }
    if (!mounted) return;
    if (choice == null) {
      unawaited(_sync());
      return;
    }
    if (_active(choice.item)) {
      _session?.expand();
      _session?.visit?.call(choice.target);
      return;
    }
    _pendingVisit = choice;
    await _readItem(choice.item);
  }

  void _destination(int index) {
    if (index == 1 || index == 2) unawaited(_discover(index == 2));
    if (index == 3) unawaited(showActivity(context, _listening, _shelf.items));
  }

  Future<void> _readItem(
    ShelfItem item, {
    ReaderBook? opened,
    ReaderMode? mode,
  }) async {
    final active = _session;
    if (active != null && active.collapsed) {
      final old = active.item;
      if (identical(old, item) ||
          (old.id == item.id &&
              old.source?.server.id == item.source?.server.id &&
              old.source?.entry.revision == item.source?.entry.revision &&
              !item.ambiguous &&
              !item.differentEdition)) {
        active.expand();
      } else {
        active.close?.call(switchTo: item);
      }
      return;
    }
    if (_opening) return;
    setState(() => _opening = true);
    try {
      await _shelf.suspend();
      ShelfItem? next = item;
      bool playNext = false, keepMini = false;
      while (next != null && mounted) {
        final current = next!;
        final jump = identical(_pendingVisit?.item, current)
            ? _pendingVisit?.target
            : null;
        _pendingVisit = null;
        next = null;
        final source = current.source;
        final provided = opened;
        opened = null;
        if (mode == null &&
            jump == null &&
            !playNext &&
            current.local == null &&
            current.ebookOffline &&
            (_shelf.offline || _listening.recent(current.id) == null)) {
          mode = ReaderMode.read;
        }
        final book =
            provided ??
            current.local ??
            await _remote!.openBook(source!.server, source.entry);
        try {
          if (!mounted) return;
          await _openReader(
            book,
            current,
            (target) {
              next = target;
              playNext = false;
              keepMini = false;
            },
            (target) {
              next = target;
              playNext = true;
              keepMini = _mini;
            },
            playNext,
            keepMini,
            jump,
            jump != null
                ? (jump.play ? ReaderMode.combined : ReaderMode.read)
                : playNext
                ? ReaderMode.combined
                : mode ??
                      _listening.recent(current.id)?.mode ??
                      ReaderMode.combined,
          );
          mode = null;
        } finally {
          if (provided == null && book.isRemote) {
            await _remote!.releasePlayback(book);
          }
        }
      }
    } on RemoteLibraryException catch (e) {
      _message(e.message);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error =
              'Could not open this book. Check its files and connection.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _opening = false);
        unawaited(_sync());
      }
    }
  }

  Future<void> _openReader(
    ReaderBook book,
    ShelfItem item,
    ValueChanged<ShelfItem> switchBook,
    ValueChanged<ShelfItem> advance,
    bool autoplay,
    bool keepMini,
    LibraryJump? jump,
    ReaderMode mode,
  ) async {
    final local = await widget.library.progress(book);
    if (!book.format.audio) mode = ReaderMode.read;
    if (!book.format.text) mode = ReaderMode.listen;
    final binding = await ReadingSync.find(widget.library, book);
    final sync = book.format.audio ? binding : null;
    final offlineRead =
        mode == ReaderMode.read && item.readableOffline && _shelf.offline;
    final progress = sync == null
        ? local
        : await sync.resolve(local, _choosePlace, offline: offlineRead);
    if (!mounted) return;
    item.progress = progress;
    item.lastDevice = sync?.lastDevice;
    item.savedAt = sync?.savedAt ?? 0;
    item.durations = book.tracks.map((t) => t.durationMs).toList();
    PassageStore? passages;
    try {
      passages = await PassageStore.open(widget.library, book, binding?.source);
    } catch (_) {
      _message(
        'Saved passages could not be loaded. You can still read this book.',
      );
    }
    if (!mounted) {
      await passages?.close();
      return;
    }
    unawaited(passages?.sync());
    final planItem = _shelf.live(item) ?? item;
    if (!offlineRead && planItem.canSync && planItem.source!.entry.textPlaces) {
      try {
        await _shelf.exchangePlan(planItem, probe: true);
      } catch (_) {
        // A downloaded book remains readable when the server is unavailable.
      }
    }
    if (!mounted) {
      await passages?.close();
      return;
    }
    var savedText = planItem.plan.textPlace;
    Timer? textPush;
    Timer? retry;
    if (sync != null) {
      _syncListening();
      retry = Timer.periodic(const Duration(seconds: 30), (_) {
        _syncListening();
        unawaited(_pushPlans());
        unawaited(passages?.sync());
        if (sync.status.value == SyncState.offline &&
            sync.hasLocalChanges(item.progress)) {
          sync.schedule(item.progress);
        }
      });
    }
    try {
      ReaderScreen screen(PlaybackSession? session) => ReaderScreen(
        key: ObjectKey(session),
        session: session,
        handoff: sync,
        initialTextPlace: savedText,
        initialMode: mode,
        initialJump: jump,
        checkText: !planItem.canSync || !planItem.source!.entry.textPlaces
            ? null
            : () async {
                final current = _shelf.live(item);
                if (current == null ||
                    !current.canPlan ||
                    current.planRecord.conflict != null) {
                  return null;
                }
                await _shelf.exchangePlan(current, probe: true);
                if (!mounted ||
                    current.planRecord.pending ||
                    current.planRecord.conflict != null) {
                  return null;
                }
                return current.planRecord.base;
              },
        adoptText: (place) => savedText = place,
        onReadFinished: !planItem.canPlan
            ? null
            : (stars) async {
                final live = _shelf.live(item);
                if (live == null || live.planRecord.conflict != null) {
                  throw const FormatException(
                    'Review reading changes on the shelf.',
                  );
                }
                await _shelf.changePlan(
                  live,
                  (p) => p.rate(stars).mark(ReadingStatus.finished),
                );
                _changed();
                unawaited(_pushPlans());
                return _shelf.following(live);
              },
        onTextPlace: (place) async {
          await _shelf.saveTextPlace(item, place, savedText);
          savedText = place;
          textPush?.cancel();
          textPush = Timer(
            const Duration(milliseconds: 700),
            () => unawaited(_pushPlans()),
          );
        },
        book: book,
        progress: progress,
        appearance: widget.appearance,
        styles: _styles,
        syncStatus: sync?.status,
        passages: passages,
        shelf: _shelf.items,
        selectedItem: item,
        listening: _listening,
        switchBook: switchBook,
        autoplay:
            autoplay && sync?.status.value != SyncState.conflict && !item.atEnd,
        onAdvance: advance,
        onStarted: () => unawaited(_playingBook(item)),
        onFinished: () => _finishedBook(item),
        onProgress: (value) async {
          if (!book.format.audio) return;
          await widget.library.saveProgress(book, value);
          item.progress = value;
          // A completed download replaces an online row with its local edition.
          final current = _shelf.items
              .where(
                (i) =>
                    i.id == item.id &&
                    i.source?.server.id == item.source?.server.id &&
                    i.source?.entry.revision == item.source?.entry.revision,
              )
              .firstOrNull;
          current?.progress = value;
          sync?.schedule(value);
          if (_mini) _changed();
        },
      );
      if (book.tracks.isNotEmpty && ModalRoute.of(context)?.isCurrent == true) {
        final session = PlaybackSession(item, _changed)..collapsed = keepMini;
        setState(() {
          _session = session;
          _activeReader = screen(session);
          _shelf.recent = item.key;
          _selected = item.key;
        });
        await session.closed;
        if (mounted) {
          setState(() {
            _activeReader = null;
            _session = null;
          });
          await WidgetsBinding.instance.endOfFrame;
        }
        session.dispose();
      } else {
        await Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => screen(null)),
        );
      }
    } finally {
      retry?.cancel();
      textPush?.cancel();
      if (textPush != null) unawaited(_pushPlans());
      _syncListening();
      await passages?.close();
      _passageRefresh++;
    }
    await sync?.flush();
    if (!mounted) return;
    item.status = sync?.status.value;
    item.lastDevice = sync?.lastDevice;
    item.savedAt = sync?.savedAt ?? 0;
    if (item.status == SyncState.conflict) {
      _message('Both places are saved. Choose one when you reopen this book.');
    } else if (item.status == SyncState.offline) {
      _message('Saved here. DoBooks will retry when you’re online.');
    }
    setState(() {
      _shelf.recent = item.key;
      _selected = null;
    });
  }

  Future<void> _backup(String action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    await _shelf.suspend();
    if (!mounted) return;
    String? note;
    try {
      if (action == 'save' || action == 'export') {
        final backup = await ReadingBackup.capture(
          widget.library,
          _books,
          widget.appearance.value,
          log: _listening,
        );
        if (action == 'save') {
          final saved = await FilePicker.saveFile(
            fileName: ReadingBackup.filename,
            bytes: backup.encode(),
            mimeType: 'application/json',
            dialogTitle: 'Save reading data and book details',
          );
          if (saved != null) note = 'Reading data and book details saved.';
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
        await _listening.load();
        if (!mounted) return;
        final history = data.history;
        final historyNote = history == null
            ? ''
            : _listening.accepts(history)
            ? 'Activity totals will be merged. '
            : 'Activity belongs to another installation and will be skipped to avoid double counting. ';
        final approved = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Restore reading data?'),
            content: Text(
              'Restore appearance, merge saved passages and replace ${data.positions.length} saved positions by book ID? ${data.details.isNotEmpty ? "Replace details and covers for ${data.details.length} editions and sync them when connected. " : ""}${historyNote}Your books and connections will stay on this device.',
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
        await data.restore(
          widget.library,
          _books,
          widget.appearance,
          log: _listening,
        );
        await _shelf.merge(_books, _remote, reload: true);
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
    if (_mini) {
      _message('Close the mini-player before changing library connections.');
      return;
    }
    if (_locked) return;
    _managing = true;
    try {
      await _connect();
      await _shelf.suspend();
      if (!mounted) return;
      await _storage.load();
      if (!mounted) return;
      final chosen = await Navigator.push<SyncSource>(
        context,
        MaterialPageRoute(
          builder: (page) => RemoteLibrariesScreen(
            pinned: (String id) =>
                _storage.invalid ||
                _shelf.items.any((b) => b.id == id && _storage.rules.pinned(b)),
            selectBook: (server, entry) =>
                Navigator.pop<SyncSource>(page, (server: server, entry: entry)),
            library: widget.library,
            appearance: widget.appearance,
            onRead: _read,
            connection: _remote,
            openSavedLibrary: true,
          ),
        ),
      );
      if (mounted) await _refresh();
      if (mounted && chosen != null) {
        _managing = false;
        final match = _shelf.items
            .where(
              (i) =>
                  i.id == chosen.entry.id &&
                  i.source?.server.id == chosen.server.id &&
                  i.source?.entry.revision == chosen.entry.revision,
            )
            .firstOrNull;
        if (match != null) {
          await _readItem(match);
        } else {
          _message(
            'This edition has changed. Refresh the library and try again.',
          );
        }
      }
    } finally {
      _managing = false;
      _changed();
      if (mounted) unawaited(_sync());
    }
  }

  Future<void> _hostLibrary() async {
    final builder = widget.serverScreenBuilder;
    if (builder == null) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => builder(widget.library.root.parent)),
    );
  }

  Future<void> _synchronization() => _organize(() async {
    await _preparations.load();
    await _imports.load();
    if (!mounted) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => SynchronizationWorkspace(
          queue: _preparations,
          correct: _opening
              ? null
              : (item) async {
                  await _correctTiming(item, 0, 0);
                },
          shelf: _shelf,
          imports: _imports,
          refresh: _refresh,
        ),
      ),
    );
  });

  Future<bool> _correctTiming(ShelfItem item, int track, int position) async {
    final book = _shelf.live(item)?.local;
    if (book == null || _opening) return false;
    try {
      final draft = TimingDraft(book);
      await draft.open(widget.library);
      TimingDraft? reference;
      final old = _shelf.items
          .where((b) => b.id == book.alignment['parent'])
          .firstOrNull
          ?.local;
      if (old != null &&
          old.format == BookFormat.paired &&
          await RemoteLibrary.manifestHash(old) ==
              book.alignment['parentHash'] &&
          old.blocks.length == book.blocks.length &&
          old.blocks.indexed.every(
            (e) =>
                e.$2.id == book.blocks[e.$1].id &&
                e.$2.chapter == book.blocks[e.$1].chapter &&
                e.$2.text == book.blocks[e.$1].text,
          ) &&
          old.tracks.length == book.tracks.length &&
          old.tracks.indexed.every(
            (e) => e.$2.durationMs == book.tracks[e.$1].durationMs,
          )) {
        reference = TimingDraft(old);
      }
      if (!mounted) return false;
      final src = item.source;
      final destination =
          src != null &&
              item.canSync &&
              src.entry.editionLinks &&
              _remote?.canUpload(src.server) == true
          ? src.server
          : null;
      return await Navigator.push<bool>(
            context,
            MaterialPageRoute(
              builder: (_) => TimingEditor(
                shareWith: destination?.name,
                draft: draft,
                parent: reference,
                track: track,
                position: position,
                canRun: Platform.isWindows
                    ? () => _preparations.active == null
                    : null,
                install: (share) async {
                  if (_shelf.live(item)?.canLink != true) {
                    throw const FormatException(
                      'Resolve the changes in Details before linking a corrected copy.',
                    );
                  }
                  final copy = await draft.install(widget.library);
                  await _refresh();
                  final source = _shelf.live(item);
                  final added = _shelf.items
                      .where((b) => b.id == copy.id && b.local != null)
                      .firstOrNull;
                  var notice =
                      'Corrected edition saved locally. Link it in Editions.';
                  if (source != null && added != null) {
                    try {
                      await _shelf.saveDetails(
                        added,
                        source.details.linked(null),
                      );
                      await Editions(_shelf).link(source, added);
                      notice = 'Corrected edition linked. Open Editions to review the upgrade.';
                      if (share && destination != null) {
                        try {
                          final key = destinationKey(destination);
                          if (_remote?.servers.any(
                                (s) =>
                                    destinationKey(s) == key &&
                                    _remote!.canUpload(s),
                              ) !=
                              true) {
                            throw const FormatException();
                          }
                          await _transfers.enqueue(key, [copy]);
                          notice =
                              'Corrected edition linked and queued for ${destination.name}.';
                        } catch (_) {
                          notice = 'Corrected edition linked locally. Retry the upload in Transfers.';
                        }
                      }
                    } catch (_) {
                      /* Installation succeeded. The user can link later. */
                    }
                  }
                  try {
                    await draft.clearSaved();
                  } catch (_) {
                    notice += ' Draft cleanup failed.';
                  }
                  if (mounted) {
                    setState(() => _selected = added?.key);
                    _message(notice);
                  }
                },
              ),
            ),
          ) ??
          false;
    } catch (e) {
      if (mounted) {
        _message(
          e is FormatException
              ? e.message
              : 'Could not open the timing draft. Check the installed files.',
        );
      }
      return false;
    }
  }

  Future<void> _alignment(ShelfItem item) => _organize(() async {
    final book = _shelf.live(item)?.local;
    if (book == null || book.format != BookFormat.paired || _opening) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => AlignmentPage(
          AlignmentReview(book),
          edit: (track, ms) => _correctTiming(item, track, ms),
          paths: [for (final t in book.tracks) book.resolve(t.path)],
        ),
      ),
    );
  });
  Future<void> _prepare({
    String? ebook,
    List<String> recordings = const [],
  }) async {
    final output = await Navigator.push<Object>(
      context,
      MaterialPageRoute(
        builder: (_) => PreparationScreen(
          ebook: ebook,
          recordings: recordings,
          backgroundQueue: Platform.isWindows ? _preparations : null,
        ),
      ),
    );
    if (!mounted) return;
    if (output is int) {
      _message(
        _preparations.paused
            ? 'Queued. Resume in Synchronization.'
            : 'Added to Synchronization. Keep DoBooks open.',
      );
    } else if (output is String) {
      await _import(
        () => widget.library.importPackage(output),
        prepared: output,
      );
    }
  }

  bool _pushingPlans = false;
  Future<void> _pushPlans({bool refresh = false}) async {
    if (_pushingPlans || !mounted) return;
    _pushingPlans = true;
    try {
      if (refresh && _remote != null) {
        await _shelf.refreshPlans(_remote!);
        return;
      }
      for (final book
          in _shelf.items
              .where(
                (b) => b.planRecord.pending && b.planRecord.conflict == null,
              )
              .toList()) {
        if (!mounted) break;
        await _shelf.exchangePlan(book);
      }
    } catch (_) {
      // Local edits stay pending until the next authenticated shelf refresh.
    } finally {
      _pushingPlans = false;
      _changed();
    }
  }

  Future<void> _playingBook(ShelfItem original) async {
    final book = _shelf.live(original);
    if (book == null || !book.canPlan || book.planRecord.conflict != null) {
      return;
    }
    try {
      await _shelf.changePlan(book, (p) => p.playing);
      _changed();
      unawaited(_pushPlans());
      unawaited(_cacheNext());
    } catch (_) {
      _message('Could not update Up Next. Check storage and try again.');
    }
  }

  Future<ShelfItem?> _finishedBook(ShelfItem original) async {
    final book = _shelf.live(original);
    if (book == null || !book.canPlan || book.planRecord.conflict != null) {
      return null;
    }
    try {
      await _shelf.changePlan(book, (p) => p.mark(ReadingStatus.finished));
      _changed();
      unawaited(_pushPlans());
      return _shelf.following(book);
    } catch (_) {
      _message('Could not save the finish date. Check device storage.');
      return null;
    }
  }

  Future<void> _upNext() async {
    ShelfItem? selection;
    await _organize(() async {
      selection = await Navigator.push<ShelfItem>(
        context,
        MaterialPageRoute(
          builder: (page) => QueuePage(
            shelf: _shelf,
            appearance: widget.appearance,
            current: _session?.item,
            miniPlayer: _playerForPage(page),
          ),
        ),
      );
    });
    if (mounted && selection != null) await _readItem(selection!);
  }

  Future<void> _toggleQueue(ShelfItem item) async {
    await _shelf.move(item, item.queued ? null : _shelf.queue.length);
    _changed();
  }

  Future<void> _status(BuildContext page, ShelfItem item) async {
    await showReadingStatus(page, _shelf, item);
    _changed();
  }

  double? _deskWidth;
  bool _coverDesk = false;
  bool get _sideNavigation =>
      useReadingDesk(context) &&
      !_coverDesk &&
      !_hideRail &&
      MediaQuery.sizeOf(context).width >= 960 &&
      MediaQuery.sizeOf(context).height >= 650 &&
      MediaQuery.textScalerOf(context).scale(14) <= 17;
  Widget _deskLinks() {
    final colors = Theme.of(context).colorScheme;
    Widget link(String title, IconData icon, VoidCallback? open) =>
        TextButton.icon(
          onPressed: open,
          icon: Icon(icon, size: 19),
          label: Text(title),
          style: TextButton.styleFrom(
            alignment: Alignment.centerLeft,
            minimumSize: const Size(36, 36),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            foregroundColor: colors.onSurfaceVariant,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_mini || MediaQuery.sizeOf(context).height < 900)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              IconButton(
                onPressed: () => _discover(false),
                tooltip: 'Discover',
                icon: const Icon(Icons.manage_search_rounded),
              ),
              IconButton(
                onPressed: () => _discover(true),
                tooltip: 'Notebook',
                icon: const Icon(Icons.bookmarks_outlined),
              ),
              IconButton(
                onPressed: () => _destination(3),
                tooltip: 'Activity',
                icon: const Icon(Icons.insights_rounded),
              ),
            ],
          )
        else ...[
          link('Discover', Icons.manage_search_rounded, () => _discover(false)),
          link('Notebook', Icons.bookmarks_outlined, () => _discover(true)),
          link('Activity', Icons.insights_rounded, () => _destination(3)),
        ],
        const Divider(height: 16),
        link(
          'Series',
          Icons.library_books_outlined,
          () => _explore(BrowseKind.series),
        ),
        link(
          'Authors',
          Icons.person_outline,
          () => _explore(BrowseKind.author),
        ),
        link(
          'Narrators',
          Icons.mic_none_rounded,
          () => _explore(BrowseKind.narrator),
        ),
        if (_mini || MediaQuery.sizeOf(context).height < 900)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              IconButton(
                tooltip: 'Downloads',
                icon: const Icon(Icons.offline_pin_outlined),
                onPressed: _canManageQueue ? _offlineLibrary : null,
              ),
              IconButton(
                tooltip: 'Transfers',
                icon: const Icon(Icons.swap_vert_rounded),
                onPressed: _showTransfers,
              ),
              if (Platform.isWindows)
                IconButton(
                  tooltip: 'Synchronization',
                  icon: const Icon(Icons.graphic_eq_rounded),
                  onPressed: _locked || _opening ? null : _synchronization,
                ),
            ],
          )
        else ...[
          link(
            'Downloads',
            Icons.offline_pin_outlined,
            _canManageQueue ? _offlineLibrary : null,
          ),
          link('Transfers', Icons.swap_vert_rounded, _showTransfers),
          if (Platform.isWindows)
            link(
              'Synchronization',
              Icons.graphic_eq_rounded,
              _locked || _opening ? null : _synchronization,
            ),
        ],
        const Divider(height: 22),
      ],
    );
  }

  bool _hideRail = false;
  bool _hideActivity = false;
  bool get _roomForActivity {
    final size = MediaQuery.sizeOf(context);
    return useReadingDesk(context) &&
        (size.width >= 1090 || _hideRail && size.width >= 830) &&
        size.height >= 690 &&
        MediaQuery.textScalerOf(context).scale(14) <= 17;
  }

  String? _collection, _series;

  Future<void> _organize(Future<void> Function() action) async {
    if (_locked) return;
    setState(() => _managing = true);
    try {
      await _shelf.suspend();
      if (mounted) await action();
    } on FormatException catch (e) {
      _message(e.message);
    } catch (_) {
      _message('Could not save all changes. Check storage and try again.');
    } finally {
      _managing = false;
      _changed();
      if (mounted) unawaited(_sync());
    }
  }

  Future<void> _metadataPage(Set<String> keys) async {
    await _lookupReady;
    if (!mounted) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (page) => MetadataPage(
          _shelf,
          initial: keys,
          player: _playerForPage(page),
          automatic: _enrichment.enabled,
          setAutomatic: _enrichment.enable,
        ),
      ),
    );
  }

  Future<void> _metadata() async {
    final ids = Set.of(_selectedUploads);
    if (_pickingBooks) setState(_endSelection);
    await _organize(
      () => _metadataPage({
        for (final b in _shelf.items)
          if (b.local != null && ids.contains(b.id)) b.key,
      }),
    );
  }

  Future<void> _reviewLibrary() async {
    ReviewTarget? result;
    await _organize(() async {
      final review = LibraryReview(_shelf.items);
      result = await Navigator.push<ReviewTarget>(
        context,
        MaterialPageRoute(
          builder: (page) => LibraryReviewPage(
            review,
            editMetadata: _metadataPage,
            player: _playerForPage(page),
          ),
        ),
      );
    });
    final choice = result;
    if (!mounted || choice == null) return;
    if (choice.editions) {
      await _editions(choice.item);
    } else {
      await _details(choice.item);
    }
  }

  Future<void> _editions(ShelfItem initial) async {
    (LinkedPreparation, String)? prepared;
    ShelfItem? choice;
    await _organize(() async {
      final item = _shelf.live(initial);
      if (item == null) {
        throw const FormatException('Refresh the shelf and try again.');
      }
      choice = await Navigator.push<ShelfItem>(
        context,
        MaterialPageRoute(
          builder: (page) => EditionsPage(
            model: Editions(_shelf),
            initial: item,
            onDefault: (book) {
              if (mounted) setState(() => _selected = book.key);
            },
            onPrepared: Platform.isWindows && !_mini
                ? (pair, output) => prepared = (pair, output)
                : null,
            playing: _session?.item.id,
            player: _playerForPage(page),
          ),
        ),
      );
    });
    if (prepared case (final pair, final output) when mounted) {
      await _import(
        () => widget.library.importPackage(output),
        prepared: output,
        linked: pair,
      );
      return;
    }
    final book = choice;
    if (!mounted || book == null) return;
    setState(() => _selected = book.key);
    await _readItem(
      book,
      mode: switch (book.format) {
        BookFormat.paired => ReaderMode.combined,
        BookFormat.ebook => ReaderMode.read,
        BookFormat.audiobook => ReaderMode.listen,
      },
    );
  }

  Future<void> _details(ShelfItem initial) async {
    DetailTarget? result;
    await _organize(() async {
      var item =
          _shelf.items
              .where(
                (b) =>
                    b.key == initial.key &&
                    b.source?.entry.revision == initial.source?.entry.revision,
              )
              .firstOrNull ??
          initial;
      if (!_shelf.items.contains(item)) {
        throw const FormatException('The shelf changed. Open this book again.');
      }
      await _storage.load();
      if (!mounted) return;
      while (mounted) {
        final current = item;
        final target = await Navigator.push<DetailTarget>(
          context,
          MaterialPageRoute(
            builder: (page) => BookPage(
              storage: _storage,
              destinations:
                  current.local != null &&
                      current.source == null &&
                      _remote != null
                  ? _remote!.servers.where(_remote!.canUpload).toList()
                  : const [],
              miniPlayer: _playerForPage(page),
              book: current,
              onPlan: current.canPlan ? () => _status(page, current) : null,
              onQueue: current.canPlan && !_active(current)
                  ? () => _toggleQueue(current)
                  : null,
              books: _shelf.items,
              setting: LookupSetting(widget.library.root),
              save: (value) => _shelf.saveDetails(current, value),
              edit: (star) => _updateBook(current, star: star),
            ),
          ),
        );
        if (!mounted) return;
        _selected = current.key;
        if (target == null) return;
        if (target.action == DetailAction.compare) {
          item = target.book;
          continue;
        }
        result = target;
        return;
      }
    });
    final target = result;
    if (target == null || !mounted) return;
    switch (target.action) {
      case DetailAction.editions:
        await _editions(target.book);
      case DetailAction.read:
        await _readItem(target.book);
      case DetailAction.upload:
        final remote = _remote;
        final server = remote?.servers
            .where((s) => s.id == target.group)
            .firstOrNull;
        final book = target.book.local;
        if (remote == null ||
            server == null ||
            book == null ||
            !remote.canUpload(server)) {
          return;
        }
        await _queueUpload(book, server);
      case DetailAction.notebook:
        await _discover(true, only: target.book);
      case DetailAction.readEbook:
        await _openMode(target.book, ReaderMode.read);
      case DetailAction.download:
        await _download(target.book);
      case DetailAction.collection:
        _showGroup(collection: target.group);
      case DetailAction.series:
        await _explore(BrowseKind.series, name: target.group);
      case DetailAction.author:
        await _explore(BrowseKind.author, name: target.book.author);
      case DetailAction.narrator:
        await _explore(BrowseKind.narrator, name: target.book.details.narrator);
      case DetailAction.compare:
        break;
    }
  }

  void _edit(ShelfItem book, {bool star = false}) =>
      _organize(() => _updateBook(book, star: star));
  Future<void> _updateBook(ShelfItem book, {bool star = false}) async {
    if (book.detailsError) {
      throw const FormatException(
        'Could not read this edition’s details. Check the local library data before editing.',
      );
    }
    if (book.detailsConflict != null) {
      final choice = await chooseDetails(context, book);
      if (choice != null && mounted) {
        await _shelf.saveDetails(book, book.details, keepDevice: choice);
      }
      return;
    }
    final value = star
        ? book.details.organize(favorite: !book.details.favorite)
        : await showDialog<BookDetails>(
            context: context,
            builder: (_) => BookEditor(book: book, books: _shelf.items),
          );
    if (value != null && mounted) {
      await _shelf.saveDetails(book, value);
      bool hasGroup(String group, {bool series = false}) => shelfNames(
        _shelf.items,
        series: series,
      ).any((s) => s.toLowerCase() == group.toLowerCase());
      if (_series != null && !hasGroup(_series!, series: true)) {
        _series = value.series.isEmpty ? null : value.series;
      }
      if (_collection != null && !hasGroup(_collection!)) _collection = null;
    }
  }

  void _showGroup({String? collection, String? series}) {
    setState(() {
      _collection = collection;
      _series = series;
      _filter = ShelfFilter.all;
      _search.clear();
      _selected = null;
    });
  }

  late final _dates = ShelfDates(widget.library.root);
  Future<void> _explore(BrowseKind kind, {String? name}) async {
    BrowsePick? result;
    await _organize(() async {
      await _dates.observe(_shelf.items);
      if (!mounted) return;
      final group = name == null
          ? null
          : catalog(_shelf, kind)
                .where((g) => g.name.toLowerCase() == name.toLowerCase())
                .firstOrNull;
      result = await Navigator.push<BrowsePick>(
        context,
        MaterialPageRoute(
          builder: (page) => group == null
              ? CatalogPage(
                  shelf: _shelf,
                  kind: kind,
                  mini: _playerForPage(page),
                )
              : GroupPage(
                  shelf: _shelf,
                  group: group,
                  mini: _playerForPage(page),
                ),
        ),
      );
    });
    final choice = result;
    if (!mounted || choice == null) return;
    final b = _shelf.live(choice.book);
    if (b == null) return;
    switch (choice.action) {
      case BrowseAction.read:
        await _readItem(b);
      case BrowseAction.details:
        await _details(b);
      case BrowseAction.filterSeries:
        _showGroup(series: choice.group);
      case BrowseAction.downloadSeries:
        await _offlineLibrary(withSeries: choice.group, selectGroup: true);
    }
  }

  void _collections() => _organize(() async {
    final books = ShelfItem.filter(
      _shelf.items,
      '',
      ShelfFilter.all,
      ShelfSort.title,
      null,
    );
    final result = await showDialog<GroupChoice>(
      context: context,
      builder: (_) => ShelfGroups(books: books, series: false),
    );
    if (result == null || !mounted) return;
    if (!result.edit) {
      if (result.name == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_explore(BrowseKind.smart));
        });
      } else {
        _showGroup(collection: result.name);
      }
      return;
    }
    final update = await showDialog<CollectionChange>(
      context: context,
      builder: (_) => CollectionEditor(books: books, name: result.name),
    );
    if (update == null || !mounted) return;
    final changes = <ShelfItem, BookDetails>{};
    for (final book in books) {
      final details = book.details;
      final had = update.original != null && details.contains(update.original!);
      final include = update.members.contains(book);
      if (!had && !include ||
          had && include && update.original == update.name) {
        continue;
      }
      if (book.detailsError || book.detailsConflict != null) {
        throw const FormatException(
          'Review this book in Edit book details before changing its collections.',
        );
      }
      final groups = [
        for (final group in details.collections)
          if (group.toLowerCase() != update.original?.toLowerCase()) group,
        if (include) update.name!,
      ];
      if (groups.length > 64) {
        throw const FormatException('A book can be in up to 64 collections.');
      }
      changes[book] = BookDetails.parse(
        details.organize(collections: groups).toJson(),
      );
    }
    for (final edit in changes.entries) {
      await _shelf.saveDetails(edit.key, edit.value);
    }
    if (mounted) _showGroup(collection: update.name);
  });

  Widget _groups() {
    final colors = Theme.of(context).colorScheme;
    final starred = _filter == ShelfFilter.favorites;
    Widget button(
      IconData icon,
      String text,
      VoidCallback action, {
      bool active = false,
    }) {
      final narrow = MediaQuery.sizeOf(context).width < 380;
      final style = TextButton.styleFrom(
        foregroundColor: active
            ? colors.onPrimaryContainer
            : colors.onSurfaceVariant,
        backgroundColor: active ? colors.primaryContainer : null,
        minimumSize: const Size(40, 40),
        padding: EdgeInsets.symmetric(horizontal: narrow ? 8 : 12),
        textStyle: Theme.of(context).textTheme.labelLarge,
      );
      if (text == 'Favorites' &&
          (narrow || MediaQuery.sizeOf(context).width < 600)) {
        return IconButton(
          tooltip: text,
          onPressed: action,
          icon: Icon(icon),
          style: style,
        );
      }
      return TextButton.icon(
        style: style,
        onPressed: action,
        icon: Icon(icon, size: 18),
        label: Text(text),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          button(
            starred ? Icons.star_rounded : Icons.star_outline_rounded,
            'Favorites',
            () => setState(() {
              _selected = null;
              _filter = starred ? ShelfFilter.all : ShelfFilter.favorites;
            }),
            active: starred,
          ),
          button(
            Icons.collections_bookmark_outlined,
            'Collections',
            _collections,
            active: _collection != null,
          ),
          if (!_sideNavigation)
            button(
              Icons.library_books_outlined,
              'Series',
              () => _explore(BrowseKind.series),
              active: _series != null,
            ),
          if (!_sideNavigation)
            button(
              Icons.person_outline_rounded,
              'Authors',
              () => _explore(BrowseKind.author),
            ),
          button(
            Icons.auto_awesome_outlined,
            'Smart collections',
            () => _explore(BrowseKind.smart),
          ),
          if (!_sideNavigation)
            button(
              Icons.mic_none_rounded,
              'Narrators',
              () => _explore(BrowseKind.narrator),
            ),
        ],
      ),
    );
  }

  void _showThemes() => showAppearancePanel(
    context,
    widget.appearance,
    styles: _styles,
    openThemes: true,
  );

  Widget _controls(bool desk, int matches) {
    final searching = _search.text.trim().isNotEmpty;
    final focused = searching || _filter == ShelfFilter.duplicates;
    final theme = Theme.of(context), remote = _remote;
    final paired = remote != null && remote.servers.isNotEmpty;
    final count = _shelf.items.length;
    final conflict = _shelf.items.any(
      (i) => i.status == SyncState.conflict || i.planRecord.conflict != null,
    );
    final status = !paired
        ? _shelf.items.any((b) => b.group != null)
              ? '$count editions'
              : '$count ${count == 1 ? "book" : "books"}'
        : _shelf.refreshing
        ? 'Checking…'
        : _shelf.offline
        ? 'Offline · Retry'
        : conflict
        ? 'Review sync'
        : 'Connected';
    final filterLabels = [
      'All books',
      'In progress',
      'On device',
      'Online',
      'Favorites',
      'Unread',
      'Finished',
      'Possible duplicates',
      'Want to read',
      'On hold',
      'Abandoned',
      'Up Next',
      'Ebooks only',
      'Audiobooks only',
      'Paired books',
    ];
    final possible =
        _filter == ShelfFilter.all &&
            _collection == null &&
            _series == null &&
            _search.text.isEmpty
        ? ShelfItem.duplicateItems(_shelf.items).length
        : 0;
    final matchActions = <Widget>[
      Semantics(
        liveRegion: true,
        child: Text(
          matches == 1 ? '1 match' : '$matches matches',
          style: theme.textTheme.titleMedium?.copyWith(
            fontFamily: 'ReaderSerif',
            fontWeight: FontWeight.bold,
            color: theme.colorScheme.primary,
          ),
        ),
      ),
      if (searching)
        TextButton.icon(
          onPressed: () => _discover(false),
          icon: const Icon(Icons.manage_search_rounded, size: 19),
          label: const Text('Search inside books'),
        ),
    ];
    final inlineGroups =
        desk &&
        (_sideNavigation || MediaQuery.sizeOf(context).width >= 1150) &&
        MediaQuery.textScalerOf(context).scale(14) <= 17;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (desk && !_coverDesk && !focused)
                  IconButton(
                    tooltip: _hideRail ? 'Show library' : 'Hide library',
                    onPressed: () => setState(() => _hideRail = !_hideRail),
                    icon: Icon(
                      _hideRail
                          ? Icons.view_sidebar_outlined
                          : Icons.view_sidebar_rounded,
                    ),
                  ),
                Flexible(
                  child: Text(
                    desk
                        ? _coverDesk
                              ? 'Library covers'
                              : 'Reading desk'
                        : 'Bookshelf',
                    style: const TextStyle(
                      fontFamily: 'ReaderSerif',
                      fontSize: 32,
                      fontWeight: FontWeight.bold,
                      letterSpacing: -.7,
                    ),
                  ),
                ),
              ],
            ),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Tooltip(
                  message: 'Open Up Next',
                  child: TextButton.icon(
                    onPressed: _locked ? null : _upNext,
                    icon: const Icon(Icons.queue_music_rounded),
                    label: Text(
                      _shelf.queue.isEmpty
                          ? 'Up Next'
                          : 'Up Next  ·  ${_shelf.queue.length}',
                    ),
                  ),
                ),
                if (desk && !_sideNavigation)
                  IconButton(
                    tooltip: 'Transfers',
                    onPressed: _showTransfers,
                    icon: const Icon(Icons.swap_vert_rounded),
                  ),
                if (desk && _coverDesk && !_pickingBooks && _books.isNotEmpty)
                  IconButton(
                    tooltip: 'Select books to upload',
                    onPressed: () => setState(() => _selectCovers = true),
                    icon: const Icon(Icons.checklist_rounded),
                  ),
                if (desk && _coverDesk && !_pickingBooks)
                  IconButton(
                    tooltip: 'Metadata & covers',
                    onPressed: _locked ? null : _metadata,
                    icon: const Icon(Icons.collections_outlined),
                  ),
                if (desk && _coverDesk)
                  IconButton(
                    tooltip: widget.appearance.value.compactCovers
                        ? 'Larger covers'
                        : 'Smaller covers',
                    icon: Icon(
                      widget.appearance.value.compactCovers
                          ? Icons.zoom_in
                          : Icons.zoom_out,
                    ),
                    onPressed: _toggleDensity,
                  ),
                if (desk)
                  IconButton.filledTonal(
                    tooltip: _coverDesk ? 'Reading desk' : 'Browse covers',
                    onPressed: () => setState(() => _coverDesk = !_coverDesk),
                    icon: Icon(
                      _coverDesk
                          ? Icons.view_sidebar_outlined
                          : Icons.grid_view_rounded,
                    ),
                  ),
                if (desk && !_sideNavigation) ...[
                  IconButton(
                    tooltip: 'Discover',
                    onPressed: () => _discover(false),
                    icon: const Icon(Icons.manage_search_rounded),
                  ),
                  IconButton(
                    tooltip: 'Notebook',
                    onPressed: () => _discover(true),
                    icon: const Icon(Icons.bookmarks_outlined),
                  ),
                ],
                if (_roomForActivity && !_coverDesk)
                  IconButton(
                    tooltip: _hideActivity
                        ? 'Show activity panel'
                        : 'Hide activity panel',
                    onPressed: () =>
                        setState(() => _hideActivity = !_hideActivity),
                    icon: Icon(
                      _hideActivity
                          ? Icons.view_sidebar_outlined
                          : Icons.view_sidebar_rounded,
                      textDirection: TextDirection.rtl,
                    ),
                  ),
                if (paired)
                  TextButton.icon(
                    onPressed: _locked || _shelf.refreshing ? null : _sync,
                    icon: Icon(
                      _shelf.refreshing
                          ? Icons.sync_rounded
                          : _shelf.offline
                          ? Icons.cloud_off_outlined
                          : conflict
                          ? Icons.sync_problem_rounded
                          : Icons.cloud_done_outlined,
                      size: 18,
                    ),
                    label: Text(status),
                    style: TextButton.styleFrom(
                      textStyle: theme.textTheme.labelMedium,
                    ),
                  )
                else if (desk)
                  Text(status, style: theme.textTheme.bodyMedium),
              ],
            ),
          ],
        ),
        SizedBox(height: desk ? 10 : 4),
        if (!focused)
          ShelfActivity(
            books: _shelf.items,
            log: _listening,
            onHistory: _locked
                ? null
                : () => showActivity(context, _listening, _shelf.items),
            onOffline: !_canManageQueue ? null : _offlineLibrary,
          ),
        SizedBox(height: desk ? 12 : 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _search,
                focusNode: _searchFocus,
                textInputAction: TextInputAction.search,
                onSubmitted: (q) {
                  if (q.trim().isNotEmpty) unawaited(_discover(false));
                },
                onChanged: (_) => setState(() {
                  _selected = null;
                }),
                decoration: InputDecoration(
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide(
                      color: theme.colorScheme.primary,
                      width: 1.5,
                    ),
                  ),
                  hintText: 'Search your library',
                  isDense: true,
                  filled: true,
                  fillColor: theme.colorScheme.surfaceContainerLow,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide.none,
                  ),
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          icon: const Icon(Icons.close_rounded),
                          onPressed: _clearSearch,
                        ),
                ),
              ),
            ),

            const SizedBox(width: 6),
            PopupMenuButton<String>(
              tooltip: 'Filter and sort',
              icon: Badge(
                isLabelVisible:
                    _filter != ShelfFilter.all || _sort != ShelfSort.recent,
                child: const Icon(Icons.tune_rounded),
              ),
              onSelected: (value) => setState(() {
                _selected = null;
                if (value.startsWith('filter')) {
                  _filter = ShelfFilter.values[int.parse(value.substring(6))];
                } else {
                  _sort = ShelfSort.values.byName(value);
                }
              }),
              itemBuilder: (_) => [
                for (final f in ShelfFilter.values)
                  CheckedPopupMenuItem(
                    value: 'filter${f.index}',
                    checked: _filter == f,
                    child: Text(filterLabels[f.index]),
                  ),
                const PopupMenuDivider(),
                for (final s in ShelfSort.values)
                  CheckedPopupMenuItem(
                    value: s.name,
                    checked: _sort == s,
                    child: Text(
                      [
                        'Continue first',
                        'Title',
                        'Author',
                        'Series order',
                      ][s.index],
                    ),
                  ),
              ],
            ),
            if (inlineGroups && focused) ...[
              const SizedBox(width: 16),
              ...matchActions,
            ],
            if (inlineGroups && !focused) ...[
              const SizedBox(width: 12),
              Flexible(flex: 2, child: _groups()),
            ],
          ],
        ),
        if (!inlineGroups && !focused) ...[
          const SizedBox(height: 6),
          _groups(),
        ],
        if (focused && !inlineGroups)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [...matchActions],
            ),
          ),
        if (possible > 0)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.library_books_outlined, size: 18),
              onPressed: () => setState(() {
                _selected = null;
                _filter = ShelfFilter.duplicates;
              }),
              label: Text('Review possible duplicates ($possible)'),
            ),
          ),
        if (_collection != null || _series != null)
          Align(
            alignment: Alignment.centerLeft,
            child: InputChip(
              avatar: Icon(
                _series == null
                    ? Icons.collections_bookmark_outlined
                    : Icons.library_books_outlined,
                size: 16,
              ),
              label: Text(
                _series ?? _collection!,
                overflow: TextOverflow.ellipsis,
              ),
              onDeleted: () => setState(() {
                _collection = null;
                _series = null;
                _selected = null;
              }),
            ),
          ),
        if (_filter != ShelfFilter.all &&
            (focused || _filter != ShelfFilter.favorites))
          Align(
            alignment: Alignment.centerLeft,
            child: InputChip(
              label: Text(filterLabels[_filter.index]),
              onDeleted: () => setState(() => _filter = ShelfFilter.all),
            ),
          ),
        SizedBox(height: desk ? 10 : 6),
      ],
    );
  }

  Widget _transferPanel() {
    final download = _remote?.download, upload = _remote?.upload;
    final received = download?.receivedBytes ?? upload?.sent ?? 0;
    final total = download?.totalBytes ?? upload?.total ?? 0;
    final cancel = _batch
        ? _downloads!.stop
        : download != null
        ? _remote!.cancelDownload
        : upload?.cancel;
    final phase = download == null
        ? upload?.phase ?? 'Opening book…'
        : switch (download.phase) {
            'checking' => 'Checking download',
            'importing' => 'Adding offline copy',
            'verifying' => 'Verifying download',
            _ => 'Downloading',
          };
    final label = _batch
        ? '${_downloads!.retrying
              ? "Retrying"
              : download == null
              ? "Preparing"
              : phase} ${_downloads!.finished + 1} of ${_downloads!.total} · ${_downloads!.active!.title}'
        : phase;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  total > 0
                      ? '$label · ${(received * 100 / total).floor()}%'
                      : label,
                ),
              ),
              if (cancel != null)
                TextButton(
                  onPressed: upload?.committing == true ? null : cancel,
                  child: const Text('Cancel'),
                ),
            ],
          ),
          LinearProgressIndicator(
            value: total > 0 ? (received / total).clamp(0, 1).toDouble() : null,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final reading = _activeReader != null && !_mini;
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: reading,
          child: ExcludeFocus(
            excluding: reading,
            child: CallbackShortcuts(
              bindings: {
                if (_shelf.items.isNotEmpty && !_pickingBooks)
                  const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                      _focusSearch,
                if (_search.text.isNotEmpty)
                  const SingleActivator(LogicalKeyboardKey.escape):
                      _clearSearch,
                const SingleActivator(
                  LogicalKeyboardKey.keyF,
                  control: true,
                  shift: true,
                ): () =>
                    _discover(false),
                const SingleActivator(
                  LogicalKeyboardKey.keyN,
                  control: true,
                ): () =>
                    _discover(true),
              },
              child: FocusScope(
                autofocus: true,
                child: HeroMode(enabled: !reading, child: _buildShelf(context)),
              ),
            ),
          ),
        ),
        if (_activeReader != null)
          Offstage(
            offstage: _mini,
            child: HeroMode(
              enabled: !_mini,
              child: ExcludeFocus(excluding: _mini, child: _activeReader!),
            ),
          ),
      ],
    );
  }

  Widget _buildShelf(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final empty = _shelf.items.isEmpty && !_busy;
    final desk = useReadingDesk(context);
    final results = ShelfItem.filter(
      _shelf.items,
      _search.text,
      _filter,
      _sort,
      _shelf.recent,
      collection: _collection,
      series: _series,
    );
    final editions = Editions(_shelf);
    final visible =
        _filter == ShelfFilter.all &&
            _search.text.isEmpty &&
            _series == null &&
            _collection == null &&
            !_pickingBooks
        ? editions.fold(results, _selected)
        : results;
    final current =
        visible.where((b) => b.key == _selected).firstOrNull ??
        visible.firstOrNull;
    final others = visible.where((b) => b != current).toList();
    final showGrid = widget.appearance.value.coverGrid;
    final smallGrid = widget.appearance.value.compactCovers;
    final screen = MediaQuery.sizeOf(context).width;
    final columns =
        (screen >= 540 ? 3 : 2) +
        (smallGrid &&
                screen >= 360 &&
                MediaQuery.textScalerOf(context).scale(14) <= 17
            ? 1
            : 0);
    final maxRail = (screen * .33).clamp(210.0, 385.0);
    final deskWidth = (_deskWidth ?? screen * .25).clamp(205.0, maxRail);
    final ordered = _shelf.queue;
    final suggestion = current != null && ordered.isEmpty
        ? _shelf.nextVolume(current)
        : null;
    final strip =
        (_filter != ShelfFilter.all ||
            _search.text.isNotEmpty ||
            _series != null ||
            _collection != null ||
            (ordered.isEmpty && suggestion == null))
        ? null
        : QueueStrip(
            books: suggestion == null ? ordered : [suggestion],
            suggestion: suggestion != null,
            open: _canRead ? (item) => _readItem(item) : null,
            manage: _locked ? null : _upNext,
          );
    VoidCallback? manageBook(ShelfItem b) => _locked || !b.canPlan
        ? null
        : () => _organize(() => _status(context, b));
    VoidCallback? enqueue(ShelfItem b) => _locked || !b.canPlan || _active(b)
        ? null
        : () => _organize(() => _toggleQueue(b));
    VoidCallback? download(ShelfItem book) =>
        _locked || book.local != null || book.differentEdition
        ? null
        : () => _download(book);
    Widget bookList(List<ShelfItem> books) => SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverList.builder(
        itemCount: books.length,
        itemBuilder: (context, index) {
          final book = books[index];
          return Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: ShelfBook(
              key: ValueKey(book.key),
              book: book,
              onDownload: download(book),
              onDetails: _locked ? null : () => _details(book),
              onEdit: _locked ? null : () => _edit(book),
              onFavorite: _locked ? null : () => _edit(book, star: true),
              onTap: !_canRead ? null : () => _readItem(book),
            ),
          );
        },
      ),
    );
    final width = MediaQuery.sizeOf(context).width;
    final focused =
        _search.text.trim().isNotEmpty || _filter == ShelfFilter.duplicates;
    final rail = !focused && _roomForActivity && !_hideActivity;
    final recent = RecentBooks(
      log: _listening,
      books: others,
      open: _canRead ? (book) => _readItem(book) : null,
    );
    ReaderMode? preferredMode(ShelfItem item) {
      final mode = _listening.recent(item.id)?.mode;
      if (item.local == null &&
          item.ebookOffline &&
          (mode == null || _shelf.offline)) {
        return ReaderMode.read;
      }
      return mode;
    }

    final members = current == null ? <ShelfItem>[] : editions.members(current);
    final companions = current == null || members.length > 1 || !current.canLink
        ? <ShelfItem>[]
        : _shelf.items
              .where(
                (b) =>
                    b != current &&
                    b.canLink &&
                    b.id != current.id &&
                    Editions.suggested(current, b),
              )
              .take(3)
              .toList();
    Widget after(bool side) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (current != null &&
            current.local?.format == BookFormat.paired &&
            !_opening)
          TimingShortcut(
            book: current,
            open: _locked ? null : () => _alignment(current),
            edit: _locked
                ? null
                : () => _organize(() async {
                    await _correctTiming(
                      current,
                      current.progress.track,
                      current.progress.positionMs,
                    );
                  }),
          ),
        if (current != null && companions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Material(
              color: colors.secondaryContainer.withValues(alpha: .43),
              borderRadius: BorderRadius.circular(16),
              child: ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                onTap: _locked ? null : () => _editions(current),
                leading: SizedBox(
                  width: 34,
                  child: FittedBox(child: ShelfCover(book: companions.first)),
                ),
                title: Text(
                  companions.length == 1
                      ? 'Review another edition'
                      : 'Review possible editions',
                  style: theme.textTheme.titleSmall,
                ),
                subtitle: Text(
                  companions.first.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Icon(Icons.link_rounded, color: colors.primary),
              ),
            ),
          ),
        if (current != null && members.length > 1)
          LinkedFormats(
            members,
            preferred: members.where(editions.preferred).firstOrNull,
            open: _canRead
                ? (b) {
                    setState(() => _selected = b.key);
                    _readItem(b);
                  }
                : null,
            manage: _locked ? null : () => _editions(current),
          ),
        if (_filter == ShelfFilter.all &&
            _search.text.isEmpty &&
            _series == null &&
            _collection == null)
          recent,
        if (!side && strip != null) strip,
        if (!desk &&
            _filter == ShelfFilter.all &&
            _search.text.isEmpty &&
            _series == null &&
            _collection == null) ...[
          if (others.length >= 4)
            CoverShelf(
              books: others,
              recent: true,
              select: _canRead ? (b) => _selectBookOnShelf(b) : null,
            ),
          CoverShelf(
            books: others,
            select: _canRead ? (b) => _selectBookOnShelf(b) : null,
          ),
        ],
      ],
    );
    final labels =
        width >= (Platform.isWindows ? 910 : 690) &&
        MediaQuery.textScalerOf(context).scale(14) <= 17;
    Widget action(String name, IconData icon, VoidCallback handler) {
      final callback = _locked ? null : handler;
      if (empty && icon == Icons.add_rounded) {
        return FilledButton.icon(
          onPressed: callback,
          icon: Icon(icon),
          label: Text(name),
        );
      }
      if (empty || labels) {
        return TextButton.icon(
          onPressed: callback,
          icon: Icon(icon, size: 20),
          label: Text(name),
        );
      }
      return IconButton(tooltip: name, onPressed: callback, icon: Icon(icon));
    }

    final actions = [
      action('Add books', Icons.add_rounded, _addBooks),
      action('Online library', Icons.cloud_outlined, _remoteLibraries),
    ];
    return Scaffold(
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_mini) MiniPlayer(_session!),
          if (!desk && MediaQuery.viewInsetsOf(context).bottom == 0)
            ShelfNavigation(index: 0, select: _destination),
        ],
      ),
      appBar: AppBar(
        title: Row(
          children: [
            if (width >= 390 || empty) ...[
              Icon(Icons.auto_stories_rounded, size: 26, color: colors.primary),
              const SizedBox(width: 10),
            ],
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
          if (_pickingBooks) ...[
            IconButton(
              tooltip: 'Edit selected covers',
              icon: const Icon(Icons.collections_outlined),
              onPressed: _locked || _selectedUploads.isEmpty ? null : _metadata,
            ),
            TextButton.icon(
              onPressed: _selectedUploads.isEmpty ? null : _showTransfers,
              icon: const Icon(Icons.cloud_upload_outlined),
              label: Text('Upload (${_selectedUploads.length})'),
            ),
            IconButton(
              tooltip: 'Clear selection',
              onPressed: () => setState(_endSelection),
              icon: const Icon(Icons.close_rounded),
            ),
          ] else if (_shelf.items.isNotEmpty)
            ...actions,
          if (!_pickingBooks)
            IconButton(
              tooltip: 'Appearance',
              onPressed: () => showAppearancePanel(
                context,
                widget.appearance,
                styles: _styles,
                openThemes: _styles?.status == StyleStatus.review,
              ),
              icon: ListenableBuilder(
                listenable: _styles ?? widget.appearance,
                builder: (context, child) => Badge(
                  isLabelVisible: _styles?.status == StyleStatus.review,
                  child: child,
                ),
                child: const Text(
                  'Aa',
                  style: TextStyle(
                    fontFamily: 'ReaderSerif',
                    fontSize: 20,
                    letterSpacing: -.7,
                  ),
                ),
              ),
            ),
          if (!_pickingBooks)
            PopupMenuButton<String>(
              tooltip: 'Library tools',
              onSelected: (action) {
                if (action == 'upload-standalone' && _uploadTo != null) {
                  _setUploadTarget(_uploadTo!, standalone: !_includeStandalone);
                  return;
                }
                if (action.startsWith('publish:')) {
                  _setUploadTarget(action.substring(8));
                  return;
                }
                switch (action) {
                  case 'synchronization':
                    unawaited(_synchronization());
                  case 'metadata':
                    unawaited(_metadata());
                  case 'review-library':
                    unawaited(_reviewLibrary());
                  case 'editions':
                    if (current != null) unawaited(_editions(current));
                  case 'transfers':
                    unawaited(_showTransfers());
                  case 'imports':
                    unawaited(_showImports());
                  case 'discover':
                  case 'notebook':
                    unawaited(_discover(action == 'notebook'));
                  case 'save':
                  case 'restore':
                  case 'export':
                    _backup(action);
                  case 'offline':
                    unawaited(_offlineLibrary());
                  case 'activity':
                    unawaited(showActivity(context, _listening, _shelf.items));
                  case 'listening':
                    unawaited(showListening(context, _listening, _shelf.items));
                  case 'host':
                    _hostLibrary();
                  case 'prepare':
                    _prepare();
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
                  value: 'review-library',
                  enabled: !_locked && _shelf.items.isNotEmpty,
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.fact_check_outlined),
                      SizedBox(width: 10),
                      Flexible(child: Text('Library review')),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'metadata',
                  enabled: !_locked,
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.collections_outlined),
                      SizedBox(width: 10),
                      Flexible(child: Text('Metadata & covers')),
                    ],
                  ),
                ),
                if (Platform.isWindows)
                  PopupMenuItem(
                    value: 'synchronization',
                    enabled: !_locked && !_opening,
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.graphic_eq_rounded),
                        SizedBox(width: 10),
                        Flexible(child: Text('Synchronization')),
                      ],
                    ),
                  ),
                PopupMenuItem(
                  value: 'editions',
                  enabled: current != null && !_locked,
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.link_rounded),
                      SizedBox(width: 10),
                      Flexible(child: Text('Editions')),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'transfers',
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.swap_vert_rounded),
                      SizedBox(width: 10),
                      Flexible(child: Text('Transfers')),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'imports',
                  enabled: !_locked,
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.playlist_add_rounded),
                      SizedBox(width: 10),
                      Flexible(child: Text('Imports')),
                    ],
                  ),
                ),
                if (_shelf.items.isNotEmpty) ...[
                  PopupMenuItem(
                    value: 'discover',
                    enabled: _canRead,
                    child: const Text('Search inside all books'),
                  ),
                  PopupMenuItem(
                    value: 'notebook',
                    enabled: _canRead,
                    child: const Text('Open Notebook'),
                  ),
                ],
                PopupMenuItem(
                  value: 'activity',
                  enabled: !_locked,
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.insights_rounded),
                      SizedBox(width: 10),
                      Flexible(child: Text('Activity')),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'listening',
                  enabled: !_locked,
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.bar_chart_rounded),
                      SizedBox(width: 10),
                      Flexible(child: Text('Listening statistics')),
                    ],
                  ),
                ),
                if (_shelf.items.isNotEmpty)
                  PopupMenuItem(
                    value: 'offline',
                    enabled: _canManageQueue,
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.offline_pin_outlined),
                        SizedBox(width: 10),
                        Flexible(child: Text('Offline library')),
                      ],
                    ),
                  ),
                if (Platform.isWindows)
                  PopupMenuItem(
                    value: 'prepare',
                    enabled: !_locked,
                    child: const Text('Prepare on this PC'),
                  ),
                if (Platform.isWindows && _remote != null) ...[
                  for (final server in _remote!.servers.where(
                    _remote!.canUpload,
                  ))
                    CheckedPopupMenuItem(
                      value: 'publish:${server.id}',
                      checked: _uploadTo == server.id,
                      enabled: !_locked,
                      child: Text('Upload new preparations to ${server.name}'),
                    ),
                  if (_uploadTo != null)
                    CheckedPopupMenuItem(
                      value: 'upload-standalone',
                      checked: _includeStandalone,
                      enabled: !_locked,
                      child: const Text('Include standalone imports'),
                    ),
                  if (_uploadTo != null)
                    PopupMenuItem(
                      value: 'publish:',
                      enabled: !_locked,
                      child: const Text('Turn off automatic uploads'),
                    ),
                ],
                PopupMenuItem(
                  value: 'save',
                  enabled: !_locked,
                  child: const Text('Back up reading data'),
                ),
                PopupMenuItem(
                  value: 'restore',
                  enabled: !_locked && !_mini,
                  child: const Text('Restore reading data'),
                ),
                if (Platform.isWindows)
                  PopupMenuItem(
                    value: 'export',
                    enabled: !_locked && _books.isNotEmpty,
                    child: const Text('Export books and reading data'),
                  ),
                if (widget.serverScreenBuilder != null)
                  PopupMenuItem(
                    value: 'host',
                    enabled: !_locked,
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
                return CustomScrollView(
                  controller: _shelfScroll,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  // The phone's outer scroll offset can hide the entire desk
                  // header after rotation. Each layout owns its scroll state.
                  key: PageStorageKey<String>(
                    desk
                        ? _coverDesk
                              ? 'cover-desk'
                              : 'reading-desk'
                        : 'bookshelf',
                  ),
                  slivers: [
                    if (Platform.isWindows)
                      SliverToBoxAdapter(
                        child: PreparationStrip(
                          _preparations,
                          _locked || _opening ? null : _synchronization,
                        ),
                      ),
                    SliverToBoxAdapter(
                      child: UploadStrip(
                        _transfers,
                        () => _showTransfers(uploads: true),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: ImportPulse(
                        _imports,
                        _locked ? null : _showImports,
                      ),
                    ),
                    if (_transfer ||
                        _batch ||
                        (_opening && _activeReader == null))
                      SliverToBoxAdapter(child: _transferPanel())
                    else if (_busy)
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
                                  'Your library',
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
                                      ? 'Add or drop an EPUB, audiobook or prepared book. Pair both formats to follow the narration.'
                                      : 'Add an EPUB, an audiobook or a prepared book. Connect your online library to continue across devices.',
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
                    else if (_shelf.items.isNotEmpty) ...[
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(20, desk ? 10 : 0, 20, 4),
                        sliver: SliverToBoxAdapter(
                          child: _controls(desk, results.length),
                        ),
                      ),
                      if (current == null)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.all(32),
                            child: Column(
                              children: [
                                Icon(
                                  Icons.search_off_rounded,
                                  size: 36,
                                  color: colors.primary,
                                ),
                                const SizedBox(height: 12),
                                const Text(
                                  'No books match your search or filter.',
                                ),
                                TextButton(
                                  onPressed: () => setState(() {
                                    _search.clear();
                                    _filter = ShelfFilter.all;
                                    _series = null;
                                    _collection = null;
                                  }),
                                  child: const Text('Show all books'),
                                ),
                              ],
                            ),
                          ),
                        )
                      else if (desk && _coverDesk)
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(28, 0, 28, 34),
                          sliver: SliverGrid.builder(
                            gridDelegate:
                                SliverGridDelegateWithMaxCrossAxisExtent(
                                  maxCrossAxisExtent: smallGrid ? 166 : 204,
                                  mainAxisSpacing: smallGrid ? 16 : 24,
                                  crossAxisSpacing: smallGrid ? 18 : 28,
                                  mainAxisExtent:
                                      (smallGrid ? 202 : 246) +
                                      MediaQuery.textScalerOf(context)
                                          .scale(100),
                                ),
                            itemCount: visible.length,
                            itemBuilder: (ctx, i) {
                              final b = visible[i];
                              return CoverTile(
                                selected: _selectedUploads.contains(b.id),
                                selecting: _pickingBooks,
                                select: b.local == null || _locked
                                    ? null
                                    : () => _toggleUpload(b),
                                book: b,
                                open: _canRead
                                    ? () => setState(() {
                                        _selected = b.key;
                                        _coverDesk = false;
                                      })
                                    : null,
                                details: _locked ? null : () => _details(b),
                                queue: enqueue(b),
                              );
                            },
                          ),
                        )
                      else if (desk)
                        SliverFillRemaining(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (!_hideRail || focused) ...[
                                DeskRail(
                                  key: ValueKey(
                                    focused ? (_search.text, _filter) : null,
                                  ),
                                  heading: focused ? 'Matches' : 'My library',
                                  width: focused ? maxRail : deskWidth,
                                  review: _locked || _mini
                                      ? null
                                      : _reviewLibrary,
                                  navigation: _sideNavigation && !focused
                                      ? _deskLinks()
                                      : null,
                                  books: visible,
                                  selected: current,
                                  onSelect: (value) {
                                    setState(() => _selected = value.key);
                                  },
                                ),
                                if (screen >= 920 && !focused)
                                  MouseRegion(
                                    cursor: SystemMouseCursors.resizeColumn,
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onDoubleTap: () =>
                                          setState(() => _deskWidth = null),
                                      onHorizontalDragUpdate: (e) => setState(
                                        () => _deskWidth =
                                            (deskWidth + e.delta.dx).clamp(
                                              205.0,
                                              maxRail,
                                            ),
                                      ),
                                      child: SizedBox(
                                        width: 10,
                                        child: Center(
                                          child: Container(
                                            height: 38,
                                            width: 3,
                                            decoration: BoxDecoration(
                                              color: colors.outlineVariant,
                                              borderRadius:
                                                  BorderRadius.circular(4),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                              Expanded(
                                child: SingleChildScrollView(
                                  padding: EdgeInsets.all(rail ? 16 : 22),
                                  child: ContinueBook(
                                    preferences: widget.appearance.value,
                                    onThemes: _showThemes,
                                    active: _active(current),
                                    preferred: preferredMode(current),
                                    tint: widget.appearance.value.coverTints,
                                    onMode: !_canRead || _mini
                                        ? null
                                        : (mode) => _openMode(current, mode),
                                    onPlan: manageBook(current),
                                    onQueue: enqueue(current),
                                    afterBook: after(rail),
                                    wide: true,
                                    book: current,
                                    onDownload: download(current),
                                    onDetails: _locked
                                        ? null
                                        : () => _details(current),
                                    onEdit: _locked
                                        ? null
                                        : () => _edit(current),
                                    onFavorite: _locked
                                        ? null
                                        : () => _edit(current, star: true),
                                    onCollection: (name) =>
                                        _showGroup(collection: name),
                                    onSeries: () => _explore(
                                      BrowseKind.series,
                                      name: current.details.series,
                                    ),
                                    onOpen: !_canRead
                                        ? null
                                        : () => _readItem(current),
                                  ),
                                ),
                              ),
                              if (rail)
                                QueueRail(
                                  strip ??
                                      QueueStrip(
                                        books: const [],
                                        open: null,
                                        manage: _locked ? null : _upNext,
                                      ),
                                  notebook: DeskNotebook(
                                    key: ValueKey((
                                      current.key,
                                      current.source?.entry.revision,
                                      _passageRefresh,
                                    )),
                                    book: current,
                                    library: widget.library,
                                    open: _canRead
                                        ? () => _discover(true, only: current)
                                        : null,
                                  ),
                                  activity: DeskWeek(
                                    log: _listening,
                                    open: _locked
                                        ? null
                                        : () => showActivity(
                                            context,
                                            _listening,
                                            _shelf.items,
                                          ),
                                  ),
                                ),
                            ],
                          ),
                        )
                      else if (focused && visible.length > 1)
                        bookList(visible)
                      else ...[
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                          sliver: SliverToBoxAdapter(
                            child: ContinueBook(
                              preferences: widget.appearance.value,
                              onThemes: _showThemes,
                              active: _active(current),
                              preferred: preferredMode(current),
                              tint: widget.appearance.value.coverTints,
                              onMode: !_canRead || _mini
                                  ? null
                                  : (mode) => _openMode(current, mode),
                              onPlan: manageBook(current),
                              onQueue: enqueue(current),
                              afterBook: after(false),
                              book: current,
                              onDownload: download(current),
                              onDetails: _locked
                                  ? null
                                  : () => _details(current),
                              onEdit: _locked ? null : () => _edit(current),
                              onFavorite: _locked
                                  ? null
                                  : () => _edit(current, star: true),
                              onCollection: (name) =>
                                  _showGroup(collection: name),
                              onSeries: () => _explore(
                                BrowseKind.series,
                                name: current.details.series,
                              ),
                              onOpen: !_canRead
                                  ? null
                                  : () => _readItem(current),
                            ),
                          ),
                        ),
                        if (others.isNotEmpty)
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(22, 0, 16, 14),
                            sliver: SliverToBoxAdapter(
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      'On your shelf',
                                      style: theme.textTheme.titleLarge
                                          ?.copyWith(
                                            fontFamily: 'ReaderSerif',
                                            fontWeight: FontWeight.bold,
                                          ),
                                    ),
                                  ),
                                  if (showGrid &&
                                      screen >= 360 &&
                                      MediaQuery.textScalerOf(context)
                                              .scale(14) <=
                                          17)
                                    IconButton(
                                      tooltip: smallGrid
                                          ? 'Larger covers'
                                          : 'Smaller covers',
                                      icon: Icon(
                                        smallGrid
                                            ? Icons.zoom_in
                                            : Icons.zoom_out,
                                      ),
                                      onPressed: _toggleDensity,
                                    ),
                                  IconButton(
                                    tooltip: showGrid
                                        ? 'List view'
                                        : 'Cover grid',
                                    icon: Icon(
                                      showGrid
                                          ? Icons.view_list_rounded
                                          : Icons.grid_view_rounded,
                                    ),
                                    onPressed: () async {
                                      try {
                                        await widget.appearance.update(
                                          widget.appearance.value.copyWith(
                                            coverGrid: !showGrid,
                                          ),
                                        );
                                        _changed();
                                      } catch (_) {
                                        _message(
                                          'Could not save the shelf layout.',
                                        );
                                      }
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ),
                        if (showGrid)
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                            sliver: SliverGrid.builder(
                              gridDelegate:
                                  SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: columns,
                                    crossAxisSpacing: 18,
                                    mainAxisSpacing: 20,
                                    mainAxisExtent:
                                        (width - 40 - 18 * (columns - 1)) /
                                            columns *
                                            1.37 +
                                        MediaQuery.textScalerOf(context)
                                            .scale(100),
                                  ),
                              itemCount: others.length,
                              itemBuilder: (ctx, i) {
                                final b = others[i];
                                return CoverTile(
                                  selected: _selectedUploads.contains(b.id),
                                  selecting: _pickingBooks,
                                  select: b.local == null || _locked
                                      ? null
                                      : () => _toggleUpload(b),
                                  book: b,
                                  open: _canRead ? () => _readItem(b) : null,
                                  details: _locked ? null : () => _details(b),
                                  queue: enqueue(b),
                                );
                              },
                            ),
                          )
                        else
                          bookList(others),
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
