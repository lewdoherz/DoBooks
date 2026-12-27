import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'appearance.dart';
import 'book.dart';
import 'timing_sample.dart';

String timingLabel(int ms) => ms == 0
    ? 'In sync · 0 ms'
    : '${ms.abs()} ms ${ms > 0 ? "later" : "earlier"}';

/// Audition with a separate player. Sampling never seeks the book, changes
/// its speed or publishes a new resume position.
Future<void> showTimingCalibration(
  BuildContext context,
  AppearanceController appearance, {
  ReaderBook? book,
  int track = 0,
  int position = 0,
}) async {
  final result = await showDialog<DisplayTiming>(
    context: context,
    builder: (_) => _TimingPanel(
      prefs: appearance.value,
      book: book,
      track: track,
      position: position,
    ),
  );
  if (result == null) return;
  try {
    await appearance.update(appearance.value.copyWith(timing: result));
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Timing applied for this session. Could not save it on this device.',
          ),
        ),
      );
    }
  }
}

class _TimingPanel extends StatefulWidget {
  const _TimingPanel({
    required this.prefs,
    required this.book,
    required this.track,
    required this.position,
  });
  final ReaderPreferences prefs;
  final ReaderBook? book;
  final int track, position;
  @override
  State<_TimingPanel> createState() => _TimingPanelState();
}

class _TimingPanelState extends State<_TimingPanel>
    with WidgetsBindingObserver {
  late DisplayTiming draft = widget.prefs.timing;
  String? get id => widget.book?.id;
  bool get custom => id != null && draft.books.containsKey(id);
  int get ms => draft.forBook(id);
  late bool wide = ms.abs() > 150;
  late final TimingSample audio = TimingSample(
    () {
      if (mounted) setState(() {});
    },
    (value) {
      if (mounted) setState(() => clock = value);
    },
    (error) {
      if (mounted) setState(() => failure = error);
    },
  );
  String? failure;
  int clock = 0;
  late final BookCue? anchor = _anchor();
  late final blocks = {for (final b in widget.book!.blocks) b.id: b};
  BookCue? _anchor() {
    final b = widget.book;
    if (b == null) return null;
    final index = b.cueIndexAtOrBefore(widget.track, widget.position);
    if (index >= 0) {
      final prior = b.cues[index];
      if (widget.position - prior.endMs < 1500 ||
          index + 1 == b.cues.length ||
          b.cues[index + 1].track != widget.track) {
        return prior;
      }
      return b.cues[index + 1];
    }
    return b.cues.where((c) => c.track == widget.track).firstOrNull;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      audio.stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    audio.stop(refresh: false);
    super.dispose();
  }

  void change(int value) => setState(() {
    draft = draft.adjust(value, book: custom ? id : null);
    if (ms.abs() > 150) wide = true;
  });

  void listen() {
    final book = widget.book!;
    final track = book.tracks[widget.track];
    final uri = book.mediaUris[track.path];
    final position = anchor!.startMs;
    clock = math.max(0, position - 1500);
    failure = null;
    audio.listen(
      uri == null ? book.resolve(track.path) : track.path,
      position,
      track.durationMs > 0 ? track.durationMs : position + 12000,
      stream: uri,
      intervalMs: 32,
    );
  }

  Widget excerpt(BuildContext context) {
    final b = widget.book!;
    final colors = Theme.of(context).colorScheme;
    final t = clock - ms; // The audition runs at normal speed.
    final i = b.cueIndexAtOrBefore(widget.track, t);
    final word = audio.playing && i >= 0 ? b.cues[i] : anchor!;
    final active = audio.playing && i >= 0 && t < word.endMs;
    final text = blocks[word.blockId]!.text;
    final style = TextStyle(
      fontSize: 20,
      fontFamily: widget.prefs.fontFamily,
      color: colors.onSurface,
      height: 1.5,
    );
    // Use complete neighbouring cues to avoid splitting a Unicode character.
    final index = audio.playing && i >= 0
        ? i
        : b.cueIndexAtOrBefore(widget.track, word.startMs);
    // Keep the words stationary while the marker moves. Never include a
    // different block, a different recording or a long unmatched section.
    final groupStart = index - index % 5;
    int start = word.start, end = word.end;
    for (int j = index - 1; j >= groupStart; j--) {
      final c = b.cues[j];
      if (c.blockId != word.blockId ||
          c.track != word.track ||
          c.start >= start ||
          end - c.start > 80) {
        break;
      }
      start = c.start;
    }
    for (int j = index + 1; j < math.min(groupStart + 5, b.cues.length); j++) {
      final c = b.cues[j];
      if (c.blockId != word.blockId ||
          c.track != word.track ||
          c.end <= end ||
          c.end - start > 80) {
        break;
      }
      end = c.end;
    }
    return ExcludeSemantics(
      child: Container(
        constraints: BoxConstraints(
          minHeight: MediaQuery.textScalerOf(context).scale(20) * 3 + 20,
        ),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: widget.prefs.passageColor(colors),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text.rich(
          TextSpan(
            style: style,
            children: [
              TextSpan(text: text.substring(start, word.start)),
              TextSpan(
                text: text.substring(word.start, word.end),
                style: active || !audio.playing
                    ? widget.prefs.dualAccent(style, colors)
                    : style,
              ),
              TextSpan(text: text.substring(word.end, end)),
            ],
          ),
          textAlign: TextAlign.center,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final max = wide ? 1000.0 : 150.0;
    final theme = Theme.of(context);
    return AlertDialog(
      insetPadding: const EdgeInsets.all(12),
      scrollable: true,
      title: const Text('Highlight timing'),
      content: SizedBox(
        width: 424,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Only on this device',
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'If the highlight arrives before you hear the word, move it later. Audio and saved positions stay unchanged.',
            ),
            if (anchor != null) ...[
              const SizedBox(height: 16),
              excerpt(context),
              TextButton.icon(
                onPressed: listen,
                icon: Icon(
                  audio.playing ? Icons.stop_rounded : Icons.play_arrow_rounded,
                ),
                label: Text(
                  audio.playing ? 'Stop sample' : 'Replay sample at 1×',
                ),
              ),
              if (failure != null)
                Text(
                  failure!,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
            ] else if (id != null)
              const Text('Choose a track with timed words to hear a sample.'),
            const SizedBox(height: 12),
            Center(
              child: Text(timingLabel(ms), style: theme.textTheme.titleMedium),
            ),
            Row(
              children: [
                IconButton(
                  onPressed: ms <= -1000 ? null : () => change(ms - 25),
                  tooltip: '25 ms earlier',
                  icon: const Icon(Icons.remove),
                ),
                Expanded(
                  child: Slider(
                    value: ms.toDouble().clamp(-max, max),
                    min: -max,
                    max: max,
                    divisions: (max * 2 / 25).round(),
                    onChanged: (v) => change(v.round()),
                    semanticFormatterCallback: (v) => timingLabel(v.round()),
                  ),
                ),
                IconButton(
                  onPressed: ms >= 1000 ? null : () => change(ms + 25),
                  tooltip: '25 ms later',
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Earlier', style: theme.textTheme.bodySmall),
                Text('Later', style: theme.textTheme.bodySmall),
              ],
            ),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              children: [
                TextButton(
                  onPressed: wide && ms.abs() > 150
                      ? null
                      : () => setState(() => wide = !wide),
                  child: Text(wide ? 'Fine range · ±150 ms' : 'Extend to ±1 s'),
                ),
                TextButton(
                  onPressed: ms == 0 ? null : () => change(0),
                  child: const Text('Reset'),
                ),
              ],
            ),
            if (id != null)
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Only this book'),
                subtitle: Text(
                  'Device default · ${timingLabel(draft.deviceMs)}',
                ),
                value: custom,
                onChanged: (value) => setState(() {
                  draft = value
                      ? widget.prefs.timing.adjust(ms, book: id)
                      : draft.inherit(id!);
                  if (ms.abs() > 150) wide = true;
                }),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, draft),
          child: const Text('Apply'),
        ),
      ],
    );
  }
}
