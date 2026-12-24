import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';

/// The reader coordinates tracks, progress and cue selection on both platforms.
/// Android exposes one Media3 player to the reader and system controls.
class ReaderAudio {
  ReaderAudio() {
    if (_desktop == null) {
      _current = this;
      _channel.setMethodCallHandler(_event);
    }
  }

  static const _channel = MethodChannel('audiosubs_reader/narration');
  static int _serial = 0;
  static ReaderAudio? _current;
  final _owner = ++_serial;
  final AudioPlayer? _desktop = Platform.isAndroid ? null : AudioPlayer();
  final _positions = StreamController<Duration>.broadcast();
  final _durations = StreamController<Duration>.broadcast();
  final _states = StreamController<PlayerState>.broadcast();
  final _complete = StreamController<void>.broadcast();
  bool _connected = false;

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
      _channel.invokeMethod<void>(method, {'owner': _owner, ...args});

  Future<void> load(
    String path,
    Uri? remote,
    String title,
    String track,
  ) async {
    final player = _desktop;
    if (player != null) {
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
      await _desktop.dispose();
    } else {
      if (_current == this) {
        _current = null;
        _channel.setMethodCallHandler(null);
      }
      await _invoke('release');
    }
    await Future.wait([
      _positions.close(),
      _durations.close(),
      _states.close(),
      _complete.close(),
    ]);
  }
}
