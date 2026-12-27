import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';

/// The reader coordinates tracks, progress and cue selection on both platforms.
/// Android exposes one Media3 player to the reader and system controls.
class ReaderAudio {
  final bool enabled;
  ReaderAudio({this.enabled = true})
    : _desktop = enabled && !Platform.isAndroid ? AudioPlayer() : null {
    // Text-only sessions must not acquire platform media keys or audio focus.
    if (!enabled) return;
    // A minimized window can stop drawing frames while audio keeps playing.
    // Keep progress, chapter stops and listening history on the decoder clock.
    final player = _desktop;
    if (player != null) {
      player.positionUpdater = TimerPositionUpdater(
        interval: const Duration(milliseconds: 50),
        getPosition: player.getCurrentPosition,
      );
    }
    if (_desktop == null) {
      _current = this;
      _channel.setMethodCallHandler(_event);
    } else if (Platform.isWindows) {
      _current = this;
      _media.setMethodCallHandler(_systemEvent);
    }
  }

  static const _channel = MethodChannel('audiosubs_reader/narration');
  static const _media = MethodChannel('dobooks/media');
  String _title = '', _recording = '';
  bool _published = false;
  void Function(bool)? onSystemPlay;

  Future<void> _systemEvent(MethodCall call) async {
    if (_current != this || call.method != 'button') return;
    final values = call.arguments as List;
    if (values.first != _owner) return;
    switch (values.last) {
      case 0:
        onSystemPlay?.call(true);
      case 1:
        onSystemPlay?.call(false);
      case 2:
        _skips.add(-15000);
      case 3:
        _skips.add(15000);
    }
  }

  Future<void> publish(bool playing) async {
    if (!Platform.isWindows || _current != this || (!playing && !_published)) {
      return;
    }
    try {
      _published =
          await _media.invokeMethod<bool>('status', [
            _owner,
            _title,
            _recording,
            playing,
          ]) ??
          false;
    } on MissingPluginException {
      // The test player has no Windows shell.
    } on PlatformException {
      // Playback stays available without a media overlay.
    }
  }

  static int _serial = 0;
  static ReaderAudio? _current;
  final _owner = ++_serial;
  final AudioPlayer? _desktop;
  final _positions = StreamController<Duration>.broadcast();
  final _durations = StreamController<Duration>.broadcast();
  final _states = StreamController<PlayerState>.broadcast();
  final _complete = StreamController<void>.broadcast();
  bool _connected = false;
  final _skips = StreamController<int>.broadcast();
  Stream<int> get skips => _skips.stream;
  void Function()? onSystemSeek;

  Future<void> setBackground(bool hidden) async {
    if (_connected) await _invoke('background', {'hidden': hidden});
  }

  Future<void> setTimer(Duration? remaining) async {
    if (_connected) {
      await _invoke('sleep', {'delay': remaining?.inMilliseconds ?? 0});
    }
  }

  Stream<Duration> get onPositionChanged =>
      _desktop?.onPositionChanged ?? _positions.stream;
  Stream<Duration> get onDurationChanged =>
      _desktop?.onDurationChanged ?? _durations.stream;
  Stream<PlayerState> get onPlayerStateChanged =>
      _desktop?.onPlayerStateChanged ?? _states.stream;
  Stream<void> get onPlayerComplete =>
      _desktop?.onPlayerComplete ?? _complete.stream;

  Future<void> _event(MethodCall call) async {
    final args = call.arguments as Map;
    if (args['owner'] != _owner || _current != this) return;
    final value = args['value'];
    switch (call.method) {
      case 'skip':
        _skips.add(value as int);
      case 'seeked':
        onSystemSeek?.call();
        _positions.add(Duration(milliseconds: value as int));
      case 'position':
        _positions.add(Duration(milliseconds: value as int));
      case 'duration':
        _durations.add(Duration(milliseconds: value as int));
      case 'playing':
        _states.add(value == true ? PlayerState.playing : PlayerState.paused);
      case 'complete':
        _complete.add(null);
      case 'error':
        _states.addError(StateError(value.toString()));
    }
  }

  Future<void> _invoke(String method, [Map<String, Object> args = const {}]) =>
      enabled
      ? _channel.invokeMethod<void>(method, {'owner': _owner, ...args})
      : Future.value();

  Future<void> load(
    String path,
    Uri? remote,
    String title,
    String track, {
    String author = '',
    Uint8List? cover,
  }) async {
    final player = _desktop;
    if (player != null) {
      _title = title;
      _recording = track;
      await player.stop();
      await player.setSource(
        remote == null ? DeviceFileSource(path) : UrlSource(remote.toString()),
      );
    } else {
      if (!_connected) {
        await _invoke('connect').timeout(const Duration(seconds: 12));
        _connected = true;
      }
      await _invoke('stop');
      await _invoke('load', {
        'path': remote?.toString() ?? path,
        'remote': remote != null,
        'title': title,
        'track': track,
        'author': author,
        'cover': ?cover,
      });
    }
  }

  Future<void> initialize() async {
    await _desktop?.setReleaseMode(ReleaseMode.stop);
  }

  Future<void> resume() => _desktop?.resume() ?? _invoke('play');
  Future<void> pause() => _desktop?.pause() ?? _invoke('pause');
  Future<void> seek(Duration position) =>
      _desktop?.seek(position) ??
      _invoke('seek', {'position': position.inMilliseconds});
  Future<void> setPlaybackRate(double rate) =>
      _desktop?.setPlaybackRate(rate) ?? _invoke('rate', {'rate': rate});

  Future<Duration?> getDuration() async {
    if (_desktop != null) return _desktop.getDuration();
    final ms = await _channel.invokeMethod<int>('duration', {'owner': _owner});
    return ms == null ? null : Duration(milliseconds: ms);
  }

  Future<void> dispose() async {
    if (_desktop != null) {
      if (_current == this) {
        _current = null;
        _media.setMethodCallHandler(null);
        try {
          await _media.invokeMethod<void>('release', [_owner]);
        } on MissingPluginException {
          // No shell integration on this platform.
        } on PlatformException {
          // The shell may have closed before the player.
        }
      }
      await _desktop.dispose();
    } else {
      if (_current == this) {
        _current = null;
        _channel.setMethodCallHandler(null);
      }
      await _invoke('release');
    }
    await Future.wait([
      _skips.close(),
      _positions.close(),
      _durations.close(),
      _states.close(),
      _complete.close(),
    ]);
  }
}
