import 'package:flutter/material.dart';

import 'listening.dart';
import 'reading_plan.dart';

String activityWhen(int at, {DateTime? now}) {
  if (at <= 0) return '';
  final current = now ?? DateTime.now();
  final saved = DateTime.fromMillisecondsSinceEpoch(at);
  final age = current.difference(saved);
  if (age.inMinutes < 1) return 'just now';
  if (age.inHours < 1) return '${age.inMinutes} min ago';
  if (age.inDays < 1) return '${age.inHours} hr ago';
  if (age.inDays == 1) return 'yesterday';
  return '${age.inDays} days ago';
}

class TextHandoff extends StatelessWidget {
  const TextHandoff({super.key, required this.plan, required this.onChoose});
  final VersionedPlan plan;
  final ValueChanged<bool> onChoose;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final when = activityWhen(plan.textSavedAt);
    final device = plan.textDevice ?? 'another device';
    return Material(
      color: theme.colorScheme.secondaryContainer,
      child: SafeArea(
        top: false,
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Continue from $device?',
                      style: theme.textTheme.titleSmall,
                    ),
                    Text(
                      [
                        plan.value.textPlace!.label,
                        if (when.isNotEmpty) when,
                      ].join(' · '),
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: () => onChoose(true),
                child: const Text('Continue'),
              ),
              IconButton(
                tooltip: 'Keep this place',
                onPressed: () => onChoose(false),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String readingEstimate(int minutes) => minutes < 1
    ? 'Less than a minute'
    : minutes < 60
    ? '$minutes min'
    : '${minutes ~/ 60} hr ${minutes % 60} min';

Future<int?> showReadingSession(
  BuildContext context, {
  required String title,
  required int elapsed,
  required int remaining,
  required int chapter,
  required int? wpm,
  required int rating,
  required int dailyGoal,
  required bool finishing,
  required bool allowFinish,
  required int percent,
}) {
  final theme = Theme.of(context);
  var stars = rating;
  var finish = finishing;
  final date = DateTime.now().add(
    Duration(
      days: dailyGoal > 0
          ? (remaining / dailyGoal).ceil().clamp(1, 36500) - 1
          : 0,
    ),
  );
  final formatted = MaterialLocalizations.of(context).formatMediumDate(date);
  return showModalBottomSheet<int>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 500),
    builder: (context) => StatefulBuilder(
      builder: (context, change) {
        Widget line(String name, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              Expanded(child: Text(name)),
              Flexible(
                child: Text(
                  value,
                  style: theme.textTheme.titleSmall,
                  textAlign: TextAlign.end,
                ),
              ),
            ],
          ),
        );
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  finish ? 'Finish book' : 'Reading session',
                  style: theme.textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontFamily: 'ReaderSerif',
                  ),
                ),
                const SizedBox(height: 16),
                LinearProgressIndicator(
                  value: finish ? 1 : percent / 100,
                  minHeight: 5,
                  borderRadius: BorderRadius.circular(8),
                ),
                const SizedBox(height: 12),
                line('Active reading', listeningDuration(elapsed)),
                if (!finish) ...[
                  line('Chapter left', '~${readingEstimate(chapter)}'),
                  line('Book left', '~${readingEstimate(remaining)}'),
                  if (wpm != null) line('Reading pace', '$wpm words/min'),
                  if (dailyGoal > 0 && remaining > 0)
                    line('At $dailyGoal min a day', formatted),
                  const SizedBox(height: 8),
                  Text(
                    wpm == null
                        ? 'Estimates adapt as you turn pages at your natural pace.'
                        : 'Based on your recent page turns and the text left in this book.',
                    style: theme.textTheme.bodySmall,
                  ),
                ] else ...[
                  const Divider(),
                  const Text('Your rating · optional'),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Row(
                      children: [
                        for (var i = 1; i <= 5; i++)
                          IconButton(
                            tooltip: '$i stars',
                            onPressed: () =>
                                change(() => stars = i == stars ? 0 : i),
                            icon: Icon(
                              stars >= i
                                  ? Icons.star_rounded
                                  : Icons.star_outline_rounded,
                              color: theme.colorScheme.tertiary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const Text(
                    'Save today’s finish date and keep both positions.',
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () =>
                      Navigator.of(context).pop(finish ? stars : null),
                  child: Text(finish ? 'Mark as finished' : 'Done'),
                ),
                if (allowFinish && !finish)
                  TextButton(
                    onPressed: () => change(() => finish = true),
                    child: const Text('Finish book'),
                  ),
                if (finish)
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Keep reading'),
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
