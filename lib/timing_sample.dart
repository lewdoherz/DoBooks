import 'dart:async';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';

/// Short-lived audition. Never attaches to a reader or a listening session.
class TimingSample {
  TimingSample(this.changed, this.tick, this.failed);
  final void Function() changed;
  final void Function(int) tick;
  final void Function(String) failed;
  AudioPlayer? player;
  Timer? timer;
  bool get playing => player != null;
  void stop({bool refresh = true}) {
    timer?.cancel();
    final p = player;
    player = null;
    if (p != null) unawaited(p.dispose().catchError((Object _) {}));
    if (refresh) changed();
  }

  Future<void> listen(
    String path,
    int position,
    int duration, {
    Uri? stream,
    int intervalMs = 70,
  }) async {
    if (player != null) {
      stop();
      return;
    }
    final start = math.max(0, position - 1500);
    AudioPlayer? current;
    try {
      final p = current = player = AudioPlayer();
      p.positionUpdater = TimerPositionUpdater(
        interval: Duration(milliseconds: intervalMs),
        getPosition: p.getCurrentPosition,
      );
      changed();
      p.onPositionChanged.listen((d) {
        if (p != player) return;
        if (d.inMilliseconds >= start + 12000) {
          stop();
          return;
        }
        tick(d.inMilliseconds.clamp(0, duration));
      });
      p.onPlayerComplete.listen((_) {
        if (p == player) stop();
      });
      await p.setReleaseMode(ReleaseMode.stop);
      if (p != player) return;
      await p.setSource(
        stream == null ? DeviceFileSource(path) : UrlSource(stream.toString()),
      );
      if (p != player) return;
      if (start > 0) await p.seek(Duration(milliseconds: start));
      if (p != player) return;
      await p.resume();
      if (p != player) return;
      timer = Timer(const Duration(seconds: 13), stop);
    } catch (_) {
      if (current == player) {
        stop();
        failed('Could not play this sample. Check the original recording.');
      }
    }
  }
}
