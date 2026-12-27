import 'dart:async';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';

import 'alignment_review.dart';

/// A disposable audition player never opens a reader or writes progress.
class AlignmentPage extends StatefulWidget {
  const AlignmentPage(
    this.review, {
    super.key,
    required this.paths,
    this.approve,
    this.canPlay = true,
  });
  final AlignmentReview review;
  final List<String> paths;
  final bool canPlay;
  final Future<void> Function()? approve;
  @override
  State<AlignmentPage> createState() => _AlignmentPageState();
}

class _AlignmentPageState extends State<AlignmentPage>
    with WidgetsBindingObserver {
  AlignmentReview get r => widget.review;
  int index = 0, position = 0;
  TrackReview get track => r.tracks[index];
  int get duration => math.max(track.track.durationMs, 1);
  AudioPlayer? player;
  Timer? timer;
  bool busy = false;
  String? error;
  final scroll = ScrollController();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    index = r.tracks.indexWhere((t) => t.flagged).clamp(0, r.tracks.length - 1);
    position = track.cues.firstOrNull?.startMs.clamp(0, duration) ?? 0;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    scroll.dispose();
    stop(refresh: false);
    super.dispose();
  }

  void stop({bool refresh = true}) {
    timer?.cancel();
    final p = player;
    player = null;
    if (p != null) unawaited(p.dispose().catchError((Object _) {}));
    if (refresh && mounted) setState(() {});
  }

  void jump(int value) {
    stop();
    setState(() {
      position = value.clamp(0, duration);
      error = null;
    });
  }

  Future<void> listen() async {
    if (player != null) {
      stop();
      return;
    }
    final path = widget.paths[index];
    final start = math.max(0, position - 1500);
    try {
      final p = player = AudioPlayer();
      p.positionUpdater = TimerPositionUpdater(
        interval: const Duration(milliseconds: 70),
        getPosition: p.getCurrentPosition,
      );
      setState(() => error = null);
      p.onPositionChanged.listen((d) {
        if (!mounted || p != player) return;
        if (d.inMilliseconds >= start + 12000) {
          stop();
          return;
        }
        setState(() => position = d.inMilliseconds.clamp(0, duration));
      });
      p.onPlayerComplete.listen((_) {
        if (p == player) stop();
      });
      await p.setReleaseMode(ReleaseMode.stop);
      if (p != player) return;
      await p.setSource(DeviceFileSource(path));
      if (p != player) return;
      if (start > 0) await p.seek(Duration(milliseconds: start));
      if (p != player) return;
      await p.resume();
      if (p != player) return;
      timer = Timer(const Duration(seconds: 13), stop);
    } catch (_) {
      if (mounted) {
        stop();
        setState(
          () => error =
              'Could not play this sample. Check the original recording.',
        );
      }
    }
  }

  Future<void> approve() async {
    stop();
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.approve!();
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = e is FormatException
              ? e.message
              : 'Import failed. Check storage and try again.';
          busy = false;
        });
      }
    }
  }

  Widget passage(ThemeData t) {
    final i = track.near(position);
    if (i < 0) return const Text('No words have timing on this recording.');
    final cue = track.cues[i], line = r.text[track.cues[i].blockId]!;
    final before = line.substring(0, cue.start),
        after = line.substring(cue.end);
    final active = position >= cue.startMs && position < cue.endMs;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: before.length > 95
                ? '…${before.substring(before.length - 95)}'
                : before,
          ),
          TextSpan(
            text: line.substring(cue.start, cue.end),
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: active ? t.colorScheme.onPrimary : t.colorScheme.primary,
              backgroundColor: active ? t.colorScheme.primary : null,
            ),
          ),
          TextSpan(
            text: after.length > 120 ? '${after.substring(0, 120)}…' : after,
          ),
        ],
      ),
      style: t.textTheme.titleMedium?.copyWith(
        fontFamily: 'ReaderSerif',
        fontSize: 20,
        height: 1.35,
      ),
    );
  }

  Widget timeline(ThemeData t) {
    final c = t.colorScheme;
    return Material(
      color: c.surfaceContainerLow,
      borderRadius: BorderRadius.circular(22),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Track ${index + 1}   ·   ${track.track.title}',
              style: t.textTheme.titleMedium,
            ),
            Text(
              '${track.cues.length} timings   ·   ${reviewTime(duration)}',
              style: t.textTheme.bodySmall,
            ),
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: CustomPaint(
                painter: _Coverage(track, c),
                size: const Size(double.infinity, 28),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '${track.gaps.length} gaps of 15 seconds or more',
              style: t.textTheme.bodySmall,
            ),
            Slider(
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 2),
              max: duration.toDouble(),
              value: position.toDouble(),
              onChanged: (v) => jump(v.round()),
              semanticFormatterCallback: (v) => reviewTime(v.round()),
            ),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton.icon(
                  onPressed: widget.canPlay ? listen : null,
                  icon: Icon(
                    player == null
                        ? Icons.play_arrow_rounded
                        : Icons.stop_rounded,
                  ),
                  label: Text(player == null ? 'Listen to sample' : 'Stop'),
                ),
                Text(reviewTime(position), style: t.textTheme.labelLarge),
              ],
            ),
            if (!widget.canPlay)
              const Text(
                'Source files unavailable or changed. Playback is disabled.',
              ),
            const SizedBox(height: 14),
            passage(t),
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              children: [
                for (final part in [
                  ('Start', 0),
                  ('Middle', duration ~/ 2),
                  ('End', math.max(0, duration - 10000)),
                ])
                  ActionChip(
                    label: Text(part.$1),
                    onPressed: () => jump(part.$2),
                  ),
              ],
            ),
            if (track.gaps.isNotEmpty) ...[
              const Divider(height: 26),
              Text('Longest gaps', style: t.textTheme.titleSmall),
              Wrap(
                spacing: 6,
                children: [
                  for (final gap in track.gaps.take(6))
                    ActionChip(
                      label: Text(
                        '${reviewTime(gap.start)}  ·  ${reviewTime(gap.length)} long',
                      ),
                      onPressed: () => jump(gap.start),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget tracks(ThemeData t) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('Recordings', style: t.textTheme.titleMedium),
      const SizedBox(height: 10),
      SizedBox(
        height: math.min(420, 100.0 * r.tracks.length),
        child: ListView.builder(
          primary: false,
          itemCount: r.tracks.length,
          itemBuilder: (context, i) {
            final row = r.tracks[i];
            return ListTile(
              selected: index == i,
              selectedTileColor: t.colorScheme.secondaryContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              leading: Icon(
                row.flagged ? Icons.flag_outlined : Icons.graphic_eq_rounded,
              ),
              title: Text(
                row.track.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                row.cues.isEmpty
                    ? 'No timings'
                    : '${row.cues.length} timings · ${row.gaps.length} long gaps',
              ),
              onTap: () {
                index = i;
                jump(track.cues.firstOrNull?.startMs ?? 0);
                if (MediaQuery.sizeOf(context).width < 880 &&
                    scroll.hasClients) {
                  scroll.jumpTo(0);
                }
              },
            );
          },
        ),
      ),
    ],
  );
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context), c = t.colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= 880;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(title: const Text('Alignment review')),
        bottomNavigationBar: widget.approve == null && error == null
            ? null
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (error != null)
                        Text(error!, style: TextStyle(color: c.error)),
                      if (busy)
                        const LinearProgressIndicator()
                      else if (widget.approve != null)
                        FilledButton.icon(
                          onPressed: r.book.cues.isEmpty ? null : approve,
                          icon: const Icon(Icons.library_add_outlined),
                          label: const Text('Approve & import'),
                        ),
                    ],
                  ),
                ),
              ),
        body: IgnorePointer(
          ignoring: busy,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: ListView(
                controller: scroll,
                padding: EdgeInsets.all(wide ? 28 : 16),
                children: [
                  Text(
                    r.book.title,
                    style: t.textTheme.headlineMedium?.copyWith(
                      fontFamily: 'ReaderSerif',
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    r.metric,
                    style: t.textTheme.titleMedium?.copyWith(color: c.primary),
                  ),
                  Text(
                    '${r.summary}. Match counts cannot measure timing accuracy. Gaps can include silence, music or credits.',
                  ),
                  if (r.book.cues.isEmpty)
                    Text(
                      'Prepare again before importing.',
                      style: TextStyle(color: c.error),
                    ),
                  if (r.warnings.isNotEmpty)
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      leading: const Icon(Icons.info_outline_rounded),
                      title: Text('Preparation notes (${r.warnings.length})'),
                      children: [
                        for (final w in r.warnings) ListTile(title: Text(w)),
                      ],
                    ),
                  const SizedBox(height: 18),
                  if (wide)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(flex: 3, child: timeline(t)),
                        const SizedBox(width: 32),
                        Expanded(flex: 2, child: tracks(t)),
                      ],
                    )
                  else ...[
                    timeline(t),
                    const SizedBox(height: 22),
                    tracks(t),
                  ],
                  const SizedBox(height: 16),
                  const Text(
                    'Samples play up to 12 seconds of the original recordings. Your reading and listening positions stay unchanged.',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Coverage extends CustomPainter {
  final TrackReview row;
  final ColorScheme colors;
  _Coverage(this.row, this.colors);
  @override
  void paint(Canvas canvas, Size size) {
    final factor = size.width / math.max(1, row.track.durationMs);
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = colors.primary.withValues(alpha: .14),
    );
    final gapPaint = Paint()..color = colors.tertiary.withValues(alpha: .5);
    for (final gap in row.gaps) {
      canvas.drawRect(
        Rect.fromLTRB(gap.start * factor, 0, gap.end * factor, size.height),
        gapPaint,
      );
    }
    final bars = Paint()..color = colors.primary;
    int last = -1;
    for (final cue in row.cues) {
      final x = (cue.startMs * factor).floor();
      if (x == last) continue;
      last = x;
      canvas.drawRect(
        Rect.fromLTRB(
          x.toDouble(),
          3,
          math.max(x + 1.0, cue.endMs * factor),
          size.height - 3,
        ),
        bars,
      );
    }
  }

  @override
  bool shouldRepaint(_Coverage old) => old.row != row || old.colors != colors;
}
