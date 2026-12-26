/// A long pause gets one short lead-in. Stay in the current recording and
/// the current chapter, even when a chapter begins halfway through a file.
int resumePosition({
  required int positionMs,
  required Duration pause,
  int chapterStartMs = 0,
  int? sentenceMs,
}) {
  if (pause < const Duration(seconds: 30)) return positionMs;
  final floor = chapterStartMs.clamp(0, positionMs);
  if (sentenceMs != null &&
      sentenceMs >= floor &&
      sentenceMs < positionMs &&
      positionMs - sentenceMs <= 10000) {
    return sentenceMs;
  }
  return (positionMs - 5000).clamp(floor, positionMs);
}
