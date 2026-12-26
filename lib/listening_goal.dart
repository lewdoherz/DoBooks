import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'listening.dart';

Future<void> editListeningGoal(
  BuildContext context,
  ListeningLog log, {
  ActivityKind kind = ActivityKind.listening,
}) async {
  final minutes = await showModalBottomSheet<int>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 480),
    builder: (_) => _GoalEditor(current: log.target(kind), kind: kind),
  );
  if (minutes == null) return;
  await log.setTarget(kind, minutes);
}

class _GoalEditor extends StatefulWidget {
  const _GoalEditor({required this.current, required this.kind});
  final ActivityKind kind;
  final int current;
  @override
  State<_GoalEditor> createState() => _GoalEditorState();
}

class _GoalEditorState extends State<_GoalEditor> {
  late final value = TextEditingController(
    text: (widget.current == 0 ? 20 : widget.current).toString(),
  );
  @override
  void dispose() {
    value.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final n = int.tryParse(value.text) ?? 0;
    final valid = n >= 1 && n <= 1440;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          22,
          0,
          22,
          22 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Daily ${widget.kind.name} goal',
              style: theme.textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            Text(switch (widget.kind) {
              ActivityKind.listening => 'Choose how many minutes you want to listen each day. Playback speed won’t change the time you earn.',
              ActivityKind.reading => 'Include quiet reading and time following along with the audiobook.',
              ActivityKind.combined => 'Read, listen or follow along. Each minute of Read & Listen counts once.',
            }),
            const SizedBox(height: 18),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final preset in [10, 20, 30, 45, 60])
                  ChoiceChip(
                    label: Text('$preset min'),
                    selected: n == preset,
                    showCheckmark: false,
                    onSelected: (_) =>
                        setState(() => value.text = preset.toString()),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: value,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(4),
              ],
              decoration: InputDecoration(
                labelText: 'Minutes per day',
                border: const OutlineInputBorder(),
                errorText: valid ? null : 'Choose 1 to 1440 minutes',
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) {
                if (valid) Navigator.pop(context, n);
              },
            ),
            const SizedBox(height: 18),
            FilledButton(
              onPressed: valid ? () => Navigator.pop(context, n) : null,
              child: const Text('Save goal'),
            ),
            if (widget.current > 0)
              TextButton(
                onPressed: () => Navigator.pop(context, 0),
                child: const Text('Turn off goal'),
              ),
          ],
        ),
      ),
    );
  }
}

class GoalRing extends StatelessWidget {
  const GoalRing(
    this.log, {
    super.key,
    this.size = 42,
    this.kind = ActivityKind.listening,
  });
  final ActivityKind kind;
  final ListeningLog log;
  final double size;
  @override
  Widget build(BuildContext context) {
    final today = log.activityDay(DateTime.now(), kind),
        target = log.target(kind) * 60000;
    final colors = Theme.of(context).colorScheme;
    final complete = target > 0 && today >= target;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: CircularProgressIndicator(
              backgroundColor: colors.primary.withValues(alpha: .14),
              value: target == 0 ? 0 : (today / target).clamp(0.0, 1.0),
              strokeWidth: size * .09,
              strokeCap: StrokeCap.round,
            ),
          ),
          Icon(
            complete
                ? Icons.check_rounded
                : switch (kind) {
                    ActivityKind.combined => Icons.timelapse_rounded,
                    ActivityKind.reading => Icons.menu_book_rounded,
                    ActivityKind.listening => Icons.headphones_rounded,
                  },
            size: size * .54,
            color: colors.primary,
          ),
        ],
      ),
    );
  }
}

class GoalSummary extends StatelessWidget {
  const GoalSummary(this.log, {super.key});
  final ListeningLog log;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final now = DateTime.now(), ms = log.day(DateTime.now());
    final complete = log.goal > 0 && ms >= log.goal * 60000;
    final status = switch (log.status) {
      ListeningStatus.synced =>
        log.pendingGoal ? 'Goal waiting to sync' : 'Synced across devices',
      ListeningStatus.cached => 'Saved on this device · Sync will retry',
      ListeningStatus.unavailable =>
        'Local history · Connect to a 0.17 library with sync enabled',
      ListeningStatus.local => 'On this device',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const SizedBox(width: 4),
            GoalRing(log, size: 50),
            const SizedBox(width: 17),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    complete ? 'Goal reached today' : 'Daily listening goal',
                    style: theme.textTheme.titleMedium,
                  ),
                  Text(
                    log.goal == 0
                        ? 'Set a daily target in minutes.'
                        : '${ms ~/ 60000} of ${log.goal} min today · ${log.goalDays(now)}/7 days on target',
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
            IconButton.filledTonal(
              tooltip: log.goal == 0 ? 'Set goal' : 'Edit goal',
              onPressed: () => editListeningGoal(context, log),
              icon: Icon(
                log.goal == 0 ? Icons.add_rounded : Icons.edit_outlined,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          status,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (log.goalConflict)
          const Text(
            'Another device changed the goal first. Review it here and edit again if needed.',
          ),
        const SizedBox(height: 20),
      ],
    );
  }
}
