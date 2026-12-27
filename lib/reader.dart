import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show ScrollDirection, RenderAbstractViewport;
import 'package:flutter/services.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import 'appearance.dart';
import 'style_sync.dart';
import 'annotations.dart';
import 'passage_store.dart';
import 'passage_breaks.dart';
import 'passage_panel.dart';
import 'appearance_panel.dart';
import 'timing_calibration.dart';
import 'book.dart';
import 'book_search.dart';
import 'search_panel.dart';
import 'chapters.dart';
import 'chapter_directory.dart';
import 'bookshelf.dart';
import 'unified_shelf.dart';
import 'reading_sync.dart';
import 'playback_session.dart';
import 'smart_resume.dart';
import 'reader_display.dart';
import 'reader_audio.dart';
import 'listening.dart';
import 'listening_panel.dart';
import 'cover_import.dart';
import 'sleep_panel.dart';
import 'reading_text.dart';
import 'reading_navigation.dart';
import 'timeline.dart';
import 'reading_plan.dart';
import 'notebook.dart';
import 'reading_session.dart';
import 'reader_modes.dart';
import 'chapter_pages.dart';
import 'pagination.dart';

/// Stay on the current lines until the narration approaches an edge.
({double top, double bottom}) followWindow(
  double height,
  double line,
  double anchor,
) {
  final margin = math.max(height * .17, line * 1.35);
  final y = math.max(0.0, height - line) * anchor;
  return (
    top: math.max(0.0, y - margin),
    bottom: math.min(height, y + line + margin),
  );
}

/// Expands only the visual range. The package's word timing remains unchanged.
TextRange readerHighlightRange(
  String text,
  int start,
  int end,
  HighlightRangeMode mode,
) {
  start = start.clamp(0, text.length);
  end = end.clamp(start, text.length);
  if (start == end || mode == HighlightRangeMode.word) {
    return TextRange(start: start, end: end);
  }
  return PassageBreaks(
    text,
    phrases: mode == HighlightRangeMode.phrase,
  ).rangeAt(start);
}

/// Visual anchor for Read & Listen. Resolve a pause from the two timings
/// around it so seeking into a gap works just like playing through it.
/// The audio clock, navigation and original word intervals stay exact.
class NarrationHighlight {
  NarrationHighlight(this.book, this.blocks);
  final ReaderBook book;
  final Map<String, int> blocks;
  PassageBreaks? _breaks;
  bool _phrases = false;
  String? _id;

  TextRange range(BookCue cue, HighlightRangeMode mode) {
    if (mode == HighlightRangeMode.word) {
      return TextRange(start: cue.start, end: cue.end);
    }
    final phrases = mode == HighlightRangeMode.phrase;
    if (_breaks == null || _id != cue.blockId || phrases != _phrases) {
      _id = cue.blockId;
      _phrases = phrases;
      _breaks = PassageBreaks(
        book.blocks[blocks[cue.blockId]!].text,
        phrases: phrases,
      );
    }
    return _breaks!.rangeAt(cue.start);
  }

  BookCue? at(int track, int ms, HighlightRangeMode mode, {bool hold = false}) {
    final i = book.cueIndexAtOrBefore(track, ms);
    if (i < 0) return null;
    final word = book.cues[i];
    if (ms < word.endMs) return word;
    if (mode == HighlightRangeMode.word || i + 1 >= book.cues.length) {
      return null;
    }
    final next = book.cues[i + 1];
    if (next.track != track ||
        next.blockId != word.blockId ||
        !blocks.containsKey(word.blockId)) {
      return null;
    }
    if (hold) return word;
    final group = range(word, mode);
    return next.start >= group.start && next.start < group.end ? word : null;
  }
}

class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    required this.book,
    required this.progress,
    required this.onProgress,
    this.initialTextPlace,
    this.initialMode,
    this.initialJump,
    this.checkText,
    this.adoptText,
    this.onReadFinished,
    this.onTextPlace,
    this.autoplay = false,
    this.onStarted,
    this.onAdvance,
    this.onFinished,
    this.session,
    this.handoff,
    this.syncStatus,
    this.styles,
    this.passages,
    this.switchBook,
    this.shelf = const [],
    this.selectedItem,
    this.listening,
    required this.appearance,
  });

  final ReaderBook book;
  final ReadingProgress progress;
  final Future<void> Function(ReadingProgress) onProgress;
  final TextPlace? initialTextPlace;
  final ReaderMode? initialMode;
  final LibraryJump? initialJump;
  final Future<VersionedPlan?> Function()? checkText;
  final ValueChanged<TextPlace>? adoptText;
  final Future<ShelfItem?> Function(int)? onReadFinished;
  final Future<void> Function(TextPlace)? onTextPlace;
  final bool autoplay;
  final VoidCallback? onStarted;
  final ValueChanged<ShelfItem>? onAdvance;
  final Future<ShelfItem?> Function()? onFinished;
  final PlaybackSession? session;
  final PositionSync? handoff;
  final ValueNotifier<SyncState>? syncStatus;
  final PassageStore? passages;
  final List<ShelfItem> shelf;
  final ShelfItem? selectedItem;
  final ListeningLog? listening;
  final ValueChanged<ShelfItem>? switchBook;
  final AppearanceController appearance;
  final StyleSync? styles;

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

typedef _SeekRange = ({
  TimelineMode mode,
  int origin,
  int? duration,
  int track,
});

enum _DeskTab { chapters, find, saved, books }

class _ReaderScreenState extends State<ReaderScreen>
    with WidgetsBindingObserver {
  late final _player = ReaderAudio(enabled: _hasAudio);
  final _meter = ListeningMeter();
  final _clockSource = Stopwatch()..start();
  late final _listeningKey = listeningKey(_book.id);
  bool _hidden = false;
  bool _listeningMode = false;
  late final _locations = TextLocations(_book, _index);
  late TextPlace _text;
  late TextPlace _cursor;
  TextPlace? _savedText;
  bool _silent = false;
  bool _scrollByUser = false;
  bool _audioInitialized = false;
  final _pages = GlobalKey<ChapterPagesState>();
  final _scrollKeys = <int, GlobalKey>{};
  final _fragments = <(int, int), TextRange>{};
  Future<void> _textQueue = Future.value();
  PageLayout get _layout =>
      _preferences.layoutFor(_silent ? ReaderMode.read : ReaderMode.combined);
  bool get _paged => _layout != PageLayout.scroll;
  TextPlace get _anchor => _silent
      ? _text
      : _follow
      ? _locations.forCue(_cue) ?? _cursor
      : _cursor;
  ReaderMode get _mode => _silent
      ? ReaderMode.read
      : _listeningMode
      ? ReaderMode.listen
      : ReaderMode.combined;

  final _reading = ReadingMeter();
  bool _foreground = true, _checkingText = false, _finishingText = false;
  int? _pageBegan, _wpm;
  int _along = 0;
  bool _pageSample = true;
  VersionedPlan? _offer;
  bool get _textVisible =>
      _foreground &&
      !_hidden &&
      !_closing &&
      !_mini &&
      !_disposed &&
      !_listeningMode &&
      _book.blocks.isNotEmpty &&
      _origin == null &&
      _controlHolds == 0 &&
      !_searchFocus.hasFocus &&
      ModalRoute.isCurrentOf(context) != false;

  void _readingTick({bool interaction = false, bool pause = false}) {
    if (!mounted || _disposed) return;
    final now = _clockSource.elapsedMilliseconds;
    final visible = !pause && _silent && _textVisible;
    if (_reading.idle(now)) _pageSample = false;
    final elapsed = _reading.tick(
      now,
      visible: visible,
      interaction: interaction,
    );
    if (elapsed > 0) {
      widget.listening?.addReading(_listeningKey, elapsed, DateTime.now());
    }
    if (!visible) {
      _pageBegan = null;
      _pageSample = false;
    }
  }

  void _rememberMode() {
    final log = widget.listening;
    if (log != null) unawaited(log.remember(_book.id, _mode));
  }

  void _turnText(TextPlace place) {
    if (_silent) {
      _readingTick(interaction: true);
      final began = _pageBegan;
      final ms = _reading.session;
      final log = widget.listening;
      if (log != null && began != null && _pageSample && ms - began >= 5000) {
        final words = _locations.wordsBetween(_text, place);
        if (log.recordPace(_listeningKey, words, ms - began, DateTime.now())) {
          _wpm = log.activity(key: _listeningKey).wpm ?? log.activity().wpm;
        }
      }
      _pageBegan = ms;
      _pageSample = true;
    }
    _browse(place, save: _origin == null, turn: true);
  }

  bool get _canReceiveText =>
      mounted &&
      !_disposed &&
      _silent &&
      _textVisible &&
      !_scrollByUser &&
      !_hasSelection &&
      !_finishingText;

  Future<void> _checkText() async {
    final probe = widget.checkText;
    if (probe == null || _checkingText || !_canReceiveText) return;
    _checkingText = true;
    final expected = _text;
    final displayed = _offer;
    try {
      await _textQueue;
      if (!_canReceiveText || expected != _text) return;
      final plan = await probe();
      if (!_canReceiveText || expected != _text || displayed != _offer) return;
      if (plan == null) {
        if (_offer != null) setState(() => _offer = null);
        return;
      }
      final place = plan.value.textPlace;
      if (place == null || _locations.at(place.block, place.offset) == _text) {
        if (_offer != null) setState(() => _offer = null);
        return;
      }
      if (_offer?.version != plan.version) setState(() => _offer = plan);
    } catch (_) {
      // A disconnected reader remains on its local page.
    } finally {
      _checkingText = false;
    }
  }

  void _answerText(bool follow) {
    final plan = _offer;
    if (plan == null || !_canReceiveText) return;
    final incoming = plan.value.textPlace!;
    widget.adoptText?.call(incoming);
    _savedText = incoming;
    setState(() => _offer = null);
    if (follow) {
      _match = null;
      _browse(_locations.at(incoming.block, incoming.offset), save: false);
    } else {
      _recordText(_text);
    }
  }

  Future<void> _sessionDetails({
    bool finish = false,
    bool summary = false,
  }) async {
    if (_book.blocks.isEmpty || _finishingText || !mounted) return;
    _readingTick(pause: true);
    final log = widget.listening;
    final rating = await showReadingSession(
      context,
      title: _displayTitle,
      elapsed: _reading.session + _along,
      remaining: _locations.bookMinutes(_text, _wpm),
      chapter: _locations.remainingMinutes(_text, wpm: _wpm),
      wpm: _wpm,
      rating: _jacket.plan.rating,
      dailyGoal: log?.target(ActivityKind.reading) ?? 0,
      finishing: finish,
      allowFinish:
          !summary && widget.onReadFinished != null && !_jacket.finished,
      percent: _text.percent,
    );
    if (!mounted || _disposed) return;
    _readingTick(interaction: true);
    if (rating == null || widget.onReadFinished == null || _closing) return;
    _finishingText = true;
    try {
      await _textQueue;
      final next = await widget.onReadFinished!(rating);
      if (!mounted) return;
      var open = false;
      if (next != null) {
        open =
            await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Book finished'),
                content: Text('Up next · ${next.title}'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Back to library'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('Open next'),
                  ),
                ],
              ),
            ) ??
            false;
      }
      if (mounted) await _close(switchTo: open ? next : null);
    } catch (error) {
      if (mounted) _reportError('Finishing book', error);
    } finally {
      _finishingText = false;
    }
  }

  void _recordText(TextPlace target) {
    if (_savedText == target) return;
    _savedText = target;
    _textQueue = _textQueue.then((_) async {
      try {
        await widget.onTextPlace?.call(target);
      } catch (error) {
        if (_savedText == target) _savedText = null;
        if (mounted) _reportError('Saving text position', error);
      }
    });
  }

  void _browse(TextPlace target, {bool save = true, bool turn = false}) {
    if (!turn) {
      _readingTick(interaction: true);
      _pageSample = false;
    }
    _offer = null;
    setState(() {
      _follow = false;
      _browsingChapter = target.chapter;
      _cursor = target;
      if (_silent) _text = target;
    });
    if (_silent && save) _recordText(target);
    if (!_paged) _restoreText(target);
  }

  void _captureScroll() {
    if (!_scrollByUser || _paged || !mounted || _closing) return;
    _scrollByUser = false;
    if (_origin != null || _follow) return;
    final visible =
        _positions.itemPositions.value
            .where((i) => i.itemTrailingEdge > .025)
            .toList()
          ..sort((a, b) => a.index.compareTo(b.index));
    if (visible.isEmpty) return;
    final index = visible.first.index;
    final object = _scrollKeys[index]?.currentContext?.findRenderObject();
    final paragraph = readerParagraph(object);
    var offset = 0;
    if (paragraph != null && paragraph.attached && paragraph.hasSize) {
      final viewport = RenderAbstractViewport.of(paragraph);
      final top = -paragraph.localToGlobal(Offset.zero, ancestor: viewport).dy;
      if (top > 0) {
        offset = paragraph.getPositionForOffset(Offset(0, top + 2)).offset;
      }
    }
    final place = _locations.at(index, offset);
    setState(() {
      _cursor = place;
      if (_silent) _text = place;
      _browsingChapter = place.chapter;
    });
    if (_silent) {
      _offer = null;
      _recordText(place);
    }
  }

  void _restoreText(TextPlace place) {
    if (_book.blocks.isEmpty || _paged) return;
    _scrollByUser = false;
    _scrollToBlock(place.block, jump: true, alignment: 0);
    final request = _scrollRequest;
    void reveal(int retries) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            _paged ||
            _follow ||
            request != _scrollRequest ||
            _scrollByUser) {
          return;
        }
        final ctx = _scrollKeys[place.block]?.currentContext;
        final paragraph = readerParagraph(ctx?.findRenderObject());
        if (ctx == null || paragraph == null || !paragraph.hasSize) {
          if (retries > 0) reveal(retries - 1);
          return;
        }
        final length = _book.blocks[place.block].text.length;
        if (place.offset <= 0 || length == 0) return;
        final start = math.min(place.offset, length - 1);
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: start + 1),
        );
        final pos = Scrollable.maybeOf(ctx)?.position;
        if (boxes.isEmpty || pos == null) return;
        final target = RenderAbstractViewport.of(paragraph)
            .getOffsetToReveal(paragraph, 0, rect: boxes.first.toRect())
            .offset;
        pos.jumpTo(target.clamp(pos.minScrollExtent, pos.maxScrollExtent));
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) reveal(3);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _chooseMode() async {
    final narration = _locations.forCue(_cue);
    final readingJump = !_silent && !_follow ? _cursor : narration;
    final result = await showReaderModes(
      context,
      preferences: _preferences.copyWith(readerMode: _mode),
      text: _book.blocks.isNotEmpty,
      audio: _hasAudio,
      place: _savedText,
      audioPlace: _time(_positionMs),
      jumpLabel:
          _origin != null || readingJump == null || readingJump == _savedText
          ? null
          : !_silent && !_follow
          ? 'Read from this page'
          : 'Read from narration',
    );
    if (result == null || !mounted || _closing) return;
    if (result.jump && readingJump != null) {
      _text = readingJump;
      _recordText(readingJump);
    }
    await _switchMode(result.settings);
  }

  Future<void> _switchMode(ReaderPreferences next) async {
    _captureScroll();
    _readingTick(pause: true);
    final read = next.readerMode == ReaderMode.read;
    if (_origin != null) await _returnToPlace();
    if (!mounted || _closing) return;
    if (read && _playing) await _togglePlayback();
    if (!mounted || _closing) return;
    _searchFocus.unfocus();
    final wasReading = _silent;
    final keepBrowsing =
        !_follow &&
        !wasReading &&
        next.readerMode == ReaderMode.combined &&
        !_listeningMode;
    _scrollRequest++;
    setState(() {
      if (read && !wasReading) {
        _text = _savedText ?? _locations.forCue(_cue) ?? _cursor;
      }
      _silent = read;
      _listeningMode = next.readerMode == ReaderMode.listen;
      _follow = !read && !keepBrowsing;
      _browsingChapter = _follow ? null : _anchor.chapter;
      _preferences = next;
      _match = null;
      _repeat = null;
      if (read) {
        _previous = null;
        _clearSleep();
      }
    });
    _rememberMode();
    if (read) {
      unawaited(_checkText());
    }
    if (read && _book.blocks.isNotEmpty) _recordText(_text);
    final write = _updatePreferences(next);
    if (!read && !_ready && _hasAudio && !_loading) {
      await _runAudio(() async {
        if (!_ready) {
          await _loadTrack(
            _track,
            positionMs: _positionMs,
            pausedAtMs: _pausedAtMs,
          );
        }
      });
    }
    if (mounted && !_listeningMode) {
      if (_follow) {
        _followCue(jump: true);
      } else {
        _restoreText(_anchor);
      }
    }
    await write;
  }

  Widget _modeButton() => IconButton(
    tooltip: 'Reading mode',
    icon: Icon(_mode.icon),
    onPressed: _closing || _loading ? null : () => _withControls(_chooseMode),
  );

  BookCue? _readTarget() {
    if (!_hasAudio || _book.blocks.isEmpty) return null;
    final end =
        _chapters.elementAtOrNull(_text.chapter + 1)?.block ??
        _book.blocks.length;
    for (var i = _text.block; i < end; i++) {
      final block = _book.blocks[i];
      final cue = _navigation.selected(
        block.id,
        i == _text.block ? _text.offset : 0,
        block.text.length,
      );
      if (cue != null) return cue;
    }
    return null;
  }

  Widget _readBar(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final target = _readTarget();
    final label = _chapters.elementAtOrNull(_text.chapter)?.title ?? 'Chapters';
    return Material(
      color: colors.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Chapters',
                icon: const Icon(Icons.toc_rounded),
                onPressed: () => _withControls(_showChapters),
              ),
              Expanded(
                child: InkWell(
                  onTap: () => _withControls(_showChapters),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                      Text(
                        '${_text.percent}% read',
                        style: Theme.of(context).textTheme.labelSmall
                            ?.copyWith(color: colors.primary),
                      ),
                    ],
                  ),
                ),
              ),
              if (_focusMode)
                IconButton(
                  tooltip: 'Exit focus mode',
                  onPressed: () => setState(() => _focusMode = false),
                  icon: const Icon(Icons.unfold_more_rounded),
                ),
              if (widget.listening != null && _book.blocks.isNotEmpty)
                IconButton(
                  tooltip: 'Reading session',
                  onPressed: () => _withControls(() => _sessionDetails()),
                  icon: const Icon(Icons.insights_rounded),
                ),
              if (target != null)
                IconButton.filledTonal(
                  tooltip: 'Listen from here',
                  onPressed: _closing
                      ? null
                      : () => _goToCue(target, play: true),
                  icon: const Icon(Icons.play_arrow_rounded),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pagePart(PagePart part) {
    final block = _book.blocks[part.block];
    final key = (part.block, part.start);
    return ReadingSelection(
      key: ValueKey(key),
      onChanged: (range) {
        if (range == null) {
          _fragments.remove(key);
        } else {
          _fragments[key] = TextRange(
            start: part.start + range.start,
            end: part.start + range.end,
          );
        }
        final pieces = _fragments.entries
            .where((e) => e.key.$1 == part.block)
            .map((e) => e.value);
        if (pieces.isEmpty) {
          _selections.remove(block.id);
        } else {
          _selections[block.id] = TextRange(
            start: pieces.map((r) => r.start).reduce(math.min),
            end: pieces.map((r) => r.end).reduce(math.max),
          );
        }
      },
      child: _buildBlock(block, part: part),
    );
  }

  late final _jacket = widget.selectedItem ?? ShelfItem(local: _book);
  late final Future<Uint8List?> _art = _loadArt();

  Future<Uint8List?> _loadArt() async {
    try {
      final picked = widget.selectedItem?.details.cover;
      if (picked != null) return picked;
      final image = _book.blocks.map((b) => b.image).nonNulls.firstOrNull;
      final file = _book.isRemote
          ? await widget.selectedItem?.artwork
          : image == null
          ? null
          : File(_book.resolve(image));
      if (file == null || !await file.exists()) return null;
      return await prepareCover(file.openRead());
    } catch (_) {
      return null;
    }
  }

  bool _started = false;
  void _record(int position) {
    if (!_started &&
        _playing &&
        !_loading &&
        !_closing &&
        !_trackComplete &&
        _origin == null) {
      _started = true;
      widget.onStarted?.call();
    }
    final log = widget.listening;
    if (log == null) return;
    final elapsed = _meter.sample(
      clockMs: _clockSource.elapsedMilliseconds,
      positionMs: position,
      rate: _speed,
      playing: _playing && !_loading && !_trackComplete && !_closing,
    );
    if (elapsed > 0) {
      final now = DateTime.now();
      log.add(_listeningKey, elapsed, now);
      if (!_silent && _follow && _textVisible) {
        log.addReading(_listeningKey, elapsed, now, along: true);
        _along += elapsed;
      }
    }
  }

  void _onSeek() {
    if (_silent) return;
    if (_acceptEvents) _pausedAtMs = null;
    _meter.reset();
    // System scrub events may arrive while paused. Save after the position
    // stream has applied the new timestamp.
    if (!_acceptEvents || _disposed || _closing) return;
    unawaited(
      Future<void>.delayed(Duration.zero, () {
        if (mounted && _acceptEvents && !_closing) unawaited(_saveProgress());
      }),
    );
  }

  Future<void> _showListening() async {
    if (widget.listening != null) {
      await showListening(
        context,
        widget.listening!,
        widget.shelf,
        current: _jacket,
      );
    }
  }

  final ItemScrollController _scrollController = ItemScrollController();
  final ItemPositionsListener _positions = ItemPositionsListener.create();
  final GlobalKey _activeTextKey = GlobalKey();
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  late final _index = ChapterIndex(_book);
  Map<String, int> get _blockIndices => _index.blocks;
  final _selections = <String, TextRange>{};
  late final _navigation = ReadingNavigation(_book);
  final Map<int, int> _durations = {};
  List<ReaderChapter> get _chapters => _index.entries;
  late List<ChapterSpan?> _spans;
  _SeekRange? _dragRange;
  Future<void> _audioQueue = Future<void>.value();
  Future<void> _saveQueue = Future<void>.value();
  Timer? _saveTimer, _handoffTimer;
  int? _pausedAtMs;
  int _lastCheck = 0;
  bool get _mini => widget.session?.collapsed == true;
  PlayerSnapshot get _snapshot {
    final current = _sounding;
    return (
      chapter: _error != null
          ? 'Open reader to check audio'
          : current == null
          ? _book.tracks[_track].titleAt(_positionMs)
          : _chapters[current].title,
      position: _absolute ?? _positionMs,
      duration: _timeline.totalMs ?? _durationMs,
      playing: _playing,
      available: !_loading && !_closing && _ready,
    );
  }

  bool get _idle =>
      !_silent &&
      mounted &&
      !_disposed &&
      !_closing &&
      !_playing &&
      !_hidden &&
      _ready &&
      !_loading &&
      !_remoteTransportFailed &&
      _origin == null &&
      _repeat == null &&
      _dragMs == null &&
      _lastSaved != null;
  void _checkHandoff() {
    if (_silent) {
      unawaited(_checkText());
      return;
    }
    if (widget.handoff != null &&
        _idle &&
        _clockSource.elapsedMilliseconds - _lastCheck >= 1000) {
      unawaited(_runAudio(_receiveHandoff));
    }
  }

  Future<void> _receiveHandoff() async {
    final sync = widget.handoff;
    if (sync == null || !_idle) return;
    await _saveQueue;
    if (!_idle) return;
    final local = _lastSaved!;
    bool idle() =>
        _idle &&
        _track == local.track &&
        _positionMs == local.positionMs &&
        identical(_lastSaved, local);
    _lastCheck = _clockSource.elapsedMilliseconds;
    final next = await sync.handoff(local, idle);
    if (next == null || !mounted || _disposed) return;
    _previous = _here;
    if (_sleepTarget != null) _clearSleep();
    widget.selectedItem?.lastDevice = sync.lastDevice;
    widget.selectedItem?.savedAt = sync.savedAt;
    if (next.track == _track) {
      await _seekWithinTrack(next.positionMs);
    } else {
      await _loadTrack(next.track, positionMs: next.positionMs);
    }
    if (!mounted || _closing) return;
    setState(() => _follow = true);
    _followCue(jump: true);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 3),
        content: Text(
          'Picked up from ${sync.lastDevice ?? "your library"} · ${miniTime(_absolute ?? _positionMs)}',
        ),
      ),
    );
  }

  Timer? _controlsTimer;
  Timer? _fullscreenHintTimer;
  final FocusNode _toolbarFocus = FocusNode(debugLabel: 'Reader toolbar');
  final FocusNode _playbackFocus = FocusNode(debugLabel: 'Reader playback');
  final Set<int> _controlPointers = {};
  Future<void> _displayQueue = Future<void>.value();
  bool _fullscreen = false;
  bool _fullscreenChanging = false;
  bool _displayNeedsRestore = false;
  bool _controlsVisible = true;
  bool _fullscreenHint = false;
  bool _accessibleNavigation = false;
  bool _hasSelection = false;
  int _controlHolds = 0;
  int? _pagePointer;
  Offset? _pagePointerOrigin;
  Duration? _pagePointerTime;
  Size? _viewportSize;
  String? _fullscreenError;
  int _track = 0;
  int _positionMs = 0;
  int? _dragMs;
  int _loadedTrack = -1;
  double _speed = 1;
  bool _playing = false;
  bool _loading = false;
  bool _acceptEvents = false;
  bool _trackComplete = false;
  bool _ready = false;
  bool _follow = true;
  int? _browsingChapter;
  bool _closing = false;
  bool _allowPop = false;
  bool _disposed = false;
  int _scrollRequest = 0;
  BookCue? _cue;
  late final _narrationHighlight = NarrationHighlight(_book, _blockIndices);
  int _displayMs(int ms) =>
      _preferences.timing.visualPosition(ms, _speed, _book.id);
  BookCue? _visualCueAt(int ms) => _durationMs > 0 && ms >= _durationMs
      ? null
      : _narrationHighlight.at(
          _track,
          _displayMs(ms),
          _preferences.highlightRange,
          hold: _preferences.holdPassage,
        );
  bool _underlined(BookCue? cue, int ms) =>
      _preferences.dual && cue != null && _displayMs(ms) < cue.endMs;
  bool get _still =>
      _preferences.motion == FollowMotion.still ||
      MediaQuery.disableAnimationsOf(context) ||
      MediaQuery.accessibleNavigationOf(context);
  ScrollPosition? _gliding;
  double? _glideTarget;
  String? _error;
  bool _remoteTransportFailed = false;
  ReadingProgress? _lastSaved;
  late ReaderPreferences _preferences;
  late BookTimeline _timeline;

  ReaderBook get _book => widget.book;
  String get _displayTitle => widget.selectedItem?.title ?? _book.title;
  String get _displayAuthor => widget.selectedItem?.author ?? _book.author;
  bool get _hasAudio => _book.tracks.isNotEmpty;
  int get _durationMs =>
      !_hasAudio ? 0 : _durations[_track] ?? _book.tracks[_track].durationMs;

  void _rebuildTimeline() {
    _timeline = BookTimeline([
      for (var i = 0; i < _book.tracks.length; i++)
        _durations[i] ?? _book.tracks[i].durationMs,
    ]);
    _spans = _index.spans(_timeline);
  }

  bool get _controlsBusy =>
      _controlHolds > 0 ||
      _controlPointers.isNotEmpty ||
      _toolbarFocus.hasFocus ||
      _playbackFocus.hasFocus ||
      _hasSelection;

  void _scheduleControlsHide() {
    _controlsTimer?.cancel();
    if (_disposed) return;
    if (!_fullscreen ||
        !_controlsVisible ||
        _fullscreenChanging ||
        _accessibleNavigation ||
        _controlsBusy) {
      return;
    }
    _controlsTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted ||
          _disposed ||
          !_fullscreen ||
          _fullscreenChanging ||
          _accessibleNavigation ||
          _controlsBusy) {
        return;
      }
      setState(() => _controlsVisible = false);
    });
  }

  void _revealControls() {
    if (!_fullscreen || _disposed) return;
    _fullscreenHintTimer?.cancel();
    if (!_controlsVisible || _fullscreenHint) {
      setState(() {
        _controlsVisible = true;
        _fullscreenHint = false;
      });
    }
    _scheduleControlsHide();
  }

  void _holdControls() {
    if (_controlHolds == 0) _readingTick(pause: true);
    _controlHolds++;
    _controlsTimer?.cancel();
  }

  void _releaseControls() {
    if (_controlHolds > 0) _controlHolds--;
    if (_controlHolds == 0 && mounted && !_disposed) {
      _readingTick(interaction: true);
    }
    _scheduleControlsHide();
  }

  Future<void> _calibrate() async {
    if (_loading || _closing || _disposed) return;
    if (_playing) await _togglePlayback();
    if (!mounted || _playing || _disposed) return;
    await showTimingCalibration(
      context,
      widget.appearance,
      book: _book,
      track: _track,
      position: _positionMs,
    );
  }

  Future<void> _appearancePanel() => showAppearancePanel(
    context,
    widget.appearance,
    styles: widget.styles,
    calibrate: _book.cues.isEmpty ? null : _calibrate,
    bookId: _book.cues.isEmpty ? null : _book.id,
  );

  Future<void> _withControls(Future<void> Function() action) async {
    if (_disposed) return;
    _holdControls();
    try {
      await action();
    } finally {
      _releaseControls();
    }
  }

  Widget _controlRegion(FocusNode focus, Widget child) => Focus(
    focusNode: focus,
    canRequestFocus: false,
    descendantsAreFocusable: !_fullscreen || _controlsVisible,
    onFocusChange: (_) => _scheduleControlsHide(),
    child: Listener(
      onPointerDown: (event) {
        _controlPointers.add(event.pointer);
        _controlsTimer?.cancel();
      },
      onPointerUp: (event) {
        _controlPointers.remove(event.pointer);
        _scheduleControlsHide();
      },
      onPointerCancel: (event) {
        _controlPointers.remove(event.pointer);
        _scheduleControlsHide();
      },
      child: child,
    ),
  );

  bool _handleReaderKey(KeyEvent event) {
    if (_disposed ||
        _mini ||
        event is! KeyDownEvent ||
        !(ModalRoute.of(context)?.isCurrent ?? false)) {
      return false;
    }
    if (_listeningMode &&
        _book.format.text &&
        (event.logicalKey == LogicalKeyboardKey.escape ||
            event.logicalKey == LogicalKeyboardKey.f11)) {
      _listen(false);
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.f11) {
      if (!_fullscreenChanging) unawaited(_setFullscreen(!_fullscreen));
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape &&
        (_fullscreen || _fullscreenChanging)) {
      unawaited(_back());
      return true;
    }
    final keyboard = HardwareKeyboard.instance;
    if (_book.format.text &&
        keyboard.isControlPressed &&
        event.logicalKey == LogicalKeyboardKey.keyF) {
      if (_listeningMode) _listen(false);
      unawaited(_withControls(_showSearch));
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape &&
        !_searchFocus.hasFocus &&
        (_origin != null || _focusMode)) {
      unawaited(_back());
      return true;
    }
    if (keyboard.isAltPressed &&
        event.logicalKey == LogicalKeyboardKey.arrowLeft &&
        (_previous != null || _origin != null)) {
      unawaited(_returnToPlace());
      return true;
    }
    if (_closing ||
        _loading ||
        _hasSelection ||
        _controlsBusy ||
        FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<EditableText>() !=
            null ||
        FocusManager.instance.primaryFocus?.context?.widget is EditableText ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return false;
    }
    final key = event.logicalKey;
    if (_paged && !_listeningMode && !keyboard.isControlPressed) {
      final rtl = Directionality.of(context) == TextDirection.rtl;
      final turn = switch (key) {
        LogicalKeyboardKey.pageDown => 1,
        LogicalKeyboardKey.pageUp => -1,
        LogicalKeyboardKey.arrowLeft => rtl ? 1 : -1,
        LogicalKeyboardKey.arrowRight => rtl ? -1 : 1,
        LogicalKeyboardKey.space when _silent =>
          keyboard.isShiftPressed ? -1 : 1,
        _ => 0,
      };
      if (turn != 0) {
        _pages.currentState?.turn(turn);
        return true;
      }
    }
    if (key == LogicalKeyboardKey.space &&
        !_silent &&
        _hasAudio &&
        !keyboard.isControlPressed) {
      unawaited(_togglePlayback());
    } else if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      final forward = key == LogicalKeyboardKey.arrowRight;
      if (keyboard.isControlPressed) {
        unawaited(_goChapter(_currentChapter + (forward ? 1 : -1)));
      } else if (_hasAudio && !_silent) {
        unawaited(_skip(forward ? 15000 : -15000));
      } else {
        return false;
      }
    } else {
      return false;
    }
    _revealControls();
    return true;
  }

  Future<void> _setFullscreen(bool enabled) async {
    if (_disposed || _closing) return;
    if (_fullscreenChanging) {
      await _displayQueue;
      if (_disposed || !mounted) return;
      return _setFullscreen(enabled);
    }
    if (_fullscreen == enabled && (enabled || !_displayNeedsRestore)) return;
    _controlsTimer?.cancel();
    setState(() => _fullscreenChanging = true);
    _displayQueue = _changeFullscreen(enabled);
    await _displayQueue;
  }

  Future<void> _changeFullscreen(bool enabled) async {
    try {
      if (enabled) _displayNeedsRestore = true;
      await ReaderDisplay.setFullscreen(enabled);
      _displayNeedsRestore = enabled;
      if (_disposed || !mounted) return;
      _fullscreenHintTimer?.cancel();
      if (enabled) {
        _toolbarFocus.unfocus();
        _playbackFocus.unfocus();
      }
      setState(() {
        _fullscreen = enabled;
        _controlsVisible = !enabled || _accessibleNavigation;
        _fullscreenHint = enabled && !_accessibleNavigation;
        _fullscreenError = null;
      });
      if (_fullscreenHint) {
        _fullscreenHintTimer = Timer(const Duration(seconds: 3), () {
          if (mounted && !_disposed) {
            setState(() => _fullscreenHint = false);
          }
        });
      }
    } catch (error) {
      if (_disposed || !mounted) {
        debugPrint('Restoring reader display: $error');
        return;
      }
      setState(() {
        _fullscreenError =
            '${enabled ? 'Entering' : 'Leaving'} fullscreen: $error';
        _controlsVisible = true;
      });
    } finally {
      if (mounted && !_disposed) {
        setState(() => _fullscreenChanging = false);
        _scheduleControlsHide();
      }
    }
  }

  Future<void> _back() async {
    if (_listeningMode && _book.format.text) {
      _listen(false);
      return;
    }
    if (_fullscreenChanging) {
      await _displayQueue;
      if (_disposed || !mounted) return;
      if (_fullscreen) await _setFullscreen(false);
      return;
    }
    if (_fullscreen) {
      await _setFullscreen(false);
      return;
    }
    if (_origin != null) {
      await _returnToPlace();
      return;
    }
    if (_focusMode) {
      setState(() => _focusMode = false);
      return;
    }
    if (!_silent && widget.session != null && !_mini && !_closing) {
      FocusScope.of(context).unfocus();
      unawaited(_saveProgress());
      _scrollRequest++;
      widget.session!.showShelf(_snapshot);
      setState(() {});
      return;
    }
    await _close();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final accessible =
        MediaQuery.of(context).accessibleNavigation || _preferences.pinControls;
    if (accessible && !_accessibleNavigation && _fullscreen) {
      _controlsVisible = true;
      _fullscreenHint = false;
      _fullscreenHintTimer?.cancel();
    }
    _accessibleNavigation = accessible;
    _scheduleControlsHide();
  }

  void _appearanceChanged() {
    final next = widget.appearance.value;
    if (next.pinControls != _preferences.pinControls) {
      _accessibleNavigation =
          MediaQuery.of(context).accessibleNavigation || next.pinControls;
      if (_accessibleNavigation) {
        _revealControls();
      } else {
        _scheduleControlsHide();
      }
    }
    final visualChanged =
        next.highlightRange != _preferences.highlightRange ||
        next.holdPassage != _preferences.holdPassage ||
        next.timing.forBook(_book.id) != _preferences.timing.forBook(_book.id);
    final reposition =
        visualChanged ||
        next.followBand != _preferences.followBand ||
        next.motion != _preferences.motion;
    final layoutChanged =
        next.font != _preferences.font ||
        next.fontSize != _preferences.fontSize ||
        next.wordSpacing != _preferences.wordSpacing ||
        next.strongText != _preferences.strongText ||
        next.justify != _preferences.justify ||
        next.margin != _preferences.margin ||
        next.paragraphGap != _preferences.paragraphGap ||
        next.letterSpacing != _preferences.letterSpacing ||
        next.lineSpacing != _preferences.lineSpacing ||
        next.readingWidth != _preferences.readingWidth ||
        next.boldHighlight != _preferences.boldHighlight ||
        (next.highlightRange != _preferences.highlightRange &&
            next.boldHighlight);
    setState(() {
      if (next.timelineMode != _preferences.timelineMode) {
        _dragMs = null;
        _dragRange = null;
      }
      _preferences = next;
      if (visualChanged && _hasAudio && !_remoteTransportFailed) {
        _cue = _visualCueAt(_positionMs);
        if (_follow) _cursor = _locations.forCue(_cue) ?? _cursor;
      }
    });
    if ((layoutChanged || reposition) && _follow) _followCue(jump: true);
    if (layoutChanged && !_follow && !_paged) _restoreText(_anchor);
  }

  @override
  void didUpdateWidget(covariant ReaderScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.passages != widget.passages) {
      oldWidget.passages?.removeListener(_passagesChanged);
      widget.passages?.addListener(_passagesChanged);
    }
    if (oldWidget.appearance != widget.appearance) {
      oldWidget.appearance.removeListener(_appearanceChanged);
      widget.appearance.addListener(_appearanceChanged);
      _appearanceChanged();
    }
  }

  Future<void> _updatePreferences(ReaderPreferences preferences) async {
    try {
      await widget.appearance.update(preferences);
    } catch (error) {
      _reportError('Saving appearance', error);
    }
  }

  @override
  void initState() {
    super.initState();
    widget.passages?.addListener(_passagesChanged);
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_handleReaderKey);
    _preferences = widget.appearance.value;
    widget.appearance.addListener(_appearanceChanged);
    final session = widget.session;
    if (session != null) {
      session.checkPosition = _checkHandoff;
      session.visit = (jump) => unawaited(_openLibraryResult(jump));
      session.toggle = () => unawaited(_togglePlayback());
      session.skip = (delta) => unawaited(_skip(delta, system: true));
      session.close = ({switchTo}) => unawaited(_close(switchTo: switchTo));
      session.restore = () {
        if (!mounted) return;
        setState(() {});
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _followCue(jump: true);
        });
        _checkHandoff();
      };
    }
    if (widget.handoff != null && _hasAudio || widget.checkText != null) {
      _handoffTimer = Timer.periodic(
        const Duration(seconds: 15),
        (_) => _checkHandoff(),
      );
    }
    _rebuildTimeline();
    _track = _hasAudio
        ? widget.progress.track.clamp(0, _book.tracks.length - 1)
        : 0;
    _positionMs = math.max(0, widget.progress.positionMs);
    _speed = widget.progress.speed.isFinite
        ? widget.progress.speed.clamp(0.5, 3.0)
        : 1.0;
    _cue = _hasAudio ? _visualCueAt(_positionMs) : null;
    final initial = widget.initialMode ?? _preferences.readerMode;
    _silent =
        !_hasAudio ||
        (!widget.autoplay &&
            _book.blocks.isNotEmpty &&
            initial == ReaderMode.read);
    _listeningMode =
        _hasAudio && (initial == ReaderMode.listen || _book.blocks.isEmpty);
    _follow = !_silent;
    final saved = widget.initialTextPlace;
    _cursor = _locations.forCue(_cue) ?? _locations.at(0);
    _savedText = saved == null
        ? null
        : _locations.at(saved.block, saved.offset);
    _text = _savedText ?? _cursor;
    if (widget.initialJump == null &&
        _silent &&
        _savedText == null &&
        _book.blocks.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _silent && !_closing) _recordText(_text);
      });
    }
    _pausedAtMs = widget.progress.pausedAtMs;
    unawaited(
      widget.listening?.load().then((_) {
        if (!mounted || _disposed) return;
        final log = widget.listening!;
        final wpm = log.activity(key: _listeningKey).wpm ?? log.activity().wpm;
        if (wpm != null) setState(() => _wpm = wpm);
      }),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _disposed) return;
      _rememberMode();
      _readingTick(interaction: true);
      _pageBegan = _reading.session;
    });
    if (Platform.isAndroid) unawaited(_art);
    _player.onSystemSeek = _onSeek;
    _player.onSystemPlay = (play) {
      if (!_silent && mounted && !_loading && !_closing && _playing != play) {
        unawaited(_togglePlayback());
      }
    };
    _subscriptions.addAll([
      _player.skips.listen((delta) {
        if (!_silent && mounted && !_closing && _ready && !_loading) {
          unawaited(_skip(delta, system: true));
        }
      }),
      _player.onPositionChanged.listen((position) {
        if (_silent ||
            !_acceptEvents ||
            _remoteTransportFailed ||
            _trackComplete ||
            !mounted) {
          return;
        }
        _record(position.inMilliseconds);
        if (_reachedBoundary(_track, position.inMilliseconds)) {
          _acceptEvents = false;
          unawaited(
            _runAudio(() async {
              try {
                await _finishSleep(atBoundary: true);
              } finally {
                if (_ready && mounted && !_remoteTransportFailed) {
                  _acceptEvents = true;
                }
              }
            }),
          );
          return;
        }
        final loop = _repeat;
        if (loop != null && loop.reached(_track, position.inMilliseconds)) {
          _acceptEvents = false;
          unawaited(_restartLoop(loop));
          return;
        }
        _setPosition(position.inMilliseconds);
      }, onError: (Object error) => _reportError('Audio position', error)),
      _player.onDurationChanged.listen((duration) {
        if (!_acceptEvents ||
            _remoteTransportFailed ||
            !mounted ||
            duration.inMilliseconds <= 0) {
          return;
        }
        if (_durations[_track] == duration.inMilliseconds) return;
        setState(() {
          _durations[_track] = duration.inMilliseconds;
          _rebuildTimeline();
        });
      }, onError: (Object error) => _reportError('Audio duration', error)),
      _player.onPlayerStateChanged.listen((state) {
        if (!_acceptEvents || _remoteTransportFailed || !mounted) return;
        if (_silent) {
          if (state == PlayerState.playing) unawaited(_runAudio(_player.pause));
          return;
        }
        final wasPlaying = _playing;
        setState(() {
          _playing = state == PlayerState.playing;
          // Media keys can restart playback without using the reader's Play button.
          if (_playing) _trackComplete = false;
        });
        unawaited(_player.publish(_playing));
        if (wasPlaying != _playing) {
          _meter.reset();
          if (!_playing) {
            if (state == PlayerState.paused &&
                _origin == null &&
                _repeat == null) {
              _pausedAtMs = DateTime.now().millisecondsSinceEpoch;
            }
            unawaited(_saveProgress());
          } else {
            // A native media controller can start playback directly.
            final target = _resumeTarget();
            final track = _track;
            _pausedAtMs = null;
            if (target != _positionMs) {
              unawaited(
                _runAudio(() async {
                  if (_playing &&
                      _track == track &&
                      !_closing &&
                      _origin == null &&
                      _repeat == null) {
                    await _seekWithinTrack(target);
                  }
                }),
              );
            }
            _record(_positionMs);
          }
        }
      }, onError: (Object error) => _reportError('Audio playback', error)),
      _player.onPlayerComplete.listen((_) {
        if (_silent || !_acceptEvents || _remoteTransportFailed || !mounted) {
          return;
        }
        if (_durationMs > 0) _record(_durationMs);
        _meter.reset();
        final completedTrack = _track;
        final allowNext = !_timerSet && _origin == null && _repeat == null;
        unawaited(
          _runAudio(() async {
            if (!mounted ||
                _remoteTransportFailed ||
                _track != completedTrack) {
              return;
            }
            if (_reachedBoundary(_track + 1, 0)) {
              await _finishSleep(atBoundary: true);
              return;
            }
            final loop = _repeat;
            if (loop != null && loop.reached(_track + 1, 0)) {
              _acceptEvents = false;
              unawaited(_restartLoop(loop));
              return;
            }
            if (_track + 1 < _book.tracks.length) {
              await _loadTrack(_track + 1, play: true);
            } else {
              setState(() {
                _playing = false;
                // Native decoders may report zero after their completion event.
                // Keep the finished clock until an explicit seek or replay.
                _pausedAtMs = null;
                _trackComplete = true;
              });
              unawaited(_player.publish(false));
              if (_durationMs > 0) _setPosition(_durationMs);
              await _saveProgress();
              if (_started &&
                  !_closing &&
                  _origin == null &&
                  _repeat == null &&
                  _lastSaved?.positionMs == _positionMs) {
                _started = false;
                unawaited(_finishBook(allowNext));
              }
            }
          }),
        );
      }, onError: (Object error) => _reportError('Audio completion', error)),
    ]);
    final mediaErrors = _book.mediaErrors;
    if (mediaErrors != null) {
      _subscriptions.add(mediaErrors.listen(_remoteMediaFailed));
    }
    _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _readingTick();
      if (_silent) unawaited(widget.listening?.flush());
      if (_playing) unawaited(_saveProgress());
    });
    if (_hasAudio && !_silent) {
      unawaited(
        _runAudio(() async {
          await _loadTrack(
            _track,
            positionMs: _positionMs,
            pausedAtMs: widget.progress.pausedAtMs,
            play: widget.autoplay,
          );
        }),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _closing) return;
      final jump = widget.initialJump;
      if (jump == null) {
        _followCue(jump: true);
      } else {
        unawaited(_openLibraryResult(jump));
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _readingTick(interaction: _foreground);
    if (!_foreground) unawaited(widget.listening?.flush());
    _hidden =
        state == AppLifecycleState.paused || state == AppLifecycleState.hidden;
    unawaited(_player.setBackground(_hidden).catchError((Object _) {}));
    if (state == AppLifecycleState.resumed) {
      _checkHandoff();
      if (_sleepBy case final deadline?) {
        if (!deadline.isAfter(DateTime.now())) _expire(deadline);
      }
      _followCue(jump: true);
    }
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      unawaited(_runAudio(_saveProgress));
    }
  }

  Future<void> _runAudio(Future<void> Function() action) {
    final next = _audioQueue.then((_) async {
      if (_disposed) return;
      try {
        await action();
      } catch (error) {
        _acceptEvents = false;
        _ready = false;
        try {
          await _player.pause();
        } catch (_) {
          // Preserve the original native failure, rather than the cleanup error.
        }
        if (mounted) {
          setState(() {
            _loading = false;
            _playing = false;
          });
        }
        _reportError('Audio playback', error);
      }
    });
    _audioQueue = next;
    return next;
  }

  Future<void> _loadTrack(
    int index, {
    int positionMs = 0,
    int? pausedAtMs,
    bool play = false,
  }) async {
    if (!_hasAudio || !mounted) return;
    _pausedAtMs = pausedAtMs;
    if (_origin == null && _reachedBoundary(index, positionMs)) _clearSleep();
    _remoteTransportFailed = false;
    _meter.reset();
    _acceptEvents = false;
    _trackComplete = false;
    setState(() {
      _loading = true;
      _ready = false;
      _playing = false;
      _track = index;
      _positionMs = math.max(0, positionMs);
      _dragMs = null;
      _dragRange = null;
      _error = null;
      _cue = _visualCueAt(_positionMs);
      if (_follow) _cursor = _locations.forCue(_cue) ?? _cursor;
    });
    if (!_audioInitialized) {
      await _player.initialize();
      _audioInitialized = true;
    }
    final path = _book.tracks[index].path;
    final remote = _book.mediaUris[path];
    await _player.load(
      remote == null ? _book.resolve(path) : path,
      remote,
      _displayTitle,
      _book.tracks[index].title,
      author: _displayAuthor,
      cover: Platform.isAndroid
          ? await _art.timeout(
              const Duration(milliseconds: 800),
              onTimeout: () => null,
            )
          : null,
    );
    if (_hidden) await _player.setBackground(true);
    if (_remoteTransportFailed) throw StateError('Remote stream interrupted.');
    await _player.setPlaybackRate(_speed);
    final duration = await _player.getDuration();
    if (_disposed) return;
    if (duration != null &&
        duration.inMilliseconds > 0 &&
        _durations[index] != duration.inMilliseconds) {
      _durations[index] = duration.inMilliseconds;
      _rebuildTimeline();
    }
    final target = _durationMs > 0
        ? positionMs.clamp(0, _durationMs)
        : math.max(0, positionMs);
    await _player.seek(Duration(milliseconds: target));
    if (_disposed) return;
    if (_remoteTransportFailed) throw StateError('Remote stream interrupted.');
    _loadedTrack = index;
    _acceptEvents = true;
    _setPosition(target);
    if (play) await _player.resume();
    if (!mounted) return;
    if (_remoteTransportFailed) throw StateError('Remote stream interrupted.');
    setState(() {
      _ready = true;
      _loading = false;
      _playing = play;
    });
    unawaited(_player.publish(play));
    _followCue(jump: true);
    await _saveProgress();
  }

  void _setPosition(int positionMs) {
    if (!mounted || _remoteTransportFailed) return;
    final position = _durationMs > 0
        ? positionMs.clamp(0, _durationMs)
        : math.max(0, positionMs);
    final cue = _visualCueAt(position);
    final changedCue = !identical(cue, _cue);
    // The player reports positions every frame. Keep precise save/seek times,
    // repaint immediately on word changes, and throttle the timeline otherwise.
    final accentChanged =
        _underlined(cue, position) != _underlined(_cue, _positionMs);
    if (!accentChanged &&
        !changedCue &&
        position ~/ 200 == _positionMs ~/ 200) {
      _positionMs = position;
      return;
    }
    setState(() {
      _positionMs = position;
      _cue = cue;
      if (_follow) _cursor = _locations.forCue(cue) ?? _cursor;
    });
    if (changedCue && !_hidden && !_listeningMode) _followCue();
  }

  Future<void> _saveProgress() {
    if (_silent) return _saveQueue;
    unawaited(widget.listening?.flush());
    final place = _savedPlace;
    final progress = ReadingProgress(
      pausedAtMs: _pausedAtMs,
      track: place.track,
      positionMs: place.positionMs,
      speed: _speed,
    );
    final next = _saveQueue.then((_) async {
      final last = _lastSaved;
      if (last != null &&
          last.track == progress.track &&
          last.positionMs == progress.positionMs &&
          last.pausedAtMs == progress.pausedAtMs &&
          last.speed == progress.speed) {
        return;
      }
      try {
        await widget.onProgress(progress);
        _lastSaved = progress;
      } catch (error) {
        _reportError('Saving reading progress', error);
      }
    });
    _saveQueue = next;
    return next;
  }

  void _remoteMediaFailed(String message) {
    if (_disposed || !mounted || _closing || _remoteTransportFailed) return;
    _remoteTransportFailed = true;
    _acceptEvents = false;
    _ready = false;
    setState(() {
      _playing = false;
      _loading = false;
      _cue = null;
      _error = message;
    });
    unawaited(
      _runAudio(() async {
        _acceptEvents = false;
        _ready = false;
        try {
          await _player.pause();
        } finally {
          await _saveProgress();
        }
      }),
    );
  }

  void _reportError(String action, Object error) {
    final remoteAudio = _book.isRemote && action.startsWith('Audio');
    final message = remoteAudio
        ? '$action: The remote audio stream is unavailable. Check the server and network, then retry Play. Your last position is retained.'
        : '$action: $error';
    if (remoteAudio && !_remoteTransportFailed) {
      _remoteMediaFailed(message);
      return;
    }
    if (mounted && !_disposed) {
      setState(() => _error = message);
    } else {
      debugPrint(message);
    }
  }

  int _resumeTarget() {
    final paused = _pausedAtMs;
    if (paused == null ||
        !_preferences.smartResume ||
        _origin != null ||
        _repeat != null ||
        _trackComplete) {
      return _positionMs;
    }
    final cue = _navigation.step(_track, _positionMs, forward: false);
    final target = resumePosition(
      positionMs: _positionMs,
      pause: Duration(
        milliseconds: DateTime.now().millisecondsSinceEpoch - paused,
      ),
      sentenceMs: cue?.track == _track ? cue?.startMs : null,
      chapterStartMs:
          (_span?.start ?? 0) - ((_absolute ?? _positionMs) - _positionMs),
    );
    return target;
  }

  Future<void> _togglePlayback() => _runAudio(() async {
    if (!_ready || _loadedTrack != _track) {
      await _loadTrack(_track, positionMs: _positionMs, play: true);
      return;
    }
    if (_playing) {
      await _player.pause();
      if (_origin == null && _repeat == null) {
        _pausedAtMs = DateTime.now().millisecondsSinceEpoch;
      }
      if (mounted) setState(() => _playing = false);
      await _saveProgress();
    } else {
      if (_clockSource.elapsedMilliseconds - _lastCheck >= 3000) {
        await _receiveHandoff();
      }
      if (!mounted || _closing) return;
      if (_trackComplete || (_durationMs > 0 && _positionMs >= _durationMs)) {
        await _seekWithinTrack(0);
      } else {
        final target = _resumeTarget();
        if (target != _positionMs) await _seekWithinTrack(target);
      }
      _pausedAtMs = null;
      await _player.resume();
      if (mounted) setState(() => _playing = true);
    }
  });

  Future<void> _seekWithinTrack(int positionMs) async {
    _pausedAtMs = null;
    _meter.reset();
    final target = _durationMs > 0
        ? positionMs.clamp(0, _durationMs)
        : math.max(0, positionMs);
    if (_origin == null && _reachedBoundary(_track, target)) {
      setState(_clearSleep);
    }
    if (!_ready || _loadedTrack != _track) {
      await _loadTrack(_track, positionMs: target, play: _playing);
      return;
    }
    _acceptEvents = false;
    await _player.seek(Duration(milliseconds: target));
    if (_disposed) return;
    _trackComplete = false;
    _acceptEvents = true;
    _setPosition(target);
    await _saveProgress();
  }

  int? get _absolute => _timeline.positionMs(_track, _positionMs);
  int? get _sounding => _index.forAudio(_track, _positionMs);
  ChapterSpan? get _span {
    final current = _sounding;
    if (_timeline.totalMs == null) return null;
    if (current == null) {
      if (_book.format != BookFormat.audiobook) return null;
      final track = _book.tracks[_track];
      final index = track.chapterAt(_positionMs);
      if (index < 0) return null;
      final start = track.chapters[index].startMs;
      final end =
          track.chapters.elementAtOrNull(index + 1)?.startMs ?? _durationMs;
      final origin = _timeline.positionMs(_track, 0)!;
      return end <= start ? null : ChapterSpan(origin + start, origin + end);
    }
    return _spans[current];
  }

  _SeekRange get _range {
    final chapter = _span;
    if (_preferences.timelineMode == TimelineMode.chapter && chapter != null) {
      return (
        mode: TimelineMode.chapter,
        origin: chapter.start,
        duration: chapter.duration,
        track: _track,
      );
    }
    if (_preferences.timelineMode == TimelineMode.book &&
        _timeline.totalMs != null) {
      return (
        mode: TimelineMode.book,
        origin: 0,
        duration: _timeline.totalMs,
        track: _track,
      );
    }
    return (
      mode: TimelineMode.file,
      origin: 0,
      duration: _durationMs > 0 ? _durationMs : null,
      track: _track,
    );
  }

  Future<void> _jump(TimelinePosition target) async {
    if (target.track == _track) {
      await _seekWithinTrack(target.positionMs);
    } else {
      final play = _playing;
      await _saveProgress();
      await _loadTrack(target.track, positionMs: target.positionMs, play: play);
    }
  }

  Future<void> _seek(int ms, _SeekRange range) => _runAudio(() async {
    final target = range.mode == TimelineMode.file
        ? TimelinePosition(range.track, ms)
        : _timeline.seek(range.origin + ms);
    if (target != null) {
      _rememberJump();
      await _jump(target);
    }
  });

  Future<void> _skip(int deltaMs, {bool system = false}) => _runAudio(() async {
    _repeat = null;
    if ((!system && _range.mode == TimelineMode.file) || _absolute == null) {
      await _seekWithinTrack(_positionMs + deltaMs);
    } else {
      final target = _timeline.seek(_absolute! + deltaMs);
      if (target != null) await _jump(target);
    }
  });

  Future<void> _changeTrack(int track) => _runAudio(() async {
    _rememberJump();
    await _saveProgress();
    await _loadTrack(track, play: _playing);
  });

  Future<void> _goToCue(BookCue cue, {bool play = false}) =>
      _runAudio(() async {
        if (_closing || !mounted) return;
        _rememberJump();
        if (_silent) {
          _readingTick(pause: true);
          setState(() {
            _silent = false;
            _match = null;
          });
          _rememberMode();
          unawaited(
            _updatePreferences(
              _preferences.copyWith(readerMode: ReaderMode.combined),
            ),
          );
        }
        setState(() => _follow = true);
        if (!_ready || _track != cue.track) {
          await _loadTrack(
            cue.track,
            positionMs: cue.startMs,
            play: play || _playing,
          );
        } else {
          await _seekWithinTrack(cue.startMs);
          if (play && !_playing && mounted) {
            await _player.resume();
            if (mounted) setState(() => _playing = true);
          }
          _followCue(jump: true);
        }
      });

  final _searchFocus = FocusNode(debugLabel: 'Find in book');
  final _matchKey = GlobalKey();
  late final _search = SearchSession(_book);
  BookHit? _match;
  CueSpan? _previewSpan, _repeat;
  bool _focusMode = false;
  ({
    TimelinePosition audio,
    bool playing,
    bool follow,
    int block,
    double edge,
    int? chapter,
  })?
  _origin;
  TextPlace? _previewOrigin;
  TimelinePosition? _previous;
  TimelinePosition get _here => TimelinePosition(_track, _positionMs);
  TimelinePosition get _savedPlace => _origin?.audio ?? _here;

  void _rememberJump() {
    _repeat = null;
    if (_origin == null && _hasAudio && _ready) _previous = _here;
  }

  void _capturePlace() {
    if (_origin != null) return;
    final visible =
        _positions.itemPositions.value
            .where((item) => item.itemTrailingEdge > 0)
            .toList()
          ..sort((a, b) => a.index.compareTo(b.index));
    final top = visible.firstOrNull;
    _previewOrigin = _anchor;
    _origin = (
      audio: _here,
      playing: _playing,
      follow: _follow,
      block: top?.index ?? 0,
      edge: top?.itemLeadingEdge ?? 0,
      chapter: _browsingChapter,
    );
  }

  Future<void> _openLibraryResult(LibraryJump target) async {
    final hit = target.hit;
    if (!mounted || _closing) return;
    if (hit != null &&
        (hit.first < 0 ||
            hit.last >= _book.blocks.length ||
            hit.last < hit.first ||
            hit.start < 0 ||
            hit.start >= _book.blocks[hit.first].text.length ||
            hit.end > _book.blocks[hit.last].text.length)) {
      _reportError(
        'Opening passage',
        const FormatException('This edition changed. Search again.'),
      );
      return;
    }
    if (!target.play && hit != null) {
      if (!_silent) {
        await _switchMode(_preferences.copyWith(readerMode: ReaderMode.read));
      }
      if (!mounted || _closing) return;
      _match = hit;
      _browse(_locations.at(hit.first, hit.start));
      return;
    }
    if (_listeningMode) _listen(false);
    if (hit != null) {
      final span = hit.audio(_book, _navigation);
      if (span == null) {
        _reportError(
          'Opening passage',
          const FormatException('Narration is unavailable.'),
        );
        return;
      }
      await _visit((hit: hit, span: span, play: true), loop: target.loop);
    } else if (target.audio case final mark?) {
      if (_silent) {
        await _switchMode(
          _preferences.copyWith(readerMode: ReaderMode.combined),
        );
      }
      if (!mounted || _closing || mark.track >= _book.tracks.length) return;
      await _runAudio(() async {
        if (!_ready || !mounted || _closing) return;
        _capturePlace();
        if (_playing) await _player.pause();
        if (!mounted) return;
        setState(() {
          _playing = false;
          _follow = true;
          _repeat = null;
        });
        await _jump(TimelinePosition(mark.track, mark.ms));
        if (!mounted || !_ready) return;
        await _player.resume();
        if (mounted) setState(() => _playing = true);
        _followCue(jump: true);
      });
    }
  }

  Future<void> _visit(SearchChoice choice, {bool loop = false}) =>
      _runAudio(() async {
        if (!mounted || _closing) return;
        if (_silent && (!choice.play || choice.span == null)) {
          _match = choice.hit;
          _browse(_locations.at(choice.hit.first, choice.hit.start));
          return;
        }
        if (_silent) {
          _readingTick(pause: true);
          setState(() {
            _silent = false;
            _follow = true;
          });
          _rememberMode();
          unawaited(
            _updatePreferences(
              _preferences.copyWith(readerMode: ReaderMode.combined),
            ),
          );
          if (!_ready) {
            await _loadTrack(
              _track,
              positionMs: _positionMs,
              pausedAtMs: _pausedAtMs,
            );
          }
          if (!mounted) return;
        }
        _capturePlace();
        _cursor = _locations.at(choice.hit.first, choice.hit.start);
        _scrollRequest++;
        final hit = choice.hit, span = choice.span;
        setState(() {
          _match = hit;
          _previewSpan = span;
          _repeat = loop ? span : null;
          _follow = false;
          _browsingChapter = _index.forBlock(hit.first);
        });
        await _saveProgress();
        if (_ready && _playing) await _player.pause();
        if (!mounted) return;
        setState(() => _playing = false);
        if (span != null) {
          await _jump(TimelinePosition(span.first.track, span.first.startMs));
          if (!mounted) return;
          setState(() {
            _follow = true;
            _browsingChapter = null;
          });
          if (choice.play) {
            await _player.resume();
            if (!mounted) return;
            setState(() => _playing = true);
          }
        }
        if (choice.play && span != null) {
          _followCue(jump: true);
        } else {
          _followCue(jump: true, hit: hit);
        }
        _revealControls();
      });

  void _endPreview() {
    _origin = null;
    _match = null;
    _previewSpan = null;
    _repeat = null;
  }

  Future<void> _keepPreview() => _runAudio(() async {
    if (_origin == null ||
        !mounted ||
        !_ready ||
        _previewSpan == null ||
        _closing) {
      return;
    }
    _previous = _origin!.audio;
    setState(_endPreview);
    if (_reachedBoundary(_track, _positionMs)) setState(_clearSleep);
    await _saveProgress();
  });

  Future<void> _returnToPlace() => _runAudio(() async {
    final original = _origin;
    final target = original?.audio ?? _previous;
    if (target == null || !mounted || _closing) return;
    _repeat = null;
    final play = original?.playing ?? _playing;
    if (_playing && _ready) await _player.pause();
    if (!mounted) return;
    setState(() {
      _playing = false;
      _follow = false;
    });
    if (_hasAudio) {
      await _jump(target);
      if (!mounted || !_ready) return;
      if (play) await _player.resume();
    }
    if (!mounted) return;
    setState(() {
      _playing = play;
      if (original != null && _previewOrigin != null) _cursor = _previewOrigin!;
      _follow = original?.follow ?? true;
      _browsingChapter = original?.chapter;
      if (original == null) _previous = null;
      _endPreview();
    });
    if (_follow && _cue != null) {
      _followCue(jump: true);
    } else if (!_paged && original != null && _book.blocks.isNotEmpty) {
      _scrollToBlock(original.block, jump: true, alignment: original.edge);
    }
    await _saveProgress();
  });

  Future<void> _restartLoop(CueSpan span) => _runAudio(() async {
    if (!mounted || _closing) return;
    try {
      if (_repeat != span) return;
      final start = span.first;
      await _jump(TimelinePosition(start.track, start.startMs));
      if (!mounted || _repeat != span) return;
      await _player.resume();
      if (mounted) setState(() => _playing = true);
      _followCue(jump: true);
    } finally {
      if (mounted && _ready && !_remoteTransportFailed) _acceptEvents = true;
    }
  });

  void _toggleLoop() {
    final span = _previewSpan;
    if (span == null) return;
    if (_repeat != null) {
      setState(() => _repeat = null);
    } else {
      setState(() {
        _repeat = span;
        _follow = true;
      });
      unawaited(_restartLoop(span));
    }
  }

  void _repeatSelection(SelectableRegionState region) {
    final ids = _selections.keys.toList()
      ..sort((a, b) => _blockIndices[a]!.compareTo(_blockIndices[b]!));
    if (ids.isEmpty) return;
    final hit = BookHit(
      _blockIndices[ids.first]!,
      _selections[ids.first]!.start,
      _blockIndices[ids.last]!,
      _selections[ids.last]!.end,
    );
    final span = hit.audio(_book, _navigation);
    region.hideToolbar();
    region.clearSelection();
    if (span != null) {
      unawaited(_visit((hit: hit, span: span, play: true), loop: true));
    }
  }

  Widget _searchRail() => SearchPanel(
    session: _search,
    chapters: _index,
    timeline: _timeline,
    navigation: _navigation,
    focus: _searchFocus,
    rail: true,
    close: () => setState(() => _tab = _DeskTab.chapters),
    onPick: (choice) => unawaited(_visit(choice)),
  );

  Future<void> _showSearch() async {
    if (_closing) return;
    if (_hasDesk) {
      setState(() {
        _tab = _DeskTab.find;
        _hideDesk = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tab == _DeskTab.find) _searchFocus.requestFocus();
      });
      return;
    }
    final choice = await showModalBottomSheet<SearchChoice>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 620),
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: MediaQuery.sizeOf(ctx).height * .8,
            child: Builder(
              builder: (inner) => SearchPanel(
                session: _search,
                chapters: _index,
                timeline: _timeline,
                navigation: _navigation,
                focus: _searchFocus,
                rail: false,
                close: () => Navigator.of(inner).pop(),
                onPick: (result) => Navigator.of(inner).pop(result),
              ),
            ),
          ),
        ),
      ),
    );
    if (choice != null && mounted) await _visit(choice);
  }

  Widget _previewBar(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final original = _origin!.audio;
    final time = _timeline.positionMs(original.track, original.positionMs);
    final stamp = time == null
        ? 'File ${original.track + 1} · ${readerTime(original.positionMs)}'
        : readerTime(time);
    final enabled = !_closing && !_loading;
    return Material(
      color: colors.secondaryContainer,
      child: SafeArea(
        top: false,
        bottom: false,
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.15,
          child: Row(
            children: [
              const SizedBox(width: 4),
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: enabled ? _returnToPlace : null,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    icon: const Icon(Icons.undo_rounded, size: 19),
                    label: Text(
                      _hasAudio ? 'Return · $stamp' : 'Return',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
              if (MediaQuery.sizeOf(context).width >= 550) ...[
                Text(
                  'Preview',
                  style: Theme.of(context).textTheme.labelMedium
                      ?.copyWith(color: colors.onSecondaryContainer),
                ),
                const Spacer(),
              ],
              if (_previewSpan != null) ...[
                IconButton(
                  tooltip: _repeat == null
                      ? 'Repeat passage'
                      : 'Stop repeating',
                  onPressed: enabled ? _toggleLoop : null,
                  icon: Icon(
                    _repeat == null
                        ? Icons.repeat_rounded
                        : Icons.repeat_one_on_rounded,
                  ),
                ),
                TextButton(
                  onPressed: enabled && _ready ? _keepPreview : null,
                  child: const Text('Keep here'),
                ),
              ] else
                Text(
                  _match == null ? 'Bookmark' : 'Text only',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
  }

  void _passagesChanged() {
    if (mounted && !_closing) setState(() {});
  }

  Future<void> _saveSelection(List<Passage> marks, bool note) async {
    final store = widget.passages;
    if (store == null || marks.isEmpty) return;
    try {
      if (note) {
        final text = await editPassageNote(context, '');
        if (!mounted || text == null) return;
        marks[0] = marks.first.withNote(text);
      }
      if (!mounted) return;
      final color = note ? PassageInk.jade : await chooseInk(context);
      if (color == null || !mounted) return;
      await store.saveSelection(marks, color: color);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Cannot save this selection. Try a shorter passage.'),
          ),
        );
      }
    }
  }

  Passage? get _pageMark =>
      _silent ? widget.passages?.page(_anchor.block, _anchor.offset) : null;
  Passage get _currentMark =>
      _pageMark ?? Passage(track: _track, ms: _positionMs);

  Future<void> _quickBookmark() async {
    final store = widget.passages;
    if (store == null || _closing) return;
    final page = _pageMark;
    final mark = page ?? _currentMark;
    if ((_silent && page == null) || store.bookmarkAt(mark) != null) {
      await _showPassages();
      return;
    }
    try {
      await store.save(mark, ebook: page != null);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              page != null ? 'Ebook bookmark saved' : 'Audio bookmark saved',
            ),
            action: SnackBarAction(
              label: 'View',
              onPressed: () {
                if (mounted && !_closing) unawaited(_showPassages());
              },
            ),
          ),
        );
    } catch (e) {
      if (mounted) _reportError('Saving bookmark', e);
    }
  }

  Future<void> _showPassages() async {
    final store = widget.passages;
    if (store == null) return;
    if (_hasDesk) {
      setState(() {
        _hideDesk = false;
        _tab = _DeskTab.saved;
      });
      return;
    }
    final selected = await showModalBottomSheet<Passage>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 620),
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: PassagePanel(
          store: store,
          location: _currentMark,
          ebook: _pageMark != null,
          chapters: _index,
        ),
      ),
    );
    if (selected == null || !mounted) return;
    await _visitPassage(selected);
  }

  Future<void> _visitPassage(Passage selected) async {
    final block = selected.block;
    if (block != null &&
        widget.passages?.isBookmark(selected) == true &&
        !_silent) {
      await _switchMode(_preferences.copyWith(readerMode: ReaderMode.read));
      if (!mounted || !_silent) return;
    }
    if (block != null) {
      final cue = _navigation.selected(block, selected.start, selected.end);
      if (_silent || _paged && cue == null) {
        final index = _blockIndices[block];
        if (index != null) _browse(_locations.at(index, selected.start));
        return;
      }
      if (cue != null) {
        await _goToCue(cue);
        return;
      }
      _pauseFollow();
      final n = _blockIndices[block]!;
      setState(() => _browsingChapter = _index.forBlock(n));
      _scrollToBlock(n, jump: true);
    } else if (_hasAudio) {
      if (_silent) {
        await _switchMode(
          _preferences.copyWith(readerMode: ReaderMode.combined),
        );
      }
      if (!mounted) return;
      _rememberJump();
      setState(() => _follow = true);
      await _runAudio(
        () => _jump(TimelinePosition(selected.track, selected.ms)),
      );
      _followCue(jump: true);
    }
  }

  void _saveSelectedText(SelectableRegionState region, bool note) {
    final ranges = _selections.entries.toList()
      ..sort((a, b) => _blockIndices[a.key]!.compareTo(_blockIndices[b.key]!));
    final values = <Passage>[];
    for (final e in ranges) {
      final start = e.value.start, end = e.value.end;
      if (start < 0 ||
          end <= start ||
          end > _book.blocks[_blockIndices[e.key]!].text.length) {
        continue;
      }
      final cue = _navigation.selected(e.key, start, end);
      values.add(
        Passage(
          track: cue?.track ?? _track,
          ms: cue?.startMs ?? _positionMs,
          block: e.key,
          start: start,
          end: end,
        ),
      );
    }
    region.hideToolbar();
    region.clearSelection();
    unawaited(_withControls(() => _saveSelection(values, note)));
  }

  Widget _selectionMenu(BuildContext context, SelectableRegionState region) {
    // Resolve the selection in the laid-out paragraph, not by searching for
    // the selected words. This also handles repeated dialogue and rich text.
    var firstBlock = _book.blocks.length;
    BookCue? selected;
    for (final entry in _selections.entries) {
      final index = _blockIndices[entry.key]!;
      if (index < firstBlock) {
        firstBlock = index;
        selected = _navigation.selected(
          entry.key,
          entry.value.start,
          entry.value.end,
        );
      }
    }
    final cue = selected;
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: region.contextMenuAnchors,
      buttonItems: [
        if (_hasAudio && firstBlock < _book.blocks.length && !_loading)
          ContextMenuButtonItem(
            label: cue == null ? 'No aligned audio' : 'Listen from here',
            onPressed: () {
              region.hideToolbar();
              if (cue == null) {
                ScaffoldMessenger.of(this.context).showSnackBar(
                  const SnackBar(
                    content: Text('No audio timing for this selection.'),
                  ),
                );
                return;
              }
              region.clearSelection();
              unawaited(_goToCue(cue, play: true));
            },
          ),
        if (cue != null && !_loading)
          ContextMenuButtonItem(
            label: 'Repeat selection',
            onPressed: () => _repeatSelection(region),
          ),
        if (widget.passages != null && firstBlock < _book.blocks.length) ...[
          ContextMenuButtonItem(
            label: 'Highlight',
            onPressed: () => _saveSelectedText(region, false),
          ),
          ContextMenuButtonItem(
            label: 'Add note',
            onPressed: () => _saveSelectedText(region, true),
          ),
        ],
        ...region.contextMenuButtonItems,
      ],
    );
  }

  Widget _sentenceButton(bool forward) {
    final target = _navigation.step(_track, _positionMs, forward: forward);
    return IconButton(
      tooltip: forward ? 'Next sentence' : 'Previous sentence',
      onPressed: _loading || _closing || target == null
          ? null
          : () => _goToCue(target),
      icon: Icon(
        forward
            ? Icons.keyboard_double_arrow_right
            : Icons.keyboard_double_arrow_left,
      ),
    );
  }

  Timer? _sleepTimer, _countdown;
  DateTime? _sleepBy;
  TimelinePosition? _sleepTarget;
  bool _sleepRecording = false;
  bool get _timerSet => _sleepBy != null || _sleepTarget != null;
  String get _timerLabel {
    if (_sleepTarget != null) {
      return _sleepRecording ? 'End of recording' : 'End of chapter';
    }
    return _sleepBy == null ? 'Sleep timer' : '${sleepClock(_sleepBy!)} left';
  }

  void _clearSleep() {
    _sleepTimer?.cancel();
    _countdown?.cancel();
    _sleepTimer = null;
    _countdown = null;
    _sleepTarget = null;
    _sleepRecording = false;
    if (_sleepBy != null && !_disposed) {
      unawaited(_player.setTimer(null).catchError((Object _) {}));
    }
    _sleepBy = null;
  }

  void _expire(DateTime deadline) {
    if (!mounted || _closing || deadline != _sleepBy) return;
    unawaited(
      _runAudio(() async {
        if (deadline == _sleepBy) await _finishSleep();
      }),
    );
  }

  void _scheduleSleep(Duration wait) {
    final deadline = DateTime.now().add(wait);
    _sleepBy = deadline;
    _sleepTimer = Timer(wait, () => _expire(deadline));
    _countdown = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && !_hidden && !_playing) setState(() {});
    });
    unawaited(_player.setTimer(wait).catchError((Object _) {}));
  }

  bool _reachedBoundary(int track, int ms) {
    final end = _sleepTarget;
    return _origin == null &&
        end != null &&
        (track > end.track || (track == end.track && ms >= end.positionMs));
  }

  Future<void> _finishSleep({bool atBoundary = false}) async {
    if (!_timerSet || !mounted || _closing) return;
    _repeat = null;
    final origin = _origin;
    if (origin != null) {
      _origin = (
        audio: origin.audio,
        playing: false,
        follow: origin.follow,
        block: origin.block,
        edge: origin.edge,
        chapter: origin.chapter,
      );
    }
    final recording = _sleepRecording;
    final end = atBoundary ? _sleepTarget : null;
    setState(_clearSleep);
    if (_ready) await _player.pause();
    if (!mounted) return;
    setState(() => _playing = false);
    unawaited(_player.publish(false));
    if (end != null) {
      await _jump(end);
    } else {
      await _saveProgress();
    }
    if (!mounted) return;
    _revealControls();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          atBoundary
              ? recording
                    ? 'Paused at the end of the recording.'
                    : 'Paused at the end of the chapter.'
              : 'Sleep timer finished.',
        ),
      ),
    );
  }

  Future<void> _showSleep() async {
    final selected = await showModalBottomSheet<SleepRequest>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 500),
      builder: (_) => SleepPanel(
        deadline: _sleepBy,
        boundary: _sleepTarget == null ? null : _timerLabel,
        chapter: _span != null && _origin == null,
        recording: _hasAudio && _durationMs > 0 && _origin == null,
      ),
    );
    if (!mounted || selected == null) return;
    final remaining = _sleepBy?.difference(DateTime.now());
    setState(() {
      _clearSleep();
      switch (selected.choice) {
        case SleepChoice.cancel:
          break;
        case SleepChoice.chapter:
          if (_span != null) _sleepTarget = _timeline.seek(_span!.end);
        case SleepChoice.recording:
          _sleepRecording = true;
          _sleepTarget = _track + 1 < _book.tracks.length
              ? TimelinePosition(_track + 1, 0)
              : TimelinePosition(_track, _durationMs);
        case SleepChoice.extend:
          if (remaining != null && remaining > Duration.zero) {
            _scheduleSleep(remaining + Duration(minutes: selected.minutes));
          }
        case SleepChoice.minutes:
          _scheduleSleep(Duration(minutes: selected.minutes));
      }
    });
  }

  Future<void> _showSpeed() async {
    var draft = (_speed * 100).round().clamp(50, 300);
    final rate = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, change) => SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Playback speed',
                  style: _sheetTitle,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton.outlined(
                      tooltip: 'Slower',
                      onPressed: draft <= 50
                          ? null
                          : () => change(
                              () => draft = (draft - 5).clamp(50, 300),
                            ),
                      icon: const Icon(Icons.remove),
                    ),
                    SizedBox(
                      width: 134,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${_speedLabel(draft / 100)}×',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.headlineLarge
                              ?.copyWith(
                                fontFamily: 'ReaderSerif',
                                fontWeight: FontWeight.bold,
                              ),
                        ),
                      ),
                    ),
                    IconButton.outlined(
                      tooltip: 'Faster',
                      onPressed: draft >= 300
                          ? null
                          : () => change(
                              () => draft = (draft + 5).clamp(50, 300),
                            ),
                      icon: const Icon(Icons.add),
                    ),
                  ],
                ),
                Slider(
                  min: 50,
                  max: 300,
                  divisions: 50,
                  value: draft.toDouble(),
                  onChanged: (v) => change(() => draft = v.round()),
                  semanticFormatterCallback: (v) =>
                      '${_speedLabel(v / 100)} times',
                ),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 7,
                  runSpacing: 5,
                  children: [
                    for (final preset in [
                      75,
                      100,
                      125,
                      150,
                      175,
                      200,
                      250,
                      300,
                    ])
                      ChoiceChip(
                        showCheckmark: false,
                        selected: draft == preset,
                        label: Text('${_speedLabel(preset / 100)}×'),
                        onSelected: (_) => change(() => draft = preset),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: () => Navigator.pop(context, draft),
                  child: const Text('Apply speed'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (mounted && rate != null) await _changeSpeed(rate / 100);
  }

  Future<void> _changeSpeed(double speed) => _runAudio(() async {
    if (_ready) await _player.setPlaybackRate(speed);
    if (!mounted) return;
    setState(() {
      _speed = speed;
      _cue = _visualCueAt(_positionMs);
      if (_follow) _cursor = _locations.forCue(_cue) ?? _cursor;
    });
    if (_follow && !_listeningMode) _followCue();
    await _saveProgress();
  });

  Future<void> _finishBook(bool allowNext) async {
    final next = await widget.onFinished?.call();
    if (!mounted ||
        _disposed ||
        _closing ||
        !_trackComplete ||
        _playing ||
        next == null) {
      return;
    }
    void advance() {
      if (mounted && !_closing && _trackComplete && !_playing) {
        unawaited(_close(switchTo: next));
      }
    }

    if (allowNext &&
        !_timerSet &&
        _preferences.autoplayNext &&
        !_hidden &&
        ModalRoute.of(context)?.isCurrent == true) {
      unawaited(_close(switchTo: next, autoplay: true));
      return;
    }
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text('Up Next · ${next.title}'),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(label: 'Open', onPressed: advance),
      ),
    );
  }

  Future<void> _close({ShelfItem? switchTo, bool autoplay = false}) async {
    if (_closing) return;
    if (_displayNeedsRestore) {
      await _setFullscreen(false);
      if (_disposed || !mounted || _displayNeedsRestore) return;
    }
    _captureScroll();
    _readingTick(pause: true);
    setState(() => _closing = true);
    if (_silent &&
        !_finishingText &&
        switchTo == null &&
        widget.listening?.summaries == true &&
        _reading.session >= 60000) {
      await _sessionDetails(summary: true);
      if (!mounted) return;
    }
    await _runAudio(() async {
      if (_playing && _origin == null && _repeat == null) {
        _pausedAtMs = DateTime.now().millisecondsSinceEpoch;
      }
      if (_ready) await _player.pause();
      if (mounted) setState(() => _playing = false);
    });
    await _saveProgress();
    await _textQueue;
    await widget.listening?.flush();
    try {
      await widget.appearance.flush();
    } catch (error) {
      _reportError('Saving appearance', error);
      if (mounted) setState(() => _closing = false);
      return;
    }
    if (!mounted) return;
    final saved = _lastSaved;
    if (!_silent &&
        (saved == null ||
            saved.track != _savedPlace.track ||
            saved.positionMs != _savedPlace.positionMs ||
            saved.speed != _speed)) {
      // Keep the error visible and permit another exit attempt if storage failed.
      setState(() => _closing = false);
      return;
    }
    if (switchTo != null) {
      if (autoplay) {
        widget.onAdvance?.call(switchTo);
      } else {
        widget.switchBook?.call(switchTo);
      }
    }
    if (widget.session != null) {
      widget.session!.finish();
      return;
    }
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  void _pauseFollow() {
    if (!_follow) return;
    _scrollRequest++;
    setState(() => _follow = false);
  }

  void _followCue({bool jump = false, BookHit? hit, int retries = 3}) {
    if (_paged || _silent) return;
    if (!mounted || _mini || (hit == null && (!_follow || _cue == null))) {
      return;
    }
    final cue = _cue;
    final block = hit?.first ?? _blockIndices[cue!.blockId];
    if (block == null) return;
    final request = ++_scrollRequest;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          request != _scrollRequest ||
          (hit == null
              ? (!_follow || !identical(_cue, cue))
              : !identical(_match, hit))) {
        return;
      }
      final textContext =
          (hit == null ? _activeTextKey : _matchKey).currentContext;
      final paragraph = readerParagraph(textContext?.findRenderObject());
      if (textContext == null || paragraph == null || !paragraph.attached) {
        // Materialize a distant virtualized block before revealing a word in it.
        _scrollToBlock(block, jump: true);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              retries > 0 &&
              (hit == null
                  ? (_follow && identical(_cue, cue))
                  : identical(_match, hit))) {
            _followCue(jump: jump, hit: hit, retries: retries - 1);
          }
        });
        return;
      }
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(
          baseOffset: hit?.start ?? cue!.start,
          extentOffset: hit == null
              ? cue!.end
              : hit.first == hit.last
              ? hit.end
              : _book.blocks[block].text.length,
        ),
      );
      if (boxes.isEmpty) return;
      final viewport = RenderAbstractViewport.of(paragraph);
      final scrollable = Scrollable.maybeOf(textContext);
      if (viewport is! RenderBox || scrollable == null) return;
      final word = boxes.first.toRect();
      final top = paragraph.localToGlobal(word.topLeft, ancestor: viewport).dy;
      final bottom = top + word.height;
      final height = (viewport as RenderBox).size.height;
      final anchor = hit == null ? _preferences.followBand.anchor : .3;
      // Leave room to read ahead. Move by a few lines at once, without
      // restarting the animation on every short word on the same line.
      final window = followWindow(height, word.height, anchor);
      final position = scrollable.position;
      if (!jump && top >= window.top && bottom <= window.bottom) return;
      final target = viewport
          .getOffsetToReveal(paragraph, anchor, rect: word)
          .offset
          .clamp(position.minScrollExtent, position.maxScrollExtent);
      if (!jump &&
          _gliding == position &&
          _glideTarget != null &&
          (_glideTarget! - target).abs() < word.height * .75) {
        return;
      }
      if (jump || _still || (target - position.pixels).abs() > height) {
        _gliding = null;
        if ((target - position.pixels).abs() > .5 ||
            position.isScrollingNotifier.value) {
          position.jumpTo(target);
        }
      } else if ((target - position.pixels).abs() > .5) {
        _gliding = position;
        _glideTarget = target;
        unawaited(
          position
              .animateTo(
                target,
                duration: Duration(
                  milliseconds:
                      (_preferences.motion.milliseconds / math.max(1, _speed))
                          .round(),
                ),
                curve: Curves.easeInOutSine,
              )
              .whenComplete(() {
                if (_gliding == position && _glideTarget == target) {
                  _gliding = null;
                }
              }),
        );
      }
    });
    // A paused seek may request a second layout to reveal a virtualized block.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _scrollToBlock(int block, {bool jump = false, double alignment = .12}) {
    final request = ++_scrollRequest;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          request != _scrollRequest ||
          !_scrollController.isAttached) {
        return;
      }
      final visible = _positions.itemPositions.value.where(
        (p) => p.index == block,
      );
      if (!jump &&
          visible.any(
            (p) => p.itemLeadingEdge >= 0.04 && p.itemTrailingEdge <= 0.92,
          )) {
        return;
      }
      if (jump) {
        _scrollController.jumpTo(index: block, alignment: alignment);
      } else {
        unawaited(
          _scrollController.scrollTo(
            index: block,
            alignment: 0.12,
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  int get _currentChapter {
    if (_silent || _paged) return _anchor.chapter;
    if (_follow && _sounding != null) return _sounding!;
    if (!_follow && _browsingChapter != null) return _browsingChapter!;
    int? block;
    // Use the paragraph near the top of the page while browsing or in a gap.
    for (final item in _positions.itemPositions.value) {
      if (item.itemTrailingEdge > .16 &&
          (block == null || item.index < block)) {
        block = item.index;
      }
    }
    return _index.forBlock(block ?? 0);
  }

  Widget _navigationSheet({
    required Widget heading,
    required int count,
    required int current,
    required IndexedWidgetBuilder itemBuilder,
  }) => SafeArea(
    top: false,
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .66,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            child: heading,
          ),
          Flexible(
            child: count <= 5
                ? ListView.builder(
                    shrinkWrap: true,
                    itemCount: count,
                    itemBuilder: itemBuilder,
                    padding: const EdgeInsets.only(bottom: 14),
                  )
                : ScrollablePositionedList.builder(
                    initialScrollIndex: math.max(0, current - 1),
                    itemCount: count,
                    itemBuilder: itemBuilder,
                  ),
          ),
        ],
      ),
    ),
  );

  TextStyle? get _sheetTitle =>
      Theme.of(context).textTheme.titleLarge
          ?.copyWith(fontFamily: 'ReaderSerif', fontWeight: FontWeight.bold);

  Future<void> _goChapter(int index) async {
    if (_closing || _loading || index < 0 || index >= _chapters.length) return;
    final chapter = _chapters[index];
    final cue = chapter.first;
    if (_silent || _paged && cue == null) {
      _browse(_locations.at(chapter.block));
      return;
    }
    if (cue == null) {
      _pauseFollow();
      setState(() => _browsingChapter = index);
      _scrollToBlock(chapter.block, jump: true);
    } else {
      await _goToCue(cue);
    }
  }

  Widget _contents({
    required bool rail,
    required ValueChanged<int> select,
    VoidCallback? tracks,
  }) {
    return ValueListenableBuilder(
      valueListenable: _positions.itemPositions,
      builder: (context, _, child) => ChapterDirectory(
        index: _index,
        spans: _spans,
        current: _currentChapter,
        absolute: _absolute,
        speed: _speed,
        rail: rail,
        select: select,
        tracks: tracks,
      ),
    );
  }

  Future<void> _showChapters() async {
    if (_chapters.isEmpty) return;
    final choice = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 610),
      builder: (context) {
        final bottom = MediaQuery.viewInsetsOf(context).bottom;
        return Padding(
          padding: EdgeInsets.only(bottom: bottom),
          child: SafeArea(
            top: false,
            child: SizedBox(
              height: math.min(650, MediaQuery.sizeOf(context).height * .75),
              child: _contents(
                rail: false,
                select: (n) => Navigator.pop(context, n),
                tracks: _hasAudio && !_silent
                    ? () => Navigator.pop(context, -1)
                    : null,
              ),
            ),
          ),
        );
      },
    );
    if (choice == null || !mounted) return;
    if (choice < 0) {
      await _showTracks();
    } else {
      await _goChapter(choice);
    }
  }

  Future<void> _showTracks() async {
    if (!_hasAudio || _silent) return;
    final entries = <({int track, int ms, String name, int duration})>[];
    int current = 0;
    var embedded = false;
    for (final (i, track) in _book.tracks.indexed) {
      final duration = _durations[i] ?? track.durationMs;
      final parts = track.chapters;
      if (parts.isEmpty || parts.first.startMs > 0) {
        if (i == _track) current = entries.length;
        entries.add((
          track: i,
          ms: 0,
          name: track.title,
          duration: parts.firstOrNull?.startMs ?? duration,
        ));
      }
      for (final (j, part) in parts.indexed) {
        embedded = true;
        if (i == _track && part.startMs <= _positionMs) {
          current = entries.length;
        }
        entries.add((
          track: i,
          ms: part.startMs,
          name: part.title,
          duration:
              (parts.elementAtOrNull(j + 1)?.startMs ?? duration) -
              part.startMs,
        ));
      }
    }
    final selected = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => _navigationSheet(
        heading: Row(
          children: [
            IconButton(
              tooltip: embedded ? 'Previous chapter' : 'Previous track',
              onPressed: current > 0
                  ? () => Navigator.pop(context, current - 1)
                  : null,
              icon: const Icon(Icons.skip_previous_rounded),
            ),
            Expanded(
              child: Column(
                children: [
                  Text(
                    embedded ? 'Audio chapters' : 'Audio tracks',
                    style: _sheetTitle,
                  ),
                  Text(
                    '${current + 1} of ${entries.length}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: embedded ? 'Next chapter' : 'Next track',
              onPressed: current + 1 < entries.length
                  ? () => Navigator.pop(context, current + 1)
                  : null,
              icon: const Icon(Icons.skip_next_rounded),
            ),
          ],
        ),
        count: entries.length,
        current: current,
        itemBuilder: (context, index) => ListTile(
          selected: index == current,
          selectedTileColor: Theme.of(context).colorScheme.primaryContainer,
          leading: Text('${index + 1}'),
          title: Text(entries[index].name),
          subtitle: Text(
            embedded
                ? 'Start ${_time(entries[index].ms)}  ·  ${_time(entries[index].duration)} long'
                : _time(entries[index].duration),
          ),
          trailing: index == current ? const Icon(Icons.graphic_eq) : null,
          onTap: () => Navigator.pop(context, index),
        ),
      ),
    );
    if (selected == null || !mounted) return;
    if (embedded) {
      final entry = entries[selected];
      await _runAudio(() async {
        _rememberJump();
        await _jump(TimelinePosition(entry.track, entry.ms));
      });
    } else if (selected != current) {
      await _changeTrack(selected);
    }
  }

  Future<void> _showAlignment() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Ebook alignment'),
      scrollable: true,
      content: Text(
        [
          if (_book.alignment['mappedAudioFraction'] case final num fraction)
            'Fast · ${_book.cues.length} word cues. ${(fraction * 100).toStringAsFixed(1)}% of the audio was mapped.'
          else
            '${_book.alignment['matchedWords'] ?? _book.cues.length} of '
                '${_book.alignment['recognizedWords'] ?? 'unknown'} recognized words have ebook timing.',
          if (_book.alignment['hybridAdded'] case final int count)
            'Hybrid · $count additional timings from Fast. Precision timings are unchanged.',
          'Coverage measures how much could be matched. Unmatched passages remain readable without highlights.',
          ...(_book.alignment['warnings'] is List
              ? (_book.alignment['warnings'] as List).whereType<String>()
              : <String>[]),
        ].join('\n\n'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    ),
  );

  @override
  void dispose() {
    _disposed = true;
    widget.passages?.removeListener(_passagesChanged);
    _acceptEvents = false;
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_handleReaderKey);
    widget.appearance.removeListener(_appearanceChanged);
    _saveTimer?.cancel();
    _handoffTimer?.cancel();
    unawaited(widget.listening?.flush());
    _player.onSystemSeek = null;
    _player.onSystemPlay = null;
    _clearSleep();
    _controlsTimer?.cancel();
    _fullscreenHintTimer?.cancel();
    _searchFocus.dispose();
    _toolbarFocus.dispose();
    _playbackFocus.dispose();
    if (_displayNeedsRestore || _fullscreenChanging) {
      // An entry already in flight must finish before restoring the display.
      unawaited(
        _displayQueue
            .then((_) => ReaderDisplay.setFullscreen(false))
            .catchError((Object error) {
              debugPrint('Restoring reader display on disposal: $error');
            }),
      );
    }
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_saveProgress());
    // Finish any native operation already in flight before disposing its player.
    unawaited(
      _audioQueue.then((_) => _player.dispose()).catchError((Object error) {
        debugPrint('Disposing audio player: $error');
      }),
    );
    super.dispose();
  }

  _DeskTab _tab = _DeskTab.chapters;
  bool _hideDesk = false;
  bool get _hasDesk =>
      widget.switchBook != null &&
      !_fullscreen &&
      !_focusMode &&
      useReadingDesk(context);

  Widget _desk(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final width = (MediaQuery.sizeOf(context).width * .29).clamp(240.0, 340.0);
    final tabs = [
      (_DeskTab.chapters, 'Chapters', Icons.format_list_numbered_rounded),
      (_DeskTab.find, 'Find', Icons.search_rounded),
      if (widget.passages != null)
        (_DeskTab.saved, 'Saved', Icons.bookmarks_outlined),
      (_DeskTab.books, 'Books', Icons.auto_stories_outlined),
    ];
    return Material(
      color: colors.surfaceContainerLow,
      child: SizedBox(
        width: width,
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 12, 8, 10),
                child: Row(
                  children: [
                    for (final (tab, name, icon) in tabs)
                      Expanded(
                        child: Semantics(
                          selected: _tab == tab,
                          button: true,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(14),
                            onTap: () {
                              if (tab == _DeskTab.find) {
                                _showSearch();
                              } else {
                                setState(() => _tab = tab);
                              }
                            },
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 150),
                              padding: const EdgeInsets.symmetric(
                                vertical: 8,
                                horizontal: 2,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(14),
                                color: _tab == tab
                                    ? colors.secondaryContainer
                                    : Colors.transparent,
                              ),
                              child: Column(
                                children: [
                                  Icon(
                                    icon,
                                    size: 21,
                                    color: _tab == tab
                                        ? colors.primary
                                        : colors.onSurfaceVariant,
                                  ),
                                  const SizedBox(height: 4),
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      name,
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelMedium
                                          ?.copyWith(
                                            fontWeight: _tab == tab
                                                ? FontWeight.bold
                                                : FontWeight.normal,
                                            color: _tab == tab
                                                ? colors.primary
                                                : colors.onSurfaceVariant,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: switch (_tab) {
                  _DeskTab.find => _searchRail(),
                  _DeskTab.saved when widget.passages != null => PassagePanel(
                    store: widget.passages!,
                    location: _currentMark,
                    ebook: _pageMark != null,
                    chapters: _index,
                    navigate: _visitPassage,
                  ),
                  _DeskTab.books => DeskRail(
                    books: widget.shelf,
                    selected: widget.selectedItem ?? ShelfItem(local: _book),
                    onSelect: (book) {
                      if (!_closing) unawaited(_close(switchTo: book));
                    },
                  ),
                  _ => _contents(rail: true, select: _goChapter),
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _listen(bool enabled) {
    if (!_book.format.text || !_hasAudio) return;
    _searchFocus.unfocus();
    if (_silent) {
      unawaited(
        _switchMode(_preferences.copyWith(readerMode: ReaderMode.listen)),
      );
      return;
    }
    setState(() => _listeningMode = enabled);
    _rememberMode();
    if (_preferences.readerMode == ReaderMode.listen && !enabled) {
      unawaited(
        _updatePreferences(
          _preferences.copyWith(readerMode: ReaderMode.combined),
        ),
      );
    }
    if (!enabled && _follow) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _followCue(jump: true);
      });
    }
  }

  Widget _nowListening(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 760;
    final range = _dragRange ?? _range;
    final shown =
        _dragMs ??
        (range.mode == TimelineMode.file
            ? _positionMs
            : (_absolute ?? 0) - range.origin);
    final enabled = !_loading && !_closing;
    final current = _sounding;
    final chapter = current == null
        ? _book.tracks[_track].titleAt(_positionMs)
        : _chapters[current].title;
    final lead = SizedBox(
      width: wide ? 230 : (size.height * .27).clamp(100.0, 205.0),
      child: FittedBox(child: ShelfCover(book: _jacket)),
    );
    final controls = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _displayTitle,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: 'ReaderSerif',
            fontSize: wide ? 31 : 25,
            height: 1.13,
            fontWeight: FontWeight.bold,
          ),
        ),
        if (_displayAuthor.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              _displayAuthor,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        if (_jacket.details.narrator.isNotEmpty)
          Text(
            'Read by ${_jacket.details.narrator}',
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
        const SizedBox(height: 18),
        TextButton.icon(
          onPressed: () =>
              _withControls(_book.format.text ? _showChapters : _showTracks),
          icon: const Icon(Icons.toc_rounded, size: 20),
          label: Text(
            chapter,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          ),
        ),
        _timelineBar(range, shown, enabled && range.duration != null),
        const SizedBox(height: 18),
        _transport(enabled, size.width < 340, true),
        const SizedBox(height: 16),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _speedButton(enabled),
            FilledButton.tonalIcon(
              onPressed: () => _withControls(_showSleep),
              icon: const Icon(Icons.bedtime_outlined, size: 18),
              label: Text(_timerLabel),
            ),
            IconButton(
              onPressed: () => _withControls(_showTracks),
              tooltip: 'Audio tracks',
              icon: const Icon(Icons.queue_music_rounded),
            ),
          ],
        ),
        if (_visibleError != null) _buildError(context),
      ],
    );
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: _book.format.text ? 'Return to reader' : 'Back to library',
          onPressed: () => _back(),
          icon: const Icon(Icons.keyboard_arrow_down_rounded),
        ),
        title: const Text('Now listening'),
        actions: [
          if (_book.format.text) _modeButton(),
          if (widget.listening != null)
            IconButton(
              onPressed: _showListening,
              tooltip: 'Listening statistics',
              icon: const Icon(Icons.bar_chart_rounded),
            ),
          if (widget.passages != null)
            IconButton(
              onPressed: _quickBookmark,
              tooltip: 'Bookmark audio',
              icon: const Icon(Icons.bookmark_add_outlined),
            ),
          if (widget.passages != null)
            IconButton(
              onPressed: () => _withControls(_showPassages),
              tooltip: 'Saved passages',
              icon: const Icon(Icons.bookmark_border_rounded),
            ),
        ],
      ),
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              colors.surface,
              Color.alphaBlend(
                colors.primary.withValues(alpha: .095),
                colors.surface,
              ),
            ],
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, c) => SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: math.max(0, c.maxHeight - 40),
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: wide ? 860 : 470),
                    child: wide
                        ? Row(
                            children: [
                              lead,
                              const SizedBox(width: 48),
                              Expanded(child: controls),
                            ],
                          )
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              lead,
                              const SizedBox(height: 26),
                              controls,
                            ],
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _compactPlayer(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            IconButton(
              tooltip: 'Exit focus mode',
              onPressed: () => setState(() => _focusMode = false),
              icon: const Icon(Icons.unfold_more_rounded),
            ),
            Expanded(
              child: Text(
                _chapters.isEmpty
                    ? _displayTitle
                    : _chapters[_currentChapter].title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall
                    ?.copyWith(fontFamily: 'ReaderSerif'),
              ),
            ),
            IconButton(
              tooltip: 'Find in book',
              onPressed: () => _withControls(_showSearch),
              icon: const Icon(Icons.search_rounded),
            ),
            if (_hasAudio) ...[
              _skipButton(false, !_loading && !_closing),
              IconButton.filled(
                tooltip: _playing ? 'Pause' : 'Play',
                onPressed: _loading || _closing ? null : _togglePlayback,
                icon: Icon(
                  _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                ),
              ),
              _skipButton(true, !_loading && !_closing),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_mini) {
      final snapshot = _snapshot;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _mini && !_closing) {
          widget.session!.state.value = snapshot;
        }
      });
    }
    final showDesk = _hasDesk && !_hideDesk;
    return PopScope<void>(
      canPop: _mini || (_allowPop && !_fullscreen && !_fullscreenChanging),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_mini) unawaited(_back());
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_book.format.text)
            Offstage(
              offstage: _listeningMode,
              child: ExcludeFocus(
                excluding: _listeningMode,
                child: Row(
                  children: [
                    if (showDesk) _desk(context),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) => MediaQuery(
                          data: MediaQuery.of(context)
                              .copyWith(size: constraints.biggest),
                          child: Scaffold(
                            appBar: _fullscreen || _focusMode
                                ? null
                                : _buildToolbar(context),
                            body: Stack(
                              fit: StackFit.expand,
                              children: [
                                Column(
                                  children: [
                                    if (!_fullscreen && _origin != null)
                                      _previewBar(context),
                                    if (!_fullscreen &&
                                        _silent &&
                                        _offer != null)
                                      TextHandoff(
                                        plan: _offer!,
                                        onChoose: _answerText,
                                      ),
                                    if (!_fullscreen && _visibleError != null)
                                      _buildError(context),
                                    Expanded(
                                      key: const ValueKey('reader-page'),
                                      child: Stack(
                                        fit: StackFit.expand,
                                        children: [
                                          _buildPage(context),
                                          for (final top in [true, false])
                                            Align(
                                              alignment: top
                                                  ? Alignment.topCenter
                                                  : Alignment.bottomCenter,
                                              child: IgnorePointer(
                                                child: Container(
                                                  height: 14,
                                                  decoration: BoxDecoration(
                                                    gradient: LinearGradient(
                                                      begin: top
                                                          ? Alignment.topCenter
                                                          : Alignment
                                                                .bottomCenter,
                                                      end: top
                                                          ? Alignment
                                                                .bottomCenter
                                                          : Alignment.topCenter,
                                                      colors: [
                                                        Theme.of(context)
                                                            .colorScheme
                                                            .surface,
                                                        Theme.of(context)
                                                            .colorScheme
                                                            .surface
                                                            .withValues(
                                                              alpha: 0,
                                                            ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    if (!_fullscreen)
                                      _controlRegion(
                                        _playbackFocus,
                                        _silent
                                            ? _readBar(context)
                                            : _focusMode
                                            ? _compactPlayer(context)
                                            : _buildControls(context),
                                      ),
                                  ],
                                ),
                                if (_fullscreen)
                                  _buildFullscreenOverlay(context),
                                if (_fullscreen && _fullscreenHint)
                                  Positioned.fill(
                                    child: IgnorePointer(
                                      child: Align(
                                        alignment: Alignment.bottomCenter,
                                        child: Padding(
                                          padding: const EdgeInsets.all(24),
                                          child: Semantics(
                                            liveRegion: true,
                                            child: Material(
                                              elevation: 6,
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .inverseSurface,
                                              child: Padding(
                                                padding: const EdgeInsets.all(
                                                  16,
                                                ),
                                                child: Text(
                                                  Platform.isAndroid
                                                      ? 'Tap the page to reveal controls.\n'
                                                            'Press Back to leave fullscreen.'
                                                      : 'Click the page to reveal controls.\n'
                                                            'Press Esc or F11 to leave fullscreen.',
                                                  textAlign: TextAlign.center,
                                                  style: TextStyle(
                                                    color: Theme.of(context)
                                                        .colorScheme
                                                        .onInverseSurface,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (_listeningMode) _nowListening(context),
        ],
      ),
    );
  }

  PreferredSizeWidget _buildToolbar(BuildContext context) => PreferredSize(
    preferredSize: Size.fromHeight(
      Theme.of(context).appBarTheme.toolbarHeight ?? kToolbarHeight,
    ),
    child: _controlRegion(
      _toolbarFocus,
      AppBar(
        primary: !_fullscreen,
        leading: IconButton(
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          onPressed: _back,
          icon: Icon(
            _silent || widget.session == null
                ? Icons.arrow_back_rounded
                : Icons.keyboard_arrow_down_rounded,
          ),
        ),
        titleSpacing: 0,
        shape: Border(
          bottom: BorderSide(
            color: Theme.of(context).colorScheme.outlineVariant,
            width: 0.6,
          ),
        ),
        title: InkWell(
          onTap: _silent
              ? () => _withControls(_showChapters)
              : _hasAudio && !_loading
              ? () => _withControls(_showTracks)
              : null,
          child: SizedBox(
            width: double.infinity,
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.25,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _displayTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'ReaderSerif',
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      height: 1.3,
                    ),
                  ),
                  if (_displayAuthor.isNotEmpty)
                    Text(
                      _displayAuthor,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          _modeButton(),
          if (_hasAudio &&
              !_silent &&
              _origin == null &&
              MediaQuery.sizeOf(context).width >= 600)
            IconButton(
              tooltip: 'Now listening',
              icon: const Icon(Icons.headphones_rounded),
              onPressed: () => _listen(true),
            ),
          if (!_hasDesk || _hideDesk)
            IconButton(
              tooltip: 'Find in book',
              onPressed: () => _withControls(_showSearch),
              icon: const Icon(Icons.search_rounded),
            ),
          if (widget.passages != null &&
              MediaQuery.sizeOf(context).width >= 340)
            IconButton(
              tooltip: _silent ? 'Bookmark this page' : 'Bookmark audio',
              onPressed: _quickBookmark,
              icon: Icon(
                widget.passages!.bookmarkAt(_currentMark) != null
                    ? Icons.bookmark_rounded
                    : Icons.bookmark_add_outlined,
              ),
            ),
          if (widget.passages != null &&
              MediaQuery.sizeOf(context).width >= 360)
            IconButton(
              tooltip: 'Saved passages',
              onPressed: () => _withControls(_showPassages),
              icon: const Icon(Icons.bookmarks_outlined),
            ),
          if (_hasDesk)
            IconButton(
              tooltip: _hideDesk ? 'Show sidebar' : 'Hide sidebar',
              icon: Icon(
                _hideDesk
                    ? Icons.view_sidebar_outlined
                    : Icons.menu_open_rounded,
              ),
              onPressed: () => setState(() => _hideDesk = !_hideDesk),
            ),
          if (!_silent && MediaQuery.sizeOf(context).width >= 440)
            if (widget.syncStatus case final status?)
              ValueListenableBuilder<SyncState>(
                valueListenable: status,
                builder: (context, state, _) {
                  final (icon, message) = switch (state) {
                    SyncState.synced => (
                      Icons.cloud_done_outlined,
                      'Reading position synced',
                    ),
                    SyncState.offline => (
                      Icons.cloud_off_outlined,
                      'Saved on this device. Sync will retry.',
                    ),
                    SyncState.conflict => (
                      Icons.sync_problem_outlined,
                      'Two places saved. Reopen to choose.',
                    ),
                    _ => (
                      Icons.cloud_sync_outlined,
                      'Syncing reading position',
                    ),
                  };
                  return IconButton(
                    tooltip: message,
                    icon: Icon(icon, size: 20),
                    onPressed: () =>
                        ScaffoldMessenger.of(context)
                            .showSnackBar(SnackBar(content: Text(message))),
                  );
                },
              ),
          if (MediaQuery.sizeOf(context).width >= 455)
            IconButton(
              tooltip: _fullscreen ? 'Exit fullscreen' : 'Fullscreen',
              onPressed: _fullscreenChanging || _closing
                  ? null
                  : () => _setFullscreen(!_fullscreen),
              icon: Icon(
                _fullscreen
                    ? Icons.fullscreen_exit_rounded
                    : Icons.fullscreen_rounded,
              ),
            ),
          if (widget.passages == null ||
              MediaQuery.sizeOf(context).width >= 480)
            IconButton(
              tooltip: 'Appearance',
              onPressed: () => _withControls(_appearancePanel),
              icon: const Text(
                'Aa',
                style: TextStyle(
                  fontFamily: 'ReaderSerif',
                  fontSize: 20,
                  letterSpacing: -0.7,
                ),
              ),
            ),
          PopupMenuButton<String>(
            tooltip: 'More reader options',
            onOpened: _holdControls,
            onCanceled: _releaseControls,
            onSelected: (value) {
              _releaseControls();
              if (value == 'appearance') {
                unawaited(_withControls(_appearancePanel));
              } else if (value == 'close') {
                unawaited(_close());
              } else if (value == 'calibrate') {
                unawaited(_withControls(_calibrate));
              } else if (value == 'smart') {
                unawaited(
                  _updatePreferences(
                    _preferences.copyWith(
                      smartResume: !_preferences.smartResume,
                    ),
                  ),
                );
              } else if (value == 'listen') {
                _listen(true);
              } else if (value == 'statistics') {
                unawaited(_withControls(_showListening));
              } else if (value == 'fullscreen') {
                unawaited(_setFullscreen(!_fullscreen));
              } else if (value == 'find') {
                unawaited(_withControls(_showSearch));
              } else if (value == 'back') {
                unawaited(_returnToPlace());
              } else if (value == 'focus') {
                setState(() => _focusMode = !_focusMode);
              } else if (value == 'passages') {
                unawaited(_withControls(_showPassages));
              } else if (value == 'timer') {
                unawaited(_withControls(_showSleep));
              } else if (value == 'chapters') {
                unawaited(_withControls(_showChapters));
              } else if (value == 'previousSentence' ||
                  value == 'nextSentence') {
                final target = _navigation.step(
                  _track,
                  _positionMs,
                  forward: value == 'nextSentence',
                );
                if (target != null) unawaited(_goToCue(target));
              } else if (value == 'tracks') {
                unawaited(_withControls(_showTracks));
              } else {
                unawaited(_withControls(_showAlignment));
              }
            },
            itemBuilder: (context) => [
              if (widget.session != null)
                PopupMenuItem(
                  value: 'close',
                  child: _menuEntry(Icons.close_rounded, 'Close book'),
                ),
              if (_book.cues.isNotEmpty)
                PopupMenuItem(
                  value: 'calibrate',
                  enabled: !_loading,
                  child: _menuEntry(Icons.tune_rounded, 'Highlight timing'),
                ),
              if (_hasAudio)
                CheckedPopupMenuItem(
                  value: 'smart',
                  checked: _preferences.smartResume,
                  child: const Tooltip(
                    message:
                        'After a 30-second pause, replay up to 10 seconds.',
                    child: Text('Smart resume'),
                  ),
                ),
              PopupMenuItem(
                value: 'find',
                child: _menuEntry(Icons.search_rounded, 'Find in book'),
              ),
              if (_hasAudio && _origin == null)
                PopupMenuItem(
                  value: 'listen',
                  child: _menuEntry(Icons.headphones_rounded, 'Now listening'),
                ),
              if (widget.listening != null)
                PopupMenuItem(
                  value: 'statistics',
                  child: _menuEntry(
                    Icons.bar_chart_rounded,
                    'Listening statistics',
                  ),
                ),
              if (_origin != null || _previous != null)
                PopupMenuItem(
                  value: 'back',
                  child: _menuEntry(
                    Icons.undo_rounded,
                    'Return to previous position',
                  ),
                ),
              if (!_fullscreen)
                PopupMenuItem(
                  value: 'focus',
                  child: _menuEntry(Icons.unfold_less_rounded, 'Focus mode'),
                ),
              PopupMenuItem(
                value: 'fullscreen',
                enabled: !_fullscreenChanging && !_closing,
                child: _menuEntry(
                  _fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
                  _fullscreen ? 'Exit fullscreen' : 'Fullscreen',
                ),
              ),
              if (widget.passages != null &&
                  MediaQuery.sizeOf(context).width < 480)
                PopupMenuItem(
                  value: 'appearance',
                  child: _menuEntry(Icons.text_fields_rounded, 'Appearance'),
                ),
              if (widget.passages != null)
                PopupMenuItem(
                  value: 'passages',
                  child: _menuEntry(Icons.bookmarks_outlined, 'Saved passages'),
                ),
              PopupMenuItem(
                value: 'chapters',
                enabled: _chapters.isNotEmpty,
                child: _menuEntry(Icons.toc_rounded, 'Chapters'),
              ),
              if (_hasAudio && !_silent)
                PopupMenuItem(
                  value: 'timer',
                  child: _menuEntry(
                    Icons.bedtime_outlined,
                    _timerSet ? 'Sleep · $_timerLabel' : 'Sleep timer',
                  ),
                ),
              PopupMenuItem(
                value: 'tracks',
                enabled: _hasAudio && !_loading && !_silent,
                child: _menuEntry(Icons.queue_music_rounded, 'Audio tracks'),
              ),
              if (!_silent && _book.cues.isNotEmpty)
                for (final forward in [false, true])
                  PopupMenuItem(
                    value: forward ? 'nextSentence' : 'previousSentence',
                    enabled:
                        !_loading &&
                        _navigation.step(
                              _track,
                              _positionMs,
                              forward: forward,
                            ) !=
                            null,
                    child: _menuEntry(
                      forward
                          ? Icons.keyboard_double_arrow_right
                          : Icons.keyboard_double_arrow_left,
                      forward ? 'Next sentence' : 'Previous sentence',
                    ),
                  ),
              PopupMenuItem(
                value: 'alignment',
                child: _menuEntry(
                  Icons.info_outline_rounded,
                  'Alignment details',
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  Widget _menuEntry(IconData icon, String label) => Row(
    children: [
      Icon(icon, size: 20),
      const SizedBox(width: 14),
      Flexible(child: Text(label)),
    ],
  );

  Widget _buildFullscreenOverlay(BuildContext context) => Positioned.fill(
    child: SafeArea(
      bottom: false,
      child: Column(
        children: [
          Visibility(
            visible: _controlsVisible,
            maintainState: true,
            child: SizedBox(
              height:
                  Theme.of(context).appBarTheme.toolbarHeight ?? kToolbarHeight,
              child: _buildToolbar(context),
            ),
          ),
          if (_origin != null && _controlsVisible) _previewBar(context),
          if (_visibleError != null) _buildError(context),
          Expanded(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Visibility(
                visible: _controlsVisible,
                maintainState: true,
                child: _controlRegion(
                  _playbackFocus,
                  SingleChildScrollView(
                    child: _silent
                        ? _readBar(context)
                        : _buildControls(context),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  String? get _visibleError => _fullscreenError == null
      ? _error
      : _error == null
      ? _fullscreenError
      : '$_error\n$_fullscreenError';

  Widget _buildError(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.errorContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                _visibleError!,
                style: TextStyle(color: colors.onErrorContainer),
              ),
            ),
            if (_error != null && _hasAudio && !_loading && !_ready)
              TextButton(
                onPressed: () => _runAudio(
                  () => _loadTrack(_track, positionMs: _positionMs),
                ),
                child: const Text('Retry'),
              ),
            IconButton(
              tooltip: 'Dismiss error',
              onPressed: () => setState(() {
                _error = null;
                _fullscreenError = null;
              }),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPage(BuildContext context) => SafeArea(
    top: _fullscreen || _focusMode,
    bottom: _fullscreen,

    child: LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (_viewportSize != size) {
          _viewportSize = size;
          if (_follow) _followCue(jump: true);
          if (!_follow && !_paged) _restoreText(_anchor);
        }
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) {
            if (_silent) _readingTick(interaction: true);
            if (!_fullscreen) return;
            if (_pagePointer != null) {
              _pagePointerOrigin = null;
              return;
            }
            _pagePointer = event.pointer;
            _pagePointerOrigin = event.position;
            _pagePointerTime = event.timeStamp;
          },
          onPointerMove: (event) {
            final origin = _pagePointerOrigin;
            if (event.pointer == _pagePointer &&
                origin != null &&
                (event.position - origin).distanceSquared > 144) {
              _pagePointerOrigin = null;
            }
          },
          onPointerUp: (event) {
            if (event.pointer != _pagePointer) return;
            final origin = _pagePointerOrigin;
            final started = _pagePointerTime;
            _pagePointer = null;
            _pagePointerOrigin = null;
            _pagePointerTime = null;
            if (origin != null &&
                started != null &&
                event.timeStamp - started < const Duration(milliseconds: 450) &&
                (event.position - origin).distanceSquared <= 144) {
              final edge =
                  _paged &&
                  _preferences.pageTaps.step(
                        event.localPosition.dx,
                        size.width,
                        rtl: Directionality.of(context) == TextDirection.rtl,
                        reversed: _preferences.reverseTaps,
                      ) !=
                      0;
              if (!edge ||
                  _accessibleNavigation ||
                  _hasSelection ||
                  _controlsVisible) {
                _revealControls();
              }
            }
          },
          onPointerCancel: (event) {
            if (event.pointer != _pagePointer) return;
            _pagePointer = null;
            _pagePointerOrigin = null;
            _pagePointerTime = null;
          },
          child: _book.blocks.isEmpty
              ? const Center(
                  child: Text('This book contains no readable text.'),
                )
              : _paged
              ? SelectionArea(
                  contextMenuBuilder: _selectionMenu,
                  onSelectionChanged: (selection) {
                    _hasSelection = selection?.plainText.isNotEmpty ?? false;
                    _scheduleControlsHide();
                  },
                  child: ChapterPages(
                    key: _pages,
                    locations: _locations,
                    place: _anchor,
                    preferences: _preferences,
                    spread: _layout == PageLayout.spread,
                    onTurn: _turnText,
                    wpm: _wpm,
                    onFinish:
                        _silent &&
                            widget.onReadFinished != null &&
                            !_jacket.finished
                        ? () =>
                              _withControls(() => _sessionDetails(finish: true))
                        : null,
                    render: _pagePart,
                    canTurn: () => !_closing && !_hasSelection,
                  ),
                )
              : NotificationListener<ScrollNotification>(
                  onNotification: (notification) {
                    if ((notification is UserScrollNotification &&
                            notification.direction != ScrollDirection.idle) ||
                        (notification is ScrollStartNotification &&
                            notification.dragDetails != null)) {
                      if (_browsingChapter != null) {
                        setState(() => _browsingChapter = null);
                      }
                      if (_silent) _readingTick(interaction: true);
                      _scrollByUser = true;
                      _pauseFollow();
                    }
                    if (notification is ScrollEndNotification &&
                        _scrollByUser) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) _captureScroll();
                      });
                    }
                    return false;
                  },
                  child: SelectionArea(
                    contextMenuBuilder: _selectionMenu,
                    onSelectionChanged: (selection) {
                      _hasSelection = selection?.plainText.isNotEmpty ?? false;
                      _scheduleControlsHide();
                    },
                    child: ScrollablePositionedList.builder(
                      itemScrollController: _scrollController,
                      itemPositionsListener: _positions,
                      itemCount: _book.blocks.length,
                      padding: const EdgeInsets.symmetric(vertical: 20),
                      itemBuilder: (context, index) => Center(
                        child: ConstrainedBox(
                          constraints: _preferences.readingWidth.constraints,
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal:
                                  _preferences.margin.toDouble() +
                                  (MediaQuery.sizeOf(context).width < 600
                                      ? 0
                                      : 20),
                              vertical: _preferences.paragraphGap / 2,
                            ),
                            child: ReadingSelection(
                              key: _scrollKeys.putIfAbsent(
                                index,
                                () => GlobalKey(),
                              ),
                              onChanged: (range) {
                                final id = _book.blocks[index].id;
                                if (range == null) {
                                  _selections.remove(id);
                                } else {
                                  _selections[id] = range;
                                }
                              },
                              child: _buildBlock(_book.blocks[index]),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
        );
      },
    ),
  );

  Widget _buildBlock(BookBlock block, {PagePart? part}) {
    final theme = Theme.of(context);
    final heading = headingBlock(block);
    final base = readerStyle(theme, _preferences, block);
    final start = part?.start ?? 0;
    final end = part?.end ?? block.text.length;
    TextRange clip(int a, int b) => TextRange(
      start: a.clamp(start, end) - start,
      end: b.clamp(start, end) - start,
    );
    final highlight = !_silent && _cue?.blockId == block.id
        ? _narrationHighlight.range(_cue!, _preferences.highlightRange)
        : null;
    final range = highlight == null
        ? null
        : clip(highlight.start, highlight.end);
    // The underline uses a timed word, never the bridge through a pause.
    final emphasis = !_preferences.dual
        ? highlight
        : highlight != null && _underlined(_cue, _positionMs)
        ? TextRange(start: _cue!.start, end: _cue!.end)
        : null;
    final spans = <InlineSpan>[];
    var offset = 0;
    for (final run in block.runs) {
      final left = math.max(start, offset);
      final right = math.min(end, offset + run.text.length);
      if (left < right) {
        final style = runStyle(base, run, theme.brightness);
        void add(int a, int b, TextStyle style) {
          if (a < b) {
            spans.add(
              TextSpan(
                text: run.text.substring(a - offset, b - offset),
                style: style,
              ),
            );
          }
        }

        final from = emphasis?.start.clamp(left, right) ?? left;
        final to = emphasis?.end.clamp(left, right) ?? left;
        add(left, from, style);
        if (from < to) {
          final emphasized = _preferences.dual
              ? _preferences.dualAccent(style, theme.colorScheme)
              : _preferences.applyHighlight(
                  style,
                  theme.colorScheme,
                  paintBackground: false,
                );
          add(
            from,
            to,
            part == null
                ? emphasized
                : emphasized.copyWith(fontWeight: style.fontWeight),
          );
        }
        add(to, right, style);
      }
      offset += run.text.length;
      if (offset >= end) break;
    }
    final match = _match?.range(_blockIndices[block.id]!, block.text.length);
    Widget text = ReadingMarker(
      saved: [
        for (final mark
            in widget.passages?.highlights(block.id) ?? const <Passage>[])
          (
            range: clip(mark.start, mark.end),
            search: false,
            color: widget.passages!
                .ink(mark)
                .swatch(theme.brightness)
                .withValues(
                  alpha: theme.brightness == Brightness.dark ? 0.30 : 0.22,
                ),
          ),
        if (match != null)
          (
            range: clip(match.$1, match.$2),
            color: theme.colorScheme.primary,
            search: true,
          ),
      ],
      key: part == null && !_silent && block.id == _cue?.blockId
          ? _activeTextKey
          : null,
      color: range == null
          ? Colors.transparent
          : _preferences.dual
          ? _preferences.passageColor(theme.colorScheme)
          : _preferences.markerColor(theme.colorScheme),
      range:
          _preferences.dual ||
              _preferences.highlightStyle == HighlightStyle.background
          ? range ?? TextRange.empty
          : TextRange.empty,
      child: Text.rich(
        TextSpan(children: spans),
        style: base,
        textAlign: heading || block.kind == 'image'
            ? TextAlign.center
            : _preferences.justify
            ? TextAlign.justify
            : TextAlign.start,
      ),
    );
    if (_preferences.focusParagraph && !_silent) {
      final dim =
          _follow &&
          _cue != null &&
          block.id != _cue!.blockId &&
          _match == null &&
          !_hasSelection &&
          !MediaQuery.highContrastOf(context);
      text = AnimatedOpacity(
        opacity: dim ? .68 : 1,
        duration: Duration(
          milliseconds: _still ? 0 : _preferences.motion.milliseconds ~/ 2,
        ),
        child: text,
      );
    }
    if (part == null && _match?.first == _blockIndices[block.id]) {
      text = KeyedSubtree(key: _matchKey, child: text);
    }
    if (heading) {
      text = Semantics(
        header: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              text,
              if (block.kind == 'h1' && start == 0) ...[
                const SizedBox(height: 12),
                const Center(child: ChapterOrnament()),
              ],
            ],
          ),
        ),
      );
    }
    if (block.kind == 'blockquote') {
      text = Container(
        decoration: BoxDecoration(
          border: BorderDirectional(
            start: BorderSide(
              color: theme.colorScheme.primary.withValues(alpha: .45),
              width: 2,
            ),
          ),
        ),
        padding: const EdgeInsetsDirectional.only(start: 18),
        child: text,
      );
    } else if (block.kind == 'li') {
      text = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(
            child: Padding(
              padding: const EdgeInsetsDirectional.only(end: 12),
              child: Text('•', style: base),
            ),
          ),
          Expanded(child: text),
        ],
      );
    } else if (block.kind == 'image') {
      final image = block.image;
      final remoteImage = _book.mediaUris[image];
      text = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (image != null && start == 0)
            Semantics(
              image: true,
              label: block.text.isEmpty ? 'Book illustration' : block.text,
              child: ExcludeSemantics(
                child: Image(
                  image: remoteImage == null
                      ? FileImage(File(_book.resolve(image)))
                      : NetworkImage(remoteImage.toString()),
                  fit: BoxFit.contain,
                  height: part?.imageHeight ?? 360,
                  errorBuilder: (context, error, stackTrace) => Container(
                    padding: const EdgeInsets.all(16),
                    color: theme.colorScheme.errorContainer,
                    child: Text(
                      _book.isRemote
                          ? 'Cannot display illustration. Check the server connection.'
                          : 'Cannot display illustration: $error',
                    ),
                  ),
                ),
              ),
            ),
          if (block.text.isNotEmpty)
            Padding(padding: const EdgeInsets.only(top: 8), child: text),
        ],
      );
    }
    return SizedBox(width: double.infinity, child: text);
  }

  Widget _buildControls(BuildContext context) {
    final enabled = _hasAudio && !_loading && !_closing;
    final range = _dragRange ?? _range;
    final displayed =
        _dragMs ??
        (range.mode == TimelineMode.file
            ? _positionMs
            : (_absolute ?? 0) - range.origin);
    final colors = Theme.of(context).colorScheme;
    final short = MediaQuery.sizeOf(context).height < 480;
    return Material(
      color: colors.surfaceContainerLow,
      shape: Border(top: BorderSide(color: colors.outlineVariant, width: .7)),
      child: SafeArea(
        top: false,
        minimum: EdgeInsets.fromLTRB(10, short ? 0 : 6, 10, short ? 0 : 10),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 770),
            child: LayoutBuilder(
              builder: (context, c) {
                final horizontal = short && c.maxWidth >= 640 && _hasAudio;
                final compact = c.maxWidth < 364;
                final transport = _transport(
                  enabled,
                  short || compact,
                  compact,
                );
                final chapter = _chapterRow(
                  showSentences: c.maxWidth >= 470 && !horizontal,
                  compact: compact,
                  range: range,
                  short: short,
                );
                final bar = _timelineBar(
                  range,
                  displayed,
                  enabled && range.duration != null,
                );
                if (horizontal) {
                  return Row(
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [chapter, bar],
                        ),
                      ),
                      const SizedBox(width: 12),
                      SizedBox(width: 354, child: transport),
                    ],
                  );
                }
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    chapter,
                    if (_hasAudio) ...[
                      bar,
                      if (!short) const SizedBox(height: 4),
                      transport,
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

  Widget _chapterRow({
    required bool showSentences,
    required bool compact,
    required _SeekRange range,
    required bool short,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final small = compact || short;
    final preview = _dragMs == null
        ? null
        : range.mode == TimelineMode.file
        ? TimelinePosition(range.track, _dragMs!)
        : _timeline.seek(range.origin + _dragMs!);
    final target = preview == null
        ? null
        : _index.forAudio(preview.track, preview.positionMs);
    final span = _span;
    return Row(
      children: [
        if (compact && _hasAudio) _speedButton(!_loading && !_closing),
        Expanded(
          child: Tooltip(
            message: 'Chapters',
            child: InkWell(
              onTap: _chapters.isEmpty
                  ? null
                  : () => _withControls(_showChapters),
              borderRadius: BorderRadius.circular(12),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: short ? 42 : 52),
                child: Row(
                  children: [
                    if (!compact) ...[
                      const SizedBox(width: 6),
                      Icon(Icons.toc_rounded, color: colors.primary, size: 23),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      child: ValueListenableBuilder(
                        valueListenable: _positions.itemPositions,
                        builder: (context, _, child) {
                          final current = target ?? _currentChapter;
                          final title = preview != null && target == null
                              ? _book.tracks[preview.track].title
                              : _chapters.isEmpty
                              ? _displayTitle
                              : _chapters[current].title;
                          final showLeft =
                              span != null &&
                              _absolute != null &&
                              preview == null &&
                              _sounding == current &&
                              !small;
                          final left = showLeft
                              ? '  ·  ${readerTime(span.listeningMsLeft(_absolute!, _speed))} left'
                              : '';
                          final status = preview != null
                              ? 'Seek to ${readerTime(preview.positionMs)} · File ${preview.track + 1}'
                              : _timerSet
                              ? 'Sleep · $_timerLabel'
                              : _chapters.isEmpty
                              ? 'Reading'
                              : 'Chapter ${current + 1} of ${_chapters.length}$left';
                          return Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                status,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colors.primary,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: .3,
                                ),
                              ),
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontFamily: 'ReaderSerif',
                                  fontSize: small ? 15 : 17,
                                  fontWeight: FontWeight.bold,
                                  color: colors.onSurface,
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                    const Icon(Icons.expand_more_rounded, size: 18),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (showSentences && _book.cues.isNotEmpty) ...[
          _sentenceButton(false),
          _sentenceButton(true),
        ],
        if (_book.cues.isNotEmpty)
          Builder(
            builder: (context) {
              final label = !_follow
                  ? 'Resume following'
                  : _cue == null
                  ? 'No aligned text at this position'
                  : 'Pause following';
              void toggle() {
                setState(() {
                  if (_follow) _cursor = _anchor;
                  _follow = !_follow;
                  _browsingChapter = null;
                });
                if (_follow) _followCue(jump: true);
              }

              final icon = Icon(
                _follow ? Icons.graphic_eq_rounded : Icons.my_location_rounded,
                size: 20,
              );
              if (small) {
                return IconButton.filledTonal(
                  tooltip: label,
                  onPressed: toggle,
                  icon: icon,
                );
              }
              return Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Tooltip(
                  message: label,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 40),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      backgroundColor: _follow
                          ? colors.primaryContainer
                          : colors.primary,
                      foregroundColor: _follow
                          ? colors.onPrimaryContainer
                          : colors.onPrimary,
                    ),
                    onPressed: toggle,
                    icon: icon,
                    label: Text(_follow ? 'Following' : 'Resume'),
                  ),
                ),
              );
            },
          )
        else
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Text(
              _hasAudio ? 'No timing' : 'Text only',
              style: theme.textTheme.labelMedium,
            ),
          ),
        if (compact && _hasAudio) _timerButton(),
      ],
    );
  }

  Widget _timelineBar(_SeekRange range, int? displayed, bool enabled) {
    final duration = range.duration;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final remaining = duration == null || displayed == null
        ? null
        : math.max(0, duration - displayed);
    final mode = switch (range.mode) {
      TimelineMode.book => 'Book',
      TimelineMode.file => 'File ${range.track + 1}',
      TimelineMode.chapter => 'Chapter',
    };
    final total = duration == null ? 'Unavailable' : _time(duration);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 26,
          child: SliderTheme(
            data: theme.sliderTheme.copyWith(
              trackHeight: 4,
              trackShape: const RoundedRectSliderTrackShape(),
              thumbShape: const RoundSliderThumbShape(
                enabledThumbRadius: 6,
                elevation: 0,
              ),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              activeTrackColor: colors.primary,
              inactiveTrackColor: colors.outlineVariant,
              thumbColor: colors.primary,
              padding: const EdgeInsets.symmetric(horizontal: 6),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Slider(
                  label: displayed == null ? 'Unavailable' : _time(displayed),
                  value: (displayed ?? 0)
                      .clamp(0, math.max(1, duration ?? 0))
                      .toDouble(),
                  max: math.max(1, duration ?? 0).toDouble(),
                  onChanged: enabled
                      ? (value) => setState(() {
                          _dragRange ??= range;
                          _dragMs = value.round();
                        })
                      : null,
                  onChangeEnd: enabled
                      ? (value) {
                          final frozen = _dragRange ?? range;
                          setState(() {
                            _dragMs = null;
                            _dragRange = null;
                          });
                          unawaited(_seek(value.round(), frozen));
                        }
                      : null,
                  semanticFormatterCallback: (value) => _time(value.round()),
                ),
                if (range.mode == TimelineMode.book && duration != null)
                  IgnorePointer(
                    child: CustomPaint(
                      painter: _ChapterMarks(
                        _spans,
                        duration,
                        colors.surface,
                        Directionality.of(context),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        DefaultTextStyle(
          style: theme.textTheme.bodySmall!.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
            color: colors.onSurfaceVariant,
            fontSize: 13,
          ),
          child: Row(
            children: [
              Expanded(child: _clock('Played', displayed)),
              Expanded(
                flex: 2,
                child: PopupMenuButton<TimelineMode>(
                  tooltip: 'Timeline mode',
                  initialValue: _preferences.timelineMode,
                  onOpened: _holdControls,
                  onCanceled: _releaseControls,
                  onSelected: (mode) {
                    _releaseControls();
                    unawaited(
                      _updatePreferences(
                        _preferences.copyWith(timelineMode: mode),
                      ),
                    );
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(
                      value: TimelineMode.book,
                      child: Text('Whole book'),
                    ),
                    PopupMenuItem(
                      value: TimelineMode.chapter,
                      child: Text('Current chapter'),
                    ),
                    PopupMenuItem(
                      value: TimelineMode.file,
                      child: Text('Current file'),
                    ),
                  ],
                  child: SizedBox(
                    height: 32,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              '$mode · $total',
                              semanticsLabel: '$mode, Total $total',
                              style: const TextStyle(
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                        const Icon(Icons.keyboard_arrow_down_rounded, size: 16),
                      ],
                    ),
                  ),
                ),
              ),
              Expanded(child: _clock('Remaining', remaining, remaining: true)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _clock(String label, int? ms, {bool remaining = false}) {
    final value = ms == null ? '—' : _time(ms);
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: remaining ? Alignment.centerRight : Alignment.centerLeft,
      child: Text(
        remaining && ms != null ? '−$value' : value,
        semanticsLabel: '$label $value',
      ),
    );
  }

  Widget _speedButton(bool enabled) => TextButton(
    style: TextButton.styleFrom(
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(horizontal: 2),
    ),
    onPressed: enabled ? () => _withControls(_showSpeed) : null,
    child: Tooltip(
      message: 'Playback speed',
      child: SizedBox(
        width: 44,
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              '${_speedLabel(_speed)}×',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _timerButton() => IconButton(
    tooltip: _timerSet ? 'Sleep timer · $_timerLabel' : 'Sleep timer',
    onPressed: () => _withControls(_showSleep),
    icon: Badge(
      isLabelVisible: _timerSet,
      backgroundColor: Theme.of(context).colorScheme.primary,
      child: Icon(
        _timerSet ? Icons.bedtime_rounded : Icons.bedtime_outlined,
        size: 22,
      ),
    ),
  );

  Widget _chapterButton(bool forward) {
    return ValueListenableBuilder(
      valueListenable: _positions.itemPositions,
      builder: (context, _, child) {
        if (!_book.format.text) {
          final track = _track + (forward ? 1 : -1);
          return IconButton(
            tooltip: forward ? 'Next recording' : 'Previous recording',
            onPressed:
                !_ready ||
                    _loading ||
                    _closing ||
                    track < 0 ||
                    track >= _book.tracks.length
                ? null
                : () => _changeTrack(track),
            icon: Icon(
              forward ? Icons.skip_next_rounded : Icons.skip_previous_rounded,
              size: 27,
            ),
          );
        }
        final dest = _currentChapter + (forward ? 1 : -1);
        return IconButton(
          tooltip: forward ? 'Next chapter' : 'Previous chapter',
          onPressed:
              _loading || _closing || dest < 0 || dest >= _chapters.length
              ? null
              : () => _goChapter(dest),
          icon: Icon(
            forward ? Icons.skip_next_rounded : Icons.skip_previous_rounded,
            size: 27,
          ),
        );
      },
    );
  }

  Widget _transport(bool enabled, bool short, bool compact) {
    final diameter = short ? 50.0 : 60.0;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 550),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            if (!compact) _speedButton(enabled),
            _chapterButton(false),
            _skipButton(false, enabled),
            SizedBox.square(
              dimension: diameter,
              child: IconButton.filled(
                tooltip: _playing ? 'Pause' : 'Play',
                onPressed: enabled ? _togglePlayback : null,
                iconSize: short ? 30 : 36,
                icon: _loading
                    ? const SizedBox.square(
                        dimension: 24,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(_playing ? Icons.pause : Icons.play_arrow),
              ),
            ),
            _skipButton(true, enabled),
            _chapterButton(true),
            if (!compact) _timerButton(),
          ],
        ),
      ),
    );
  }

  Widget _skipButton(bool forward, bool enabled) => IconButton(
    tooltip: forward ? 'Forward 15 seconds' : 'Back 15 seconds',
    onPressed: enabled ? () => _skip(forward ? 15000 : -15000) : null,
    icon: ExcludeSemantics(
      child: Stack(
        alignment: Alignment.center,
        children: [
          Transform.flip(
            flipX: forward,
            child: const Icon(Icons.replay_rounded, size: 32),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 5),
            child: Text(
              '15',
              textScaler: TextScaler.noScaling,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                height: 1,
              ),
            ),
          ),
        ],
      ),
    ),
  );

  static String _speedLabel(double speed) =>
      speed.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');

  static String _time(int milliseconds) => readerTime(milliseconds);
}

class _ChapterMarks extends CustomPainter {
  const _ChapterMarks(this.spans, this.duration, this.color, this.direction);
  final List<ChapterSpan?> spans;
  final int duration;
  final Color color;
  final TextDirection direction;
  @override
  void paint(Canvas canvas, Size size) {
    if (duration <= 0 || size.width <= 12) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2;
    double? last;
    for (final span in spans) {
      if (span == null) continue;
      final x = 6 + (size.width - 12) * span.start / duration;
      if (x < 12 ||
          x > size.width - 12 ||
          (last != null && (x - last).abs() < 6)) {
        continue;
      }
      final dx = direction == TextDirection.ltr ? x : size.width - x;
      canvas.drawLine(
        Offset(dx, size.height / 2 - 2),
        Offset(dx, size.height / 2 + 2),
        paint,
      );
      last = x;
    }
  }

  @override
  bool shouldRepaint(_ChapterMarks old) =>
      old.spans != spans ||
      old.color != color ||
      old.duration != duration ||
      old.direction != direction;
}
