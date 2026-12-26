import 'package:flutter/material.dart';

import 'appearance.dart';
import 'bookshelf.dart';
import 'reading_plan.dart';
import 'unified_shelf.dart';

IconData statusIcon(ReadingStatus state) => switch (state) {
  ReadingStatus.automatic => Icons.auto_awesome_outlined,
  ReadingStatus.want => Icons.bookmark_add_outlined,
  ReadingStatus.reading => Icons.menu_book_rounded,
  ReadingStatus.hold => Icons.pause_circle_outline,
  ReadingStatus.finished => Icons.check_circle_outline,
  ReadingStatus.abandoned => Icons.stop_circle_outlined,
};

Future<void> showReadingStatus(
  BuildContext context,
  UnifiedShelf shelf,
  ShelfItem book,
) async {
  final conflict = book.planRecord.conflict;
  if (conflict != null) {
    String summary(ReadingPlan plan) => [
      plan.status.label,
      if (plan.textPlace case final place?)
        '${place.label} · paragraph ${place.block + 1}, character ${place.offset + 1}',
      if (plan.rank != null) 'In Up Next',
      if (plan.rating > 0) '${plan.rating} stars',
    ].join(' · ');
    final choice = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Which changes should we keep?'),
        content: Text(
          'This device\n${summary(book.plan)}\n\nOnline library\n${summary(conflict.value)}\n\nYour playback position stays the same.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Use online'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Keep this device'),
          ),
        ],
      ),
    );
    if (choice != null) {
      await shelf.changePlan(book, (p) => p, keepHere: choice);
    }
    return;
  }
  var state = book.plan.status;
  var rating = book.plan.rating;
  final result = await showModalBottomSheet<({ReadingStatus state, int rating})>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (sheet) => StatefulBuilder(
      builder: (ctx, update) {
        final theme = Theme.of(ctx);
        final dates = book.plan.completions.reversed;
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 0, 22, 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  book.title,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontFamily: 'ReaderSerif',
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 16),
                Text('Reading status', style: theme.textTheme.titleMedium),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final option in ReadingStatus.values)
                      ChoiceChip(
                        label: Text(option.label),
                        avatar: Icon(statusIcon(option), size: 18),
                        selected: state == option,
                        showCheckmark: false,
                        onSelected: (_) => update(() => state = option),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Your saved place will stay at the same position.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 18),
                Text('Your rating', style: theme.textTheme.titleMedium),
                Row(
                  children: [
                    for (int n = 1; n <= 5; n++)
                      Flexible(
                        child: IconButton(
                          tooltip: '$n of 5 stars',
                          isSelected: n <= rating,
                          icon: Icon(
                            n <= rating
                                ? Icons.star_rounded
                                : Icons.star_outline_rounded,
                            color: n <= rating
                                ? theme.colorScheme.primary
                                : theme.colorScheme.outline,
                          ),
                          iconSize: 30,
                          onPressed: () =>
                              update(() => rating = n == rating ? 0 : n),
                        ),
                      ),
                  ],
                ),
                if (dates.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Finished ${dates.length} ${dates.length == 1 ? "time" : "times"}',
                    style: theme.textTheme.titleSmall,
                  ),
                  Text(
                    dates
                        .take(5)
                        .map(
                          (d) => MaterialLocalizations.of(ctx).formatMediumDate(
                            DateTime.fromMillisecondsSinceEpoch(d),
                          ),
                        )
                        .join('  ·  '),
                  ),
                ],
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: () =>
                      Navigator.pop(ctx, (state: state, rating: rating)),
                  child: const Text('Save reading status'),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
  if (result != null) {
    await shelf.changePlan(
      book,
      (p) => p.mark(result.state).rate(result.rating),
    );
  }
}

class QueuePage extends StatefulWidget {
  const QueuePage({
    super.key,
    required this.shelf,
    required this.appearance,
    this.miniPlayer,
    this.current,
  });
  final UnifiedShelf shelf;
  final AppearanceController appearance;
  final Widget? miniPlayer;
  final ShelfItem? current;
  @override
  State<QueuePage> createState() => _QueuePageState();
}

class _QueuePageState extends State<QueuePage> {
  bool busy = false;
  String search = '';
  Future<void> _save(Future<void> Function() edit) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await edit();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is FormatException
                  ? e.message
                  : 'Could not save. Check device storage.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final shelf = widget.shelf;
    final queue = shelf.queue;
    final theme = Theme.of(context);
    final settings = widget.appearance.value;
    final available = shelf.items
        .where(
          (b) =>
              b.canPlan &&
              !b.queued &&
              !b.finished &&
              b.id != widget.current?.id &&
              b.readingStatus != ReadingStatus.abandoned &&
              '${b.title} ${b.author} ${b.details.series}'
                  .toLowerCase()
                  .contains(search),
        )
        .toList();
    final tight = MediaQuery.sizeOf(context).width < 480;
    Widget title(ShelfItem b) => Text(
      b.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.titleMedium?.copyWith(
        fontFamily: 'ReaderSerif',
        fontWeight: FontWeight.bold,
      ),
    );
    Widget cover(ShelfItem b) => SizedBox(
      width: 38,
      height: 54,
      child: FittedBox(child: ShelfCover(book: b)),
    );
    Widget entry(int i) {
      final b = queue[i];
      return ListTile(
        key: ValueKey('queued-${b.key}'),
        contentPadding: EdgeInsets.zero,
        leading: tight ? Text('${i + 1}') : cover(b),
        title: title(b),
        subtitle: Text(
          b.planRecord.conflict != null
              ? 'Review changes'
              : b.readingStatus == ReadingStatus.hold
              ? 'On hold'
              : b.author,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        onTap: busy ? null : () => Navigator.pop(context, b),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (b.planRecord.conflict != null)
              IconButton(
                tooltip: 'Review changes',
                onPressed: busy
                    ? null
                    : () => _save(() => showReadingStatus(context, shelf, b)),
                icon: const Icon(Icons.sync_problem),
              ),
            if (queue.length > 1) ...[
              IconButton(
                tooltip: 'Move earlier',
                onPressed: busy || i == 0
                    ? null
                    : () => _save(() => shelf.move(b, i - 1)),
                icon: const Icon(Icons.keyboard_arrow_up_rounded),
              ),
              IconButton(
                tooltip: 'Move later',
                onPressed: busy || i == queue.length - 1
                    ? null
                    : () => _save(() => shelf.move(b, i + 1)),
                icon: const Icon(Icons.keyboard_arrow_down_rounded),
              ),
            ],
            IconButton(
              tooltip: 'Remove from Up Next',
              onPressed: busy ? null : () => _save(() => shelf.move(b, null)),
              icon: const Icon(Icons.remove_circle_outline_rounded),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Up Next')),
      bottomNavigationBar: widget.miniPlayer,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 740),
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(18, 6, 18, 28),
              itemCount: 2 + queue.length + available.length,
              itemBuilder: (ctx, index) {
                if (index == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Material(
                        color: theme.colorScheme.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(20),
                        child: Column(
                          children: [
                            SwitchListTile(
                              title: const Text('Autoplay next book'),
                              subtitle: const Text(
                                'Play the queue first, then the next numbered volume. Sleep timers take priority.',
                              ),
                              value: settings.autoplayNext,
                              onChanged: busy
                                  ? null
                                  : (v) => _save(
                                      () => widget.appearance.update(
                                        settings.copyWith(autoplayNext: v),
                                      ),
                                    ),
                            ),
                            SwitchListTile(
                              title: const Text('Download the next book'),
                              subtitle: const Text(
                                'Choose how many books to keep ahead in Offline library → Storage.',
                              ),
                              value: settings.downloadNext,
                              onChanged: busy
                                  ? null
                                  : (v) => _save(
                                      () => widget.appearance.update(
                                        settings.copyWith(downloadNext: v),
                                      ),
                                    ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 22),
                      Text(
                        'Listening order',
                        style: theme.textTheme.titleLarge,
                      ),
                      if (queue.isEmpty)
                        const Padding(
                          padding: EdgeInsets.only(top: 10),
                          child: Text(
                            'Add books below or let DoBooks suggest the next volume in your series.',
                          ),
                        ),
                    ],
                  );
                }
                if (index <= queue.length) return entry(index - 1);
                if (index == queue.length + 1) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Divider(height: 36),
                      Text(
                        'Add from your library',
                        style: theme.textTheme.titleLarge,
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        decoration: const InputDecoration(
                          hintText: 'Find a book or series',
                          prefixIcon: Icon(Icons.search),
                        ),
                        onChanged: (v) =>
                            setState(() => search = v.trim().toLowerCase()),
                      ),
                      if (available.isEmpty)
                        const Padding(
                          padding: EdgeInsets.only(top: 18),
                          child: Text('No more matching books.'),
                        ),
                    ],
                  );
                }
                final b = available[index - 2 - queue.length];
                return ListTile(
                  leading: cover(b),
                  title: title(b),
                  contentPadding: EdgeInsets.zero,
                  subtitle: Text(
                    b.details.seriesLabel.isEmpty
                        ? b.author
                        : b.details.seriesLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: IconButton(
                    tooltip: 'Add to Up Next',
                    icon: const Icon(Icons.add_circle_outline_rounded),
                    onPressed: busy
                        ? null
                        : () => _save(() => shelf.move(b, queue.length)),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
