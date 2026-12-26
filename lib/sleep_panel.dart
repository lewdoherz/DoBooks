import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

String sleepClock(DateTime deadline) {
  final seconds =
      ((deadline.difference(DateTime.now()).inMilliseconds + 999) ~/ 1000)
          .clamp(0, 86400);
  final mins = seconds ~/ 60;
  return '${mins >= 60 ? "${mins ~/ 60}:" : ""}${(mins % 60).toString().padLeft(2, "0")}:${(seconds % 60).toString().padLeft(2, "0")}';
}

enum SleepChoice { chapter, recording, cancel, extend, minutes }

typedef SleepRequest = ({SleepChoice choice, int minutes});

class SleepPanel extends StatefulWidget {
  const SleepPanel({
    super.key,
    required this.deadline,
    required this.boundary,
    required this.chapter,
    required this.recording,
  });
  final DateTime? deadline;
  final String? boundary;
  final bool chapter, recording;
  @override
  State<SleepPanel> createState() => _SleepPanelState();
}

class _SleepPanelState extends State<SleepPanel> {
  final custom = TextEditingController();
  bool invalid = false;
  Timer? tick;
  @override
  void initState() {
    super.initState();
    if (widget.deadline != null) {
      tick = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) return;
        if (!widget.deadline!.isAfter(DateTime.now())) t.cancel();
        setState(() {});
      });
    }
  }

  @override
  void dispose() {
    tick?.cancel();
    custom.dispose();
    super.dispose();
  }

  void select(SleepChoice choice, [int minutes = 0]) =>
      Navigator.pop<SleepRequest>(context, (choice: choice, minutes: minutes));
  void apply() {
    final n = int.tryParse(custom.text);
    if (n == null || n < 1 || n > 180) {
      setState(() => invalid = true);
      return;
    }
    select(SleepChoice.minutes, n);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final by = widget.deadline;
    final active = by != null && by.isAfter(DateTime.now());
    final status = active
        ? sleepClock(by)
        : widget.boundary ?? 'Pause playback after…';
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          22,
          0,
          22,
          18 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: colors.primaryContainer,
                  child: Icon(
                    Icons.bedtime_rounded,
                    color: colors.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Sleep timer', style: theme.textTheme.titleLarge),
                      Text(
                        status,
                        style: TextStyle(
                          fontSize: active ? 25 : 14,
                          fontWeight: active
                              ? FontWeight.bold
                              : FontWeight.normal,
                          color: colors.primary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
                if (active)
                  TextButton(
                    onPressed: () => select(SleepChoice.extend, 5),
                    child: const Text('+5 min'),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            LayoutBuilder(
              builder: (context, constraints) {
                final columns =
                    (constraints.maxWidth /
                            (46 + MediaQuery.textScalerOf(context).scale(38)))
                        .floor()
                        .clamp(1, 4);
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final n in [5, 10, 15, 20, 30, 45, 60, 90])
                      SizedBox(
                        width:
                            (constraints.maxWidth - (columns - 1) * 8) /
                            columns,
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                          ),
                          onPressed: () => select(SleepChoice.minutes, n),
                          child: Text('$n min'),
                        ),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    controller: custom,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(3),
                    ],
                    decoration: InputDecoration(
                      labelText: 'Custom minutes',
                      hintText: '1–180',
                      isDense: true,
                      border: const OutlineInputBorder(),
                      errorText: invalid ? 'Use 1 to 180 minutes' : null,
                    ),
                    onChanged: (_) {
                      if (invalid) setState(() => invalid = false);
                    },
                    onSubmitted: (_) => apply(),
                  ),
                ),
                const SizedBox(width: 12),
                FilledButton(onPressed: apply, child: const Text('Set timer')),
              ],
            ),
            const SizedBox(height: 12),
            if (widget.chapter)
              FilledButton.tonalIcon(
                onPressed: () => select(SleepChoice.chapter),
                icon: const Icon(Icons.bookmark_border_rounded),
                label: const Text('End of this chapter'),
              ),
            if (widget.chapter && widget.recording) const SizedBox(height: 8),
            if (widget.recording)
              FilledButton.tonalIcon(
                onPressed: () => select(SleepChoice.recording),
                icon: const Icon(Icons.queue_music_rounded),
                label: const Text('End of this recording'),
              ),
            if (active || widget.boundary != null)
              TextButton(
                onPressed: () => select(SleepChoice.cancel),
                child: const Text('Cancel timer'),
              ),
            const SizedBox(height: 8),
            Text(
              'Minute timers keep counting while paused. Chapter and recording timers follow playback.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
