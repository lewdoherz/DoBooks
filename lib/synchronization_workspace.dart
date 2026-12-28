import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'alignment_page.dart';
import 'book.dart';
import 'bookshelf.dart';
import 'editions.dart';
import 'import_queue.dart';
import 'linked_preparation.dart';
import 'preparation.dart';
import 'preparation_queue.dart';
import 'unified_shelf.dart';

class BatchChoice {
  BatchChoice.pair(this.text, this.audio) : job = null;
  BatchChoice.files(this.job) : text = null, audio = null;
  final ShelfItem? text, audio;
  final ImportJob? job;
  String get title => text?.title ?? job!.group.title;
  String get caption => job != null
      ? 'Imports  ·  ${job!.group.files.length - 1} recordings'
      : [
          if (text!.author.isNotEmpty) text!.author,
          audio!.title,
          if (audio!.details.narrator.isNotEmpty) audio!.details.narrator,
          '${audio!.local!.tracks.length} recordings',
        ].join(' · ');

  static List<BatchChoice> collect(UnifiedShelf shelf, ImportQueue imports) {
    final groups = <String, List<ShelfItem>>{};
    for (final b in shelf.items) {
      if (b.group != null && LinkedPreparation.available(b)) {
        (groups[b.group!] ??= []).add(b);
      }
    }
    return [
      for (final list in groups.values)
        for (final a in list.where((b) => b.format == BookFormat.ebook))
          for (final b in list.where(
            (b) => b.format == BookFormat.audiobook && b.id != a.id,
          ))
            BatchChoice.pair(a, b),
      for (final job in imports.jobs)
        if (job.editable &&
            job.group.pair &&
            job.group.files.skip(1).every((f) => f.audio))
          BatchChoice.files(job),
    ];
  }

  Future<PreparationInput> resolve() async {
    if (job case final j?) {
      if (!j.editable ||
          !j.group.pair ||
          !j.group.files.every((f) => f.current)) {
        throw const FormatException('An import changed. Scan the files again.');
      }
      return PreparationInput(title, List.of(j.group.files), fromImports: true);
    }
    return PreparationInput.installed(
      await LinkedPreparation.select(text!, audio!),
    );
  }
}

class PreparationStrip extends StatelessWidget {
  const PreparationStrip(this.queue, this.open, {super.key});
  final PreparationQueue queue;
  final VoidCallback? open;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: queue,
    builder: (context, _) {
      final review = queue.count(PreparationState.review),
          waiting = queue.count(PreparationState.waiting),
          failed = queue.count(PreparationState.failed);
      final active = queue.active;
      if (active == null &&
          review + waiting + failed == 0 &&
          queue.storageError == null) {
        return const SizedBox.shrink();
      }
      final summary = [
        if (active != null) ...[
          active.input.title,
          if (active.pace.current case final n?)
            'Track $n/${active.pace.total}',
          if (active.fraction case final progress?)
            '${(100 * progress).toStringAsFixed(1)}%',
          ?active.pace.estimate,
        ],
        if (waiting > 0) '$waiting ${queue.paused ? "paused" : "waiting"}',
        if (review > 0) '$review to review',
        if (failed > 0) '$failed failed',
      ];
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
        child: Material(
          clipBehavior: Clip.antiAlias,
          borderRadius: BorderRadius.circular(18),
          color: Theme.of(context).colorScheme.secondaryContainer,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                onTap: open,
                leading: const Icon(Icons.graphic_eq_rounded),
                title: const Text('Synchronization'),
                subtitle: Text(
                  queue.storageError ?? summary.join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
              ),
              if (active != null)
                LinearProgressIndicator(value: active.fraction),
            ],
          ),
        ),
      );
    },
  );
}

enum _View {
  all('All jobs'),
  active('In queue'),
  review('To review'),
  issues('Needs attention'),
  done('Imported');

  const _View(this.label);
  final String label;
  bool includes(PreparationJob j) => switch (this) {
    all => true,
    active => j.active,
    review => j.state == PreparationState.review,
    issues => j.retryable,
    done => j.state == PreparationState.imported,
  };
}

class SynchronizationWorkspace extends StatefulWidget {
  const SynchronizationWorkspace({
    super.key,
    this.correct,
    required this.queue,
    required this.shelf,
    required this.imports,
    required this.refresh,
  });
  final Future<void> Function(ShelfItem)? correct;
  final PreparationQueue queue;
  final UnifiedShelf shelf;
  final ImportQueue imports;
  final Future<void> Function() refresh;
  @override
  State<SynchronizationWorkspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<SynchronizationWorkspace> {
  PreparationQueue get q => widget.queue;
  _View filter = _View.all;
  bool busy = false;
  String? notice;

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      await action();
    } catch (e) {
      notice = e is FormatException ? e.message : 'Could not complete this operation. Check the source files and storage.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> setup(List<PreparationInput> batch) async {
    final n = await Navigator.push<int>(
      context,
      MaterialPageRoute(
        builder: (_) => PreparationScreen(queue: q, batch: batch),
      ),
    );
    if (n != null) {
      filter = _View.all;
      notice =
          'Added $n ${n == 1 ? "book" : "books"}.${q.paused ? " Resume when ready." : ""}';
    }
  }

  Future<void> chooseInstalled() async {
    final books = widget.shelf.items
        .where((b) => b.local?.format == BookFormat.paired)
        .toList();
    if (books.isEmpty) {
      notice = 'Install a Read & Listen edition before correcting its timing.';
      return;
    }
    String query = '';
    final result = await showDialog<ShelfItem>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          final shown = books
              .where(
                (b) => '${b.title} ${b.author}'.toLowerCase().contains(query),
              )
              .toList();
          return AlertDialog(
            title: const Text('Correct timing'),
            content: SizedBox(
              width: 580,
              height: 460,
              child: Column(
                children: [
                  TextField(
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Book or author',
                    ),
                    onChanged: (s) =>
                        refresh(() => query = s.trim().toLowerCase()),
                  ),
                  Expanded(
                    child: ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (ctx, i) {
                        final b = shown[i];
                        return ListTile(
                          title: Text(b.title),
                          subtitle: Text('${b.editionInfo}\n${b.id}'),
                          leading: SizedBox(
                            width: 38,
                            child: FittedBox(child: ShelfCover(book: b)),
                          ),
                          onTap: () => Navigator.pop(ctx, b),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
    if (result != null && mounted) await widget.correct!(result);
  }

  Future<void> choose() async {
    final options = BatchChoice.collect(widget.shelf, widget.imports);
    if (options.isEmpty) {
      notice = 'Link a fully downloaded ebook and audiobook, or add a possible pair in Imports.';
      return;
    }
    final selected = <BatchChoice>{};
    String query = '';
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) {
          final shown = options
              .where(
                (b) => '${b.title} ${b.caption}'.toLowerCase().contains(query),
              )
              .toList();
          return AlertDialog(
            title: const Text('Choose book pairs'),
            content: SizedBox(
              width: 650,
              height: 460,
              child: Column(
                children: [
                  TextField(
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Book, author or narrator',
                    ),
                    onChanged: (s) =>
                        refresh(() => query = s.trim().toLowerCase()),
                  ),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      TextButton(
                        onPressed: () => refresh(() => selected.addAll(shown)),
                        child: const Text('Select shown'),
                      ),
                      TextButton(
                        onPressed: () => refresh(selected.clear),
                        child: const Text('Clear all'),
                      ),
                      Text('${selected.length} selected'),
                    ],
                  ),
                  Expanded(
                    child: ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (context, i) {
                        final b = shown[i];
                        return CheckboxListTile(
                          value: selected.contains(b),
                          onChanged: (v) => refresh(() {
                            if (v == true) {
                              selected.add(b);
                            } else {
                              selected.remove(b);
                            }
                          }),
                          secondary: b.text == null
                              ? const Icon(Icons.folder_copy_outlined)
                              : SizedBox(
                                  width: 38,
                                  child: FittedBox(
                                    child: ShelfCover(book: b.text!),
                                  ),
                                ),
                          title: Text(b.title),
                          subtitle: Text(
                            [
                              b.caption,
                              if (b.text != null)
                                '${b.text!.id}  /  ${b.audio!.id}'
                              else
                                b.job!.group.files.first.path,
                            ].join('\n'),
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      },
                    ),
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
                onPressed: selected.isEmpty
                    ? null
                    : () => Navigator.pop(context, true),
                child: const Text('Choose settings'),
              ),
            ],
          );
        },
      ),
    );
    if (result != true || !mounted) return;
    final inputs = <PreparationInput>[];
    for (final pair in selected) {
      inputs.add(await pair.resolve());
    }
    if (mounted) await setup(inputs);
  }

  Future<void> approve(PreparationJob job) async {
    final shelf = widget.shelf;
    final pair = await job.input.resolve(shelf);
    if (job.bookId == null) {
      throw const FormatException('Review the output again.');
    }
    final imported = await shelf.library.importPackage(
      q.output(job).path,
      expectedBookId: job.bookId,
      beforeCommit: () => q.verify(job),
    );
    await widget.refresh();
    final added = shelf.items
        .where((b) => b.local != null && b.id == imported.id)
        .firstOrNull;
    if (added == null) {
      throw const FormatException(
        'Book installed. Reload the shelf and try linking again.',
      );
    }
    if (pair != null && added.group != pair.group) {
      await pair.attach(shelf, added);
    }
    if (job.input.fromImports) {
      for (final j in widget.imports.jobs) {
        if (!j.editable || !j.group.pair) continue;
        final f = j.group.files, original = job.input.files;
        if (f.length == original.length &&
            f.indexed.every(
              (e) =>
                  e.$2.key == original[e.$1].key &&
                  e.$2.stamp == original[e.$1].stamp,
            )) {
          j.status = ImportStatus.done;
          j.bookId = imported.id;
          await widget.imports.persist();
          break;
        }
      }
    }
    await q.imported(job);
    notice = 'Added ${job.input.title} locally. Use Transfers to publish it.';
    filter = _View.all;
  }

  Future<void> review(PreparationJob job) async {
    final result = await q.review(job);
    if (!mounted) return;
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => AlignmentPage(
          result,
          paths: job.input.recordings,
          canPlay: job.input.current,
          approve: () => approve(job),
        ),
      ),
    );
  }

  Future<void> export(PreparationJob job) async {
    final folder = await FilePicker.getDirectoryPath(
      dialogTitle: 'Save a copy of the approved book',
    );
    if (folder == null) return;
    final source = q.output(job);
    final stem = String.fromCharCodes(
      job.input.title
          .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), ' ')
          .runes
          .take(70),
    );
    final target = File(
      p.join(folder, 'DoBooks - $stem (${job.id.substring(0, 6)}).abook'),
    );
    await target.create(exclusive: true);
    try {
      await source.openRead().pipe(target.openWrite());
    } catch (_) {
      await target.delete();
      rethrow;
    }
    notice = 'Saved ${target.path}';
  }

  Future<void> remove(PreparationJob j) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove job?'),
        content: Text(
          'Remove “${j.input.title}” and its workspace file. Your original files and installed books stay on the shelf.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Keep'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (yes == true) await q.remove(j);
  }

  Widget jobCard(PreparationJob j) {
    final t = Theme.of(context), c = t.colorScheme;
    final b = widget.shelf.items
        .where((b) => b.id == j.input.textId)
        .firstOrNull;
    final (label, icon) = switch (j.state) {
      PreparationState.waiting => ('Waiting', Icons.schedule),
      PreparationState.running => ('Preparing', Icons.graphic_eq),
      PreparationState.review => ('Ready to review', Icons.fact_check_outlined),
      PreparationState.failed => ('Failed', Icons.error_outline),
      PreparationState.cancelled => ('Cancelled', Icons.stop_circle_outlined),
      PreparationState.imported => ('Imported', Icons.check_circle_outline),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: j == q.active
            ? c.secondaryContainer.withValues(alpha: .5)
            : c.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: c.outlineVariant.withValues(alpha: .6)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 54,
                    height: 78,
                    child: b == null
                        ? Material(
                            color: c.secondaryContainer,
                            borderRadius: BorderRadius.circular(9),
                            child: Icon(icon, color: c.onSecondaryContainer),
                          )
                        : FittedBox(child: ShelfCover(book: b)),
                  ),
                  const SizedBox(width: 15),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          [
                            label,
                            j.engine,
                            '${j.input.files.length - 1} ${j.input.files.length == 2 ? "track" : "tracks"}',
                            if (j == q.active && j.fraction != null)
                              '${(j.fraction! * 100).round()}%',
                          ].join('  ·  '),
                          style: t.textTheme.labelMedium?.copyWith(
                            color: j.state == PreparationState.failed
                                ? c.error
                                : c.primary,
                          ),
                        ),
                        Text(
                          j.input.title,
                          style: t.textTheme.titleLarge?.copyWith(
                            fontFamily: 'ReaderSerif',
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          [
                            if (j.message == label &&
                                j.state == PreparationState.waiting)
                              '${j.input.linked == null ? "From files" : "Linked editions"}  ·  ${j.options['language'] == 'auto' ? "Auto language" : j.options['language'] ?? "Auto language"}'
                            else
                              j.message,
                            if (j.summary.isNotEmpty) j.summary,
                          ].join(' · '),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (j == q.active && j.pace.status != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    j.pace.status!,
                    style: t.textTheme.labelLarge?.copyWith(color: c.primary),
                  ),
                ),
              if (j == q.active)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: LinearProgressIndicator(value: j.fraction),
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (j.state == PreparationState.review)
                    FilledButton.icon(
                      onPressed: busy ? null : () => run(() => review(j)),
                      icon: const Icon(Icons.headphones),
                      label: const Text('Review alignment'),
                    ),
                  if (j.state == PreparationState.imported)
                    OutlinedButton(
                      onPressed: busy ? null : () => run(() => export(j)),
                      child: const Text('Save a copy'),
                    ),
                  if (j.retryable)
                    OutlinedButton(
                      onPressed: busy || q.contains(j.input)
                          ? null
                          : () => run(() => q.retry(j)),
                      child: const Text('Retry'),
                    ),
                  if (q.canPause(j))
                    Tooltip(
                      message: 'Pause the queue. Saved tracks are reused and this recording starts over on resume.',
                      child: OutlinedButton.icon(
                        onPressed: busy ? null : () => run(() => q.pauseNow(j)),
                        icon: const Icon(Icons.pause_rounded),
                        label: const Text('Pause now'),
                      ),
                    ),
                  if (j.active)
                    TextButton(
                      onPressed: busy || (q.pausing && q.active == j)
                          ? null
                          : () => run(() => q.cancel(j)),
                      child: const Text('Cancel'),
                    ),
                  TextButton(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (context) => ListenableBuilder(
                        listenable: q,
                        builder: (context, _) => AlertDialog(
                          title: Text(j.input.title),
                          content: SizedBox(
                            width: 560,
                            child: SingleChildScrollView(
                              child: SelectableText(
                                [
                                  '${j.engine} · ${j.options["language"] ?? "auto"}',
                                  'Attempt ${j.attempt}',
                                  ...j.input.files.map((f) => f.path),
                                  '',
                                  ...j.log,
                                ].join('\n'),
                              ),
                            ),
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(context),
                              child: const Text('Close'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    child: const Text('Job details'),
                  ),
                  if (!j.active)
                    IconButton(
                      tooltip: 'Remove job',
                      onPressed: busy ? null : () => run(() => remove(j)),
                      icon: const Icon(Icons.delete_outline_rounded),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget sidebar(ThemeData t, bool wide) {
    final c = t.colorScheme;
    final waiting = q.count(PreparationState.waiting);
    final review = q.count(PreparationState.review);
    final controls = [
      FilledButton.icon(
        onPressed: busy || q.storageError != null ? null : () => run(choose),
        icon: const Icon(Icons.library_add_outlined),
        label: const Text('Choose pairs'),
      ),
      OutlinedButton.icon(
        onPressed: busy || q.storageError != null
            ? null
            : () => run(() => setup([])),
        icon: const Icon(Icons.add),
        label: const Text('Add files'),
      ),
      if (widget.correct != null)
        OutlinedButton.icon(
          onPressed: busy ? null : () => run(chooseInstalled),
          icon: const Icon(Icons.tune_rounded),
          label: const Text('Correct timing'),
        ),
      if (q.paused || q.active != null || waiting > 0)
        TextButton.icon(
          onPressed: busy || q.pausing
              ? null
              : () => run(() => q.setPaused(!q.paused)),
          icon: Icon(q.paused ? Icons.play_arrow : Icons.pause),
          label: Text(q.paused ? 'Resume queue' : 'Pause after current'),
        ),
    ];
    return Material(
      color: c.surfaceContainer,
      borderRadius: BorderRadius.circular(22),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              q.paused
                  ? 'Queue paused'
                  : q.active != null
                  ? 'Preparing on this PC'
                  : review > 0
                  ? 'Ready to listen'
                  : 'Prepare your books',
              style: t.textTheme.headlineSmall?.copyWith(
                fontFamily: 'ReaderSerif',
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '$waiting waiting   ·   $review to review',
              style: t.textTheme.titleSmall?.copyWith(color: c.primary),
            ),
            const SizedBox(height: 14),
            if (wide)
              for (final action in controls)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: action,
                )
            else
              Wrap(spacing: 10, runSpacing: 6, children: controls),
            const SizedBox(height: 10),
            Text(
              'Choose installed linked editions or possible pairs from Imports. Add files to select an EPUB and recordings directly.',
              style: t.textTheme.bodyMedium,
            ),
            const Divider(height: 26),
            Text(
              'Keep DoBooks open while preparing. Review each result before adding it to your library. Publish separately in Transfers.',
              style: t.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final wide = MediaQuery.sizeOf(context).width >= 900;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(title: const Text('Synchronization')),
        body: ListenableBuilder(
          listenable: q,
          builder: (context, _) {
            final rows = q.jobs.where(filter.includes).toList();
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1200),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (wide)
                      SizedBox(
                        width: 330,
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(18, 14, 6, 22),
                          child: sidebar(t, true),
                        ),
                      ),
                    Expanded(
                      child: ListView.builder(
                        padding: const EdgeInsets.all(16),
                        itemCount: rows.length + 1,
                        itemBuilder: (context, i) {
                          if (i > 0) return jobCard(rows[i - 1]);
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (!wide) ...[
                                sidebar(t, false),
                                const SizedBox(height: 14),
                              ],
                              Wrap(
                                spacing: 8,
                                children: [
                                  for (final view in _View.values)
                                    ChoiceChip(
                                      label: Text(
                                        '${view.label} · ${q.jobs.where(view.includes).length}',
                                      ),
                                      selected: filter == view,
                                      onSelected: (_) =>
                                          setState(() => filter = view),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              if (busy) const LinearProgressIndicator(),
                              if (q.storageError != null || notice != null)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 16),
                                  child: Semantics(
                                    liveRegion: true,
                                    child: Text(
                                      q.storageError ?? notice!,
                                      style: t.textTheme.titleSmall,
                                    ),
                                  ),
                                ),
                              if (rows.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 38),
                                  child: Column(
                                    children: [
                                      Icon(
                                        Icons.graphic_eq_rounded,
                                        size: 44,
                                        color: t.colorScheme.primary,
                                      ),
                                      const SizedBox(height: 12),
                                      Text(
                                        q.jobs.isEmpty
                                            ? 'No books queued yet'
                                            : 'No jobs in this view',
                                        style: t.textTheme.titleLarge?.copyWith(
                                          fontFamily: 'ReaderSerif',
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
