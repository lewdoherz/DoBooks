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
import 'appearance_panel.dart';
import 'book.dart';
import 'bookshelf.dart';
import 'unified_shelf.dart';
import 'reading_sync.dart';
import 'reader_display.dart';
import 'reader_audio.dart';
import 'reading_text.dart';
import 'reading_navigation.dart';
import 'timeline.dart';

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
  bool boundary(int index) {
    final character = text[index];
    return '.!?。！？\n\r'.contains(character) ||
        (mode == HighlightRangeMode.phrase && ',;:，；：—'.contains(character));
  }

  var left = start;
  while (left > 0 && !boundary(left - 1)) {
    left--;
  }
  var right = end;
  // A cue can itself include terminal punctuation. Do not then include the
  // following sentence merely because the cue's end is exclusive.
  if (!boundary(end - 1)) {
    while (right < text.length && !boundary(right)) {
      right++;
    }
    if (right < text.length) right++;
  }
  while (right < text.length && '”’»"\')]}'.contains(text[right])) {
    right++;
  }
  final whitespace = RegExp(r'\s', unicode: true);
  while (left < right && whitespace.hasMatch(text[left])) {
    left++;
  }
  while (right > left && whitespace.hasMatch(text[right - 1])) {
    right--;
  }
  return TextRange(start: left, end: right);
}

class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    required this.book,
    required this.progress,
    required this.onProgress,
    this.syncStatus,
    this.switchBook,
    this.shelf = const [],
    this.selectedItem,
    required this.appearance,
  });

  final ReaderBook book;
  final ReadingProgress progress;
  final Future<void> Function(ReadingProgress) onProgress;
  final ValueNotifier<SyncState>? syncStatus;
  final List<ShelfItem> shelf;
  final ShelfItem? selectedItem;
  final ValueChanged<ShelfItem>? switchBook;
  final AppearanceController appearance;

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _Chapter {
  const _Chapter(this.title, this.block);
  final String title;
  final int block;
}

class _ReaderScreenState extends State<ReaderScreen>
    with WidgetsBindingObserver {
  final _player = ReaderAudio();
  final ItemScrollController _scrollController = ItemScrollController();
  final ItemPositionsListener _positions = ItemPositionsListener.create();
  final GlobalKey _activeTextKey = GlobalKey();
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final Map<String, int> _blockIndices = {};
  final _selections = <String, TextRange>{};
  late final _navigation = ReadingNavigation(_book);
  final Map<int, int> _durations = {};
  final List<_Chapter> _chapters = [];
  final List<BookCue?> _chapterCues = [];
  Future<void> _audioQueue = Future<void>.value();
  Future<void> _saveQueue = Future<void>.value();
  Timer? _saveTimer;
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
  bool _closing = false;
  bool _allowPop = false;
  bool _disposed = false;
  int _scrollRequest = 0;
  BookCue? _cue;
  String? _error;
  bool _remoteTransportFailed = false;
  ReadingProgress? _lastSaved;
  late ReaderPreferences _preferences;
  late BookTimeline _timeline;

  ReaderBook get _book => widget.book;
  bool get _hasAudio => _book.tracks.isNotEmpty;
  int get _durationMs =>
      !_hasAudio ? 0 : _durations[_track] ?? _book.tracks[_track].durationMs;

  void _rebuildTimeline() {
    _timeline = BookTimeline([
      for (var i = 0; i < _book.tracks.length; i++)
        _durations[i] ?? _book.tracks[i].durationMs,
    ]);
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
    _controlHolds++;
    _controlsTimer?.cancel();
  }

  void _releaseControls() {
    if (_controlHolds > 0) _controlHolds--;
    _scheduleControlsHide();
  }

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
        event is! KeyDownEvent ||
        !(ModalRoute.of(context)?.isCurrent ?? false)) {
      return false;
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
    return false;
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
    await _close();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final accessible = MediaQuery.of(context).accessibleNavigation;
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
    final layoutChanged =
        next.font != _preferences.font ||
        next.fontSize != _preferences.fontSize ||
        next.lineSpacing != _preferences.lineSpacing ||
        next.readingWidth != _preferences.readingWidth ||
        next.boldHighlight != _preferences.boldHighlight ||
        (next.highlightRange != _preferences.highlightRange &&
            next.boldHighlight);
    setState(() {
      if (next.timelineMode != _preferences.timelineMode) _dragMs = null;
      _preferences = next;
    });
    if (layoutChanged && _follow) _followCue(jump: true);
  }

  @override
  void didUpdateWidget(covariant ReaderScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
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
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_handleReaderKey);
    _preferences = widget.appearance.value;
    widget.appearance.addListener(_appearanceChanged);
    _rebuildTimeline();
    for (var i = 0; i < _book.blocks.length; i++) {
      final block = _book.blocks[i];
      _blockIndices[block.id] = i;
      if (i == 0 || block.chapter != _book.blocks[i - 1].chapter) {
        final chapter = block.chapter.trim();
        _chapters.add(_Chapter(chapter.isEmpty ? 'Beginning' : chapter, i));
        _chapterCues.add(null);
      }
    }
    for (final cue in _book.cues) {
      final block = _blockIndices[cue.blockId];
      if (block == null) continue;
      // Index once, rather than rescanning every cue when opening chapters.
      var low = 0;
      var high = _chapters.length;
      while (low + 1 < high) {
        final middle = (low + high) ~/ 2;
        if (_chapters[middle].block <= block) {
          low = middle;
        } else {
          high = middle;
        }
      }
      _chapterCues[low] ??= cue;
    }
    _track = _hasAudio
        ? widget.progress.track.clamp(0, _book.tracks.length - 1)
        : 0;
    _positionMs = math.max(0, widget.progress.positionMs);
    _speed = widget.progress.speed.isFinite
        ? widget.progress.speed.clamp(0.5, 3.0)
        : 1.0;
    _cue = _hasAudio ? _book.cueAt(_track, _positionMs) : null;
    _subscriptions.addAll([
      _player.onPositionChanged.listen((position) {
        if (!_acceptEvents ||
            _remoteTransportFailed ||
            _trackComplete ||
            !mounted) {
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
        setState(() {
          _playing = state == PlayerState.playing;
          // Media keys can restart playback without using the reader's Play button.
          if (_playing) _trackComplete = false;
        });
      }, onError: (Object error) => _reportError('Audio playback', error)),
      _player.onPlayerComplete.listen((_) {
        if (!_acceptEvents || _remoteTransportFailed || !mounted) return;
        final completedTrack = _track;
        unawaited(
          _runAudio(() async {
            if (!mounted ||
                _remoteTransportFailed ||
                _track != completedTrack) {
              return;
            }
            if (_track + 1 < _book.tracks.length) {
              await _loadTrack(_track + 1, play: true);
            } else {
              setState(() {
                _playing = false;
                // Native decoders may report zero after their completion event.
                // Keep the finished clock until an explicit seek or replay.
                _trackComplete = true;
              });
              if (_durationMs > 0) _setPosition(_durationMs);
              await _saveProgress();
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
      if (_playing) unawaited(_saveProgress());
    });
    if (_hasAudio) {
      unawaited(
        _runAudio(() async {
          await _player.initialize();
          await _loadTrack(_track, positionMs: _positionMs);
        }),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _followCue(jump: true));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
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
    bool play = false,
  }) async {
    if (!_hasAudio || !mounted) return;
    _remoteTransportFailed = false;
    _acceptEvents = false;
    _trackComplete = false;
    setState(() {
      _loading = true;
      _ready = false;
      _playing = false;
      _track = index;
      _positionMs = math.max(0, positionMs);
      _dragMs = null;
      _error = null;
      _cue = _book.cueAt(_track, _positionMs);
    });
    final path = _book.tracks[index].path;
    final remote = _book.mediaUris[path];
    await _player.load(
      remote == null ? _book.resolve(path) : path,
      remote,
      _book.title,
      _book.tracks[index].title,
    );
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
    _followCue(jump: true);
    await _saveProgress();
  }

  void _setPosition(int positionMs) {
    if (!mounted || _remoteTransportFailed) return;
    final position = _durationMs > 0
        ? positionMs.clamp(0, _durationMs)
        : math.max(0, positionMs);
    final cue = _book.cueAt(_track, position);
    final changedCue = !identical(cue, _cue);
    // The player reports positions every frame. Keep precise save/seek times,
    // repaint immediately on word changes, and throttle the timeline otherwise.
    if (!changedCue && position ~/ 200 == _positionMs ~/ 200) {
      _positionMs = position;
      return;
    }
    setState(() {
      _positionMs = position;
      _cue = cue;
    });
    if (changedCue) _followCue();
  }

  Future<void> _saveProgress() {
    final progress = ReadingProgress(
      track: _track,
      positionMs: _positionMs,
      speed: _speed,
    );
    final next = _saveQueue.then((_) async {
      final last = _lastSaved;
      if (last != null &&
          last.track == progress.track &&
          last.positionMs == progress.positionMs &&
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

  Future<void> _togglePlayback() => _runAudio(() async {
    if (!_ready || _loadedTrack != _track) {
      await _loadTrack(_track, positionMs: _positionMs, play: true);
      return;
    }
    if (_playing) {
      await _player.pause();
      if (mounted) setState(() => _playing = false);
      await _saveProgress();
    } else {
      if (_trackComplete || (_durationMs > 0 && _positionMs >= _durationMs)) {
        await _seekWithinTrack(0);
      }
      await _player.resume();
      if (mounted) setState(() => _playing = true);
    }
  });

  Future<void> _seekWithinTrack(int positionMs) async {
    final target = _durationMs > 0
        ? positionMs.clamp(0, _durationMs)
        : math.max(0, positionMs);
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

  Future<void> _seek(int positionMs) => _runAudio(() async {
    if (_preferences.timelineMode == TimelineMode.file) {
      await _seekWithinTrack(positionMs);
      return;
    }
    final target = _timeline.seek(positionMs);
    if (target == null) return;
    if (target.track == _track) {
      await _seekWithinTrack(target.positionMs);
    } else {
      final play = _playing;
      await _saveProgress();
      await _loadTrack(target.track, positionMs: target.positionMs, play: play);
    }
  });

  int? get _timelinePositionMs => _preferences.timelineMode == TimelineMode.book
      ? _timeline.positionMs(_track, _positionMs)
      : _positionMs;

  int? get _timelineDurationMs => _preferences.timelineMode == TimelineMode.book
      ? _timeline.totalMs
      : (_durationMs > 0 ? _durationMs : null);

  Future<void> _skip(int deltaMs) {
    if (_preferences.timelineMode == TimelineMode.file) {
      return _seek(_positionMs + deltaMs);
    }
    final position = _timelinePositionMs;
    if (position == null || _timelineDurationMs == null) {
      return Future<void>.value();
    }
    return _seek(position + deltaMs);
  }

  Future<void> _changeTrack(int track) => _runAudio(() async {
    await _saveProgress();
    await _loadTrack(track, play: _playing);
  });

  Future<void> _goToCue(BookCue cue, {bool play = false}) =>
      _runAudio(() async {
        if (_closing || !mounted) return;
        setState(() => _follow = true);
        if (_track != cue.track) {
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

  Future<void> _changeSpeed(double speed) => _runAudio(() async {
    if (_ready) await _player.setPlaybackRate(speed);
    if (!mounted) return;
    setState(() => _speed = speed);
    await _saveProgress();
  });

  Future<void> _close({ShelfItem? switchTo}) async {
    if (_closing) return;
    if (_displayNeedsRestore) {
      await _setFullscreen(false);
      if (_disposed || !mounted || _displayNeedsRestore) return;
    }
    setState(() => _closing = true);
    await _runAudio(() async {
      if (_ready) await _player.pause();
      if (mounted) setState(() => _playing = false);
    });
    await _saveProgress();
    try {
      await widget.appearance.flush();
    } catch (error) {
      _reportError('Saving appearance', error);
      if (mounted) setState(() => _closing = false);
      return;
    }
    if (!mounted) return;
    final saved = _lastSaved;
    if (saved == null ||
        saved.track != _track ||
        saved.positionMs != _positionMs ||
        saved.speed != _speed) {
      // Keep the error visible and permit another exit attempt if storage failed.
      setState(() => _closing = false);
      return;
    }
    if (switchTo != null) widget.switchBook?.call(switchTo);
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

  void _followCue({bool jump = false}) {
    if (!_follow || _cue == null || !mounted) return;
    final cue = _cue!;
    final block = _blockIndices[cue.blockId];
    if (block == null) return;
    final request = ++_scrollRequest;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_follow ||
          request != _scrollRequest ||
          !identical(_cue, cue)) {
        return;
      }
      final textContext = _activeTextKey.currentContext;
      final paragraph = readerParagraph(textContext?.findRenderObject());
      if (textContext == null || paragraph == null || !paragraph.attached) {
        // Materialize a distant virtualized block before revealing a word in it.
        _scrollToBlock(block, jump: true);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _follow && identical(_cue, cue)) {
            _followCue(jump: jump);
          }
        });
        return;
      }
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: cue.start, extentOffset: cue.end),
      );
      if (boxes.isEmpty) return;
      final viewport = RenderAbstractViewport.of(paragraph);
      final scrollable = Scrollable.maybeOf(textContext);
      if (viewport is! RenderBox || scrollable == null) return;
      final word = boxes.first.toRect();
      final top = paragraph.localToGlobal(word.topLeft, ancestor: viewport).dy;
      final bottom = top + word.height;
      final height = (viewport as RenderBox).size.height;
      if (!jump && top >= height * 0.08 && bottom <= height * 0.85) return;
      final position = scrollable.position;
      final target = viewport
          .getOffsetToReveal(paragraph, 0.3, rect: word)
          .offset
          .clamp(position.minScrollExtent, position.maxScrollExtent);
      if (jump) {
        position.jumpTo(target);
      } else {
        unawaited(
          position.animateTo(
            target,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    });
    // A paused seek may request a second layout to reveal a virtualized block.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _scrollToBlock(int block, {bool jump = false}) {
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
        _scrollController.jumpTo(index: block, alignment: 0.12);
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
    int? block = _follow ? _blockIndices[_cue?.blockId] : null;
    if (block == null) {
      // Use the paragraph near the top of the page while browsing or in a gap.
      for (final item in _positions.itemPositions.value) {
        if (item.itemTrailingEdge > .16 &&
            (block == null || item.index < block)) {
          block = item.index;
        }
      }
    }
    final index = _chapters.lastIndexWhere((c) => c.block <= (block ?? 0));
    return math.max(index, 0);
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

  Future<void> _showChapters() async {
    if (_chapters.isEmpty) return;
    final current = _currentChapter;
    final selected = await showModalBottomSheet<_Chapter>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => _navigationSheet(
        heading: Text('Chapters', style: _sheetTitle),
        count: _chapters.length,
        current: current,
        itemBuilder: (context, index) {
          final chapter = _chapters[index];
          final hasTiming = _chapterCues[index] != null;
          return ListTile(
            selected: current == index,
            selectedTileColor: Theme.of(context).colorScheme.primaryContainer,
            leading: Text('${index + 1}'),
            title: Text(chapter.title),
            subtitle: hasTiming
                ? null
                : const Text('Text only · no aligned audio'),
            onTap: () => Navigator.pop(context, chapter),
          );
        },
      ),
    );
    if (selected == null || !mounted) return;
    final chapterIndex = _chapters.indexOf(selected);
    final firstCue = _chapterCues[chapterIndex];
    if (firstCue == null) {
      _pauseFollow();
      _scrollToBlock(selected.block, jump: true);
    } else {
      final cue = firstCue;
      setState(() => _follow = true);
      await _runAudio(() async {
        if (cue.track != _track || !_ready) {
          await _saveProgress();
          await _loadTrack(cue.track, positionMs: cue.startMs, play: _playing);
        } else {
          await _seekWithinTrack(cue.startMs);
          _followCue(jump: true);
        }
      });
    }
  }

  Future<void> _showTracks() async {
    if (!_hasAudio) return;
    final selected = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => _navigationSheet(
        heading: Row(
          children: [
            IconButton(
              tooltip: 'Previous track',
              onPressed: _track > 0
                  ? () => Navigator.pop(context, _track - 1)
                  : null,
              icon: const Icon(Icons.skip_previous_rounded),
            ),
            Expanded(
              child: Column(
                children: [
                  Text('Audio tracks', style: _sheetTitle),
                  Text(
                    '${_track + 1} of ${_book.tracks.length}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Next track',
              onPressed: _track + 1 < _book.tracks.length
                  ? () => Navigator.pop(context, _track + 1)
                  : null,
              icon: const Icon(Icons.skip_next_rounded),
            ),
          ],
        ),
        count: _book.tracks.length,
        current: _track,
        itemBuilder: (context, index) => ListTile(
          selected: index == _track,
          selectedTileColor: Theme.of(context).colorScheme.primaryContainer,
          leading: Text('${index + 1}'),
          title: Text(_book.tracks[index].title),
          subtitle: Text(
            _time(_durations[index] ?? _book.tracks[index].durationMs),
          ),
          trailing: index == _track ? const Icon(Icons.graphic_eq) : null,
          onTap: () => Navigator.pop(context, index),
        ),
      ),
    );
    if (selected != null && mounted && selected != _track) {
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
    _acceptEvents = false;
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_handleReaderKey);
    widget.appearance.removeListener(_appearanceChanged);
    _saveTimer?.cancel();
    _controlsTimer?.cancel();
    _fullscreenHintTimer?.cancel();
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

  @override
  Widget build(BuildContext context) {
    final showDesk =
        widget.switchBook != null && !_fullscreen && useReadingDesk(context);
    return PopScope<void>(
      canPop: _allowPop && !_fullscreen && !_fullscreenChanging,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_back());
      },
      child: Row(
        children: [
          if (showDesk)
            DeskRail(
              books: widget.shelf,
              selected: widget.selectedItem ?? ShelfItem(local: _book),
              onSelect: (book) {
                if (!_closing) unawaited(_close(switchTo: book));
              },
            ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(size: constraints.biggest),
                child: Scaffold(
                  appBar: _fullscreen ? null : _buildToolbar(context),
                  body: Stack(
                    fit: StackFit.expand,
                    children: [
                      Column(
                        children: [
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
                                                : Alignment.bottomCenter,
                                            end: top
                                                ? Alignment.bottomCenter
                                                : Alignment.topCenter,
                                            colors: [
                                              Theme.of(context)
                                                  .colorScheme
                                                  .surface,
                                              Theme.of(context)
                                                  .colorScheme
                                                  .surface
                                                  .withValues(alpha: 0),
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
                              _buildControls(context),
                            ),
                        ],
                      ),
                      if (_fullscreen) _buildFullscreenOverlay(context),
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
                                    borderRadius: BorderRadius.circular(12),
                                    color: Theme.of(context)
                                        .colorScheme
                                        .inverseSurface,
                                    child: Padding(
                                      padding: const EdgeInsets.all(16),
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
          icon: const Icon(Icons.arrow_back_rounded),
        ),
        titleSpacing: 0,
        shape: Border(
          bottom: BorderSide(
            color: Theme.of(context).colorScheme.outlineVariant,
            width: 0.6,
          ),
        ),
        title: InkWell(
          onTap: _hasAudio && !_loading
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
                    _book.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'ReaderSerif',
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      height: 1.3,
                    ),
                  ),
                  if (_book.author.isNotEmpty)
                    Text(
                      _book.author,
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
                    'Saved locally. Reopen online to sync.',
                  ),
                  SyncState.conflict => (
                    Icons.sync_problem_outlined,
                    'Two places saved. Reopen to choose.',
                  ),
                  _ => (Icons.cloud_sync_outlined, 'Syncing reading position'),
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
          IconButton(
            tooltip: 'Appearance',
            onPressed: () => _withControls(
              () => showAppearancePanel(context, widget.appearance),
            ),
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
              if (value == 'fullscreen') {
                unawaited(_setFullscreen(!_fullscreen));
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
              PopupMenuItem(
                value: 'fullscreen',
                enabled: !_fullscreenChanging && !_closing,
                child: _menuEntry(
                  _fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
                  _fullscreen ? 'Exit fullscreen' : 'Fullscreen',
                ),
              ),
              PopupMenuItem(
                value: 'chapters',
                enabled: _chapters.isNotEmpty,
                child: _menuEntry(Icons.toc_rounded, 'Chapters'),
              ),
              PopupMenuItem(
                value: 'tracks',
                enabled: _hasAudio && !_loading,
                child: _menuEntry(Icons.queue_music_rounded, 'Audio tracks'),
              ),
              if (_book.cues.isNotEmpty)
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
    children: [Icon(icon, size: 20), const SizedBox(width: 14), Text(label)],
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
          if (_visibleError != null) _buildError(context),
          Expanded(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Visibility(
                visible: _controlsVisible,
                maintainState: true,
                child: _controlRegion(
                  _playbackFocus,
                  SingleChildScrollView(child: _buildControls(context)),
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
    top: _fullscreen,
    bottom: _fullscreen,

    child: LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (_viewportSize != size) {
          _viewportSize = size;
          if (_follow) _followCue(jump: true);
        }
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) {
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
              _revealControls();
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
              : NotificationListener<ScrollNotification>(
                  onNotification: (notification) {
                    if ((notification is UserScrollNotification &&
                            notification.direction != ScrollDirection.idle) ||
                        (notification is ScrollStartNotification &&
                            notification.dragDetails != null)) {
                      _pauseFollow();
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
                              horizontal: MediaQuery.sizeOf(context).width < 600
                                  ? 20
                                  : 40,
                              vertical: 7,
                            ),
                            child: ReadingSelection(
                              key: ValueKey(_book.blocks[index].id),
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

  Widget _buildBlock(BookBlock block) {
    final theme = Theme.of(context);
    final heading =
        block.kind == 'h1' || block.kind == 'h2' || block.kind == 'h3';
    final scale = switch (block.kind) {
      'h1' => 1.55,
      'h2' => 1.32,
      'h3' => 1.13,
      'image' => 0.86,
      _ => 1.0,
    };
    final base = theme.textTheme.bodyLarge!.copyWith(
      fontFamily: _preferences.fontFamily,
      fontFamilyFallback: const [],
      fontSize: _preferences.fontSize * scale,
      fontWeight: heading ? FontWeight.bold : FontWeight.normal,
      height: heading ? 1.25 : _preferences.lineSpacing.height,
      letterSpacing: 0,
      color: block.kind == 'image'
          ? theme.colorScheme.onSurfaceVariant
          : theme.colorScheme.onSurface,
    );
    final range = _cue?.blockId == block.id
        ? readerHighlightRange(
            block.text,
            _cue!.start,
            _cue!.end,
            _preferences.highlightRange,
          )
        : null;
    final spans = <InlineSpan>[];
    var offset = 0;
    for (final run in block.runs) {
      final style = base.copyWith(
        fontWeight: run.bold ? FontWeight.bold : base.fontWeight,
        color: theme.brightness == Brightness.dark && (heading || run.bold)
            ? Colors.white
            : base.color,
        fontStyle: run.italic ? FontStyle.italic : base.fontStyle,
        decoration: run.underline ? TextDecoration.underline : base.decoration,
      );
      final from = range == null
          ? 0
          : (range.start - offset).clamp(0, run.text.length);
      final to = range == null
          ? 0
          : (range.end - offset).clamp(0, run.text.length);
      if (from >= to) {
        spans.add(TextSpan(text: run.text, style: style));
      } else {
        if (from > 0) {
          spans.add(TextSpan(text: run.text.substring(0, from), style: style));
        }
        spans.add(
          TextSpan(
            text: run.text.substring(from, to),
            style: _preferences.applyHighlight(
              style,
              theme.colorScheme,
              paintBackground: false,
            ),
          ),
        );
        if (to < run.text.length) {
          spans.add(TextSpan(text: run.text.substring(to), style: style));
        }
      }
      offset += run.text.length;
    }
    Widget text = ReadingMarker(
      key: block.id == _cue?.blockId ? _activeTextKey : null,
      color: range == null
          ? Colors.transparent
          : _preferences.markerColor(theme.colorScheme),
      range: _preferences.highlightStyle == HighlightStyle.background
          ? range ?? TextRange.empty
          : TextRange.empty,
      child: Text.rich(
        TextSpan(children: spans),
        style: base,
        textAlign: heading || block.kind == 'image'
            ? TextAlign.center
            : TextAlign.start,
      ),
    );
    if (heading) {
      text = Semantics(
        header: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              text,
              if (block.kind == 'h1') ...[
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
          if (image != null)
            Semantics(
              image: true,
              label: block.text.isEmpty ? 'Book illustration' : block.text,
              child: ExcludeSemantics(
                child: Image(
                  image: remoteImage == null
                      ? FileImage(File(_book.resolve(image)))
                      : NetworkImage(remoteImage.toString()),
                  fit: BoxFit.contain,
                  height: 360,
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
    final duration = _timelineDurationMs;
    final position = _timelinePositionMs;
    final displayed = _dragMs ?? position;
    final seekEnabled = enabled && duration != null && duration > 0;
    final skipEnabled =
        enabled &&
        (_preferences.timelineMode == TimelineMode.file || seekEnabled);
    final colors = Theme.of(context).colorScheme;
    final short = MediaQuery.sizeOf(context).height < 480;
    return Material(
      color: colors.surfaceContainerLow,
      shape: Border(top: BorderSide(color: colors.outlineVariant, width: .7)),
      child: SafeArea(
        top: false,
        minimum: EdgeInsets.fromLTRB(16, 0, 16, short ? 0 : 10),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 740),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final horizontal =
                    short && constraints.maxWidth >= 580 && _hasAudio;
                final transport = _transport(
                  enabled,
                  skipEnabled,
                  short,
                  showTracks: !horizontal && constraints.maxWidth >= 500,
                );
                final timeline = _timelineBar(duration, displayed, seekEnabled);
                if (horizontal) {
                  return Row(
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _chapterRow(
                              showSentences: constraints.maxWidth >= 660,
                            ),
                            timeline,
                          ],
                        ),
                      ),
                      const SizedBox(width: 20),
                      SizedBox(width: 284, child: transport),
                    ],
                  );
                }
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _chapterRow(showSentences: constraints.maxWidth >= 352),
                    if (_hasAudio) ...[
                      timeline,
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

  Widget _chapterRow({required bool showSentences}) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        Expanded(
          child: Tooltip(
            message: 'Chapters',
            child: InkWell(
              onTap: _chapters.isEmpty
                  ? null
                  : () => _withControls(_showChapters),
              borderRadius: BorderRadius.circular(10),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(
                  children: [
                    Icon(
                      Icons.format_list_bulleted_rounded,
                      size: 21,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: ValueListenableBuilder(
                        valueListenable: _positions.itemPositions,
                        builder: (context, _, child) => Text(
                          _chapters.isEmpty
                              ? _book.title
                              : _chapters[_currentChapter].title,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Icon(Icons.expand_more_rounded, size: 17),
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
        const SizedBox(width: 8),
        if (_book.cues.isNotEmpty)
          Tooltip(
            message: !_follow
                ? 'Resume following'
                : _cue == null
                ? 'No aligned text at this position'
                : 'Pause following',
            child: TextButton.icon(
              style: TextButton.styleFrom(
                minimumSize: const Size(48, 44),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                foregroundColor: _follow ? colors.primary : colors.onPrimary,
                backgroundColor: _follow ? null : colors.primary,
                textStyle: Theme.of(context).textTheme.labelLarge
                    ?.copyWith(fontWeight: FontWeight.w600, fontSize: 13),
              ),
              onPressed: () {
                setState(() => _follow = !_follow);
                if (_follow) _followCue(jump: true);
              },
              icon: Icon(
                _follow ? Icons.graphic_eq_rounded : Icons.my_location_rounded,
                size: 18,
              ),
              label: Text(_follow ? 'Following' : 'Resume'),
            ),
          )
        else
          Text(
            _hasAudio ? 'No timing' : 'Text only',
            style: TextStyle(color: colors.onSurfaceVariant),
          ),
      ],
    );
  }

  Widget _timelineBar(int? duration, int? displayed, bool enabled) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final remaining = duration == null || displayed == null
        ? null
        : math.max(0, duration - displayed);
    final book = _preferences.timelineMode == TimelineMode.book;
    final mode = book ? 'Book' : 'File ${_track + 1}';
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
            child: Slider(
              label: displayed == null ? 'Unavailable' : _time(displayed),
              value: (displayed ?? 0)
                  .clamp(0, math.max(1, duration ?? 0))
                  .toDouble(),
              max: math.max(1, duration ?? 0).toDouble(),
              onChanged: enabled
                  ? (value) => setState(() => _dragMs = value.round())
                  : null,
              onChangeEnd: enabled
                  ? (value) {
                      setState(() => _dragMs = null);
                      unawaited(_seek(value.round()));
                    }
                  : null,
              semanticFormatterCallback: (value) => _time(value.round()),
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

  Widget _transport(
    bool enabled,
    bool skipEnabled,
    bool short, {
    required bool showTracks,
  }) {
    final colors = Theme.of(context).colorScheme;
    final diameter = short ? 52.0 : 62.0;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        PopupMenuButton<double>(
          tooltip: 'Playback speed',
          initialValue: _speed,
          enabled: enabled,
          onOpened: _holdControls,
          onCanceled: _releaseControls,
          onSelected: (speed) {
            _releaseControls();
            unawaited(_changeSpeed(speed));
          },
          itemBuilder: (context) => [
            for (final speed in const [
              0.5,
              0.75,
              1.0,
              1.25,
              1.5,
              1.75,
              2.0,
              2.5,
              3.0,
            ])
              PopupMenuItem(
                value: speed,
                child: Text('${_speedLabel(speed)}×'),
              ),
          ],
          child: SizedBox.square(
            dimension: 48,
            child: Center(
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: StadiumBorder(
                    side: BorderSide(color: colors.outlineVariant),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${_speedLabel(_speed)}×',
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (showTracks)
          IconButton(
            tooltip: 'Previous track',
            onPressed: enabled && _track > 0
                ? () => _changeTrack(_track - 1)
                : null,
            icon: const Icon(Icons.skip_previous_rounded),
          ),
        _skipButton(false, skipEnabled),
        SizedBox.square(
          dimension: diameter,
          child: IconButton.filled(
            tooltip: _playing ? 'Pause' : 'Play',
            onPressed: enabled ? _togglePlayback : null,
            iconSize: short ? 32 : 37,
            icon: _loading
                ? const SizedBox.square(
                    dimension: 26,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(_playing ? Icons.pause : Icons.play_arrow),
          ),
        ),
        _skipButton(true, skipEnabled),
        if (showTracks)
          IconButton(
            tooltip: 'Next track',
            onPressed: enabled && _track + 1 < _book.tracks.length
                ? () => _changeTrack(_track + 1)
                : null,
            icon: const Icon(Icons.skip_next_rounded),
          ),
        IconButton(
          tooltip: _fullscreen ? 'Exit fullscreen' : 'Fullscreen',
          onPressed: _fullscreenChanging || _closing
              ? null
              : () => _setFullscreen(!_fullscreen),
          icon: Icon(
            _fullscreen
                ? Icons.fullscreen_exit_rounded
                : Icons.fullscreen_rounded,
            size: 28,
          ),
        ),
      ],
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

  static String _time(int milliseconds) {
    final seconds = math.max(0, milliseconds) ~/ 1000;
    final minutes = seconds ~/ 60;
    final remainder = (seconds % 60).toString().padLeft(2, '0');
    if (minutes < 60) return '$minutes:$remainder';
    return '${minutes ~/ 60}:${(minutes % 60).toString().padLeft(2, '0')}:$remainder';
  }
}
