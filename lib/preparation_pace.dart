/// Estimates only the transcription phase. The worker weights progress by
/// recording duration from .20 to .80. Restoring a checkpoint is not speech
/// recognition and must never make the projected rate look faster.
class PreparationPace {
  static final _track = RegExp(
    r'^(Transcribing|Restored) track (\d+)/(\d+)(?:: |$)',
  );
  final _clock = Stopwatch();
  Duration? _origin;
  double _first = 0;
  int? current;
  int total = 0;
  int restored = 0;
  Duration? remaining;

  void reset() {
    _clock
      ..stop()
      ..reset();
    _origin = null;
    current = null;
    total = restored = 0;
    remaining = null;
  }

  void update(String message, double? value, {Duration? elapsed}) {
    final track = _track.firstMatch(message);
    if (track == null) {
      if (value != null && value >= .8) {
        current = null;
        remaining = null;
        _clock.stop();
      }
      return;
    }
    final number = int.tryParse(track[2]!);
    final count = int.tryParse(track[3]!);
    if (number == null || count == null || number < 1 || number > count) return;
    total = count;
    if (track[1] == 'Restored') {
      restored++;
      current = null;
      remaining = null;
      _origin = null;
      return;
    }
    current = number;
    if (value == null || !value.isFinite || value < .2 || value > .8) return;
    if (!_clock.isRunning) _clock.start();
    final now = elapsed ?? _clock.elapsed;
    if (_origin == null || value < _first) {
      _origin = now;
      _first = value;
      remaining = null;
      return;
    }
    final seconds = (now - _origin!).inSeconds;
    final delta = value - _first;
    if (seconds < 45 || delta < .0001) return;
    final estimate = seconds * (.8 - value) / delta;
    remaining = estimate > 0 && estimate < 7 * 86400
        ? Duration(seconds: estimate.ceil())
        : null;
  }

  String? get estimate {
    final time = remaining;
    if (time == null) return null;
    final minutes = (time.inSeconds / 60).ceil();
    final hours = minutes ~/ 60;
    final span = [
      if (hours > 0) '$hours hr',
      if (minutes % 60 != 0) '${minutes % 60} min',
    ].join(' ');
    return 'About $span of transcription left';
  }

  String? get status {
    final parts = [
      if (restored > 0)
        '$restored ${restored == 1 ? "track" : "tracks"} restored',
      ?estimate,
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }
}
