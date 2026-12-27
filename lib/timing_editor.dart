import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'book.dart';
import 'preparation.dart';
import 'timing_draft.dart';
import 'timing_sample.dart';

class TimingEditor extends StatefulWidget {
  const TimingEditor({
    super.key,
    required this.draft,
    required this.install,
    this.shareWith,
    this.track = 0,
    this.position = 0,
    this.parent,
    this.canRun,
  });
  final TimingDraft draft;
  final int track, position;
  final TimingDraft? parent;
  final Future<void> Function(bool share) install;
  final String? shareWith;
  final bool Function()? canRun;
  @override
  State<TimingEditor> createState() => _TimingEditorState();
}

class _TimingEditorState extends State<TimingEditor>
    with WidgetsBindingObserver {
  TimingDraft get d => widget.draft;
  int chapter = 0, selected = 0, cursor = 0;
  TimingScope scope = TimingScope.word;
  int step = 100;
  WordEdge edge = WordEdge.both;
  String? error;
  bool saving = false, processing = false, cancelled = false, parent = false;
  bool get locked => saving || processing;
  void Function()? kill;
  String message = '';
  double? progress;
  List<BookCue>? candidate;
  late ChapterDiff diff;
  List<BookCue> get after => candidate ?? d.cues(chapter);
  List<BookCue> get before => candidate != null
      ? d.cues(chapter)
      : parent
      ? widget.parent!.original[chapter]
      : d.original[chapter];
  BookCue? get focus => after.elementAtOrNull(selected);
  late final sample = TimingSample(
    () {
      if (mounted) setState(() {});
    },
    (value) {
      if (mounted) setState(() => cursor = value);
    },
    (s) {
      if (mounted) setState(() => error = s);
    },
  );
  String get title => d.index.entries[chapter].title;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    chapter = d.index.forAudio(widget.track, widget.position) ?? 0;
    if (d.count > 0 && !d.changed(chapter)) {
      chapter = List.generate(
        d.original.length,
        (i) => i,
      ).firstWhere(d.changed);
    }
    final i = after.lastIndexWhere(
      (c) =>
          c.track < widget.track ||
          c.track == widget.track && c.startMs <= widget.position,
    );
    update(at: math.max(0, i));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) sample.stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    sample.stop(refresh: false);
    kill?.call();
    super.dispose();
  }

  void update({int? at}) {
    diff = ChapterDiff(before, after);
    select(at ?? selected);
  }

  void select(int i) {
    sample.stop(refresh: false);
    selected = i.clamp(0, math.max(0, after.length - 1));
    error = null;
    cursor = focus?.startMs ?? 0;
  }

  void navigate(int i) {
    setState(() {
      chapter = i;
      update(at: 0);
    });
  }

  Future<void> change(void Function() fn) async {
    if (locked) return;
    sample.stop();
    setState(() {
      error = null;
      saving = true;
    });
    try {
      fn();
      update();
      await d.persist();
    } on FormatException catch (e) {
      error = e.message;
    } catch (_) {
      error = 'Could not save the draft. Check storage before leaving.';
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> install() async {
    sample.stop();
    var share = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save a corrected edition?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Link a new copy with changes in ${d.count} ${d.count == 1 ? "chapter" : "chapters"}. Allow space for two copies during installation. Use Editions → Review upgrade to bring over positions and notes.',
            ),
            if (widget.shareWith case final name?)
              StatefulBuilder(
                builder: (_, refresh) => CheckboxListTile(
                  value: share,
                  contentPadding: EdgeInsets.zero,
                  onChanged: (v) => refresh(() => share = v!),
                  title: Text('Upload to $name'),
                  subtitle: const Text(
                    'Queue the complete book and corrected timing in Transfers.',
                  ),
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Save & link copy'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.install(share);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          saving = false;
          error = e is FormatException
              ? e.message
              : 'Could not install. Check free space and the original edition.';
        });
      }
    }
  }

  Future<void> process() async {
    sample.stop();
    try {
      final slices = d.ranges(chapter);
      if (widget.canRun?.call() != true) {
        throw const FormatException(
          'Wait for the current preparation job to finish first.',
        );
      }
      final options = await Navigator.push<Map<String, dynamic>>(
        context,
        MaterialPageRoute(
          builder: (_) => PreparationScreen(
            chapter:
                '$title\n${slices.map((s) => "Track ${s.track + 1}   ${clockMs(s.start)} – ${clockMs(s.end)}").join("\n")}',
          ),
        ),
      );
      if (!mounted || options == null) return;
      if (widget.canRun?.call() != true) {
        throw const FormatException('Finish the current preparation first.');
      }
      setState(() {
        processing = true;
        cancelled = false;
        error = null;
        progress = null;
        message = 'Starting Precision…';
      });
      final result = await d.reprocess(
        chapter,
        options,
        (s, v) {
          if (mounted && !cancelled) {
            setState(() {
              message = s;
              progress = v;
            });
          }
        },
        (stop) {
          kill = stop;
          if (cancelled || !mounted) stop();
        },
      );
      if (!mounted || cancelled) return;
      candidate = result;
      parent = false;
      update(at: 0);
    } catch (e) {
      if (!cancelled) {
        error = e is FormatException
            ? e.message
            : 'Could not process this chapter. Previous timings kept.';
      }
    } finally {
      kill = null;
      if (mounted) setState(() => processing = false);
    }
  }

  Future<void> choose() async {
    sample.stop();
    String query = '';
    final result = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          final shown = d.index.matching(query);
          return AlertDialog(
            title: const Text('Chapters'),
            content: SizedBox(
              width: 490,
              height: 460,
              child: Column(
                children: [
                  TextField(
                    decoration: const InputDecoration(
                      hintText: 'Chapter or number',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (q) => refresh(() => query = q),
                  ),
                  Expanded(
                    child: ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (context, k) {
                        final i = shown[k];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          selected: chapter == i,
                          title: Text(
                            '${i + 1}. ${d.index.entries[i].title}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${d.cues(i).length} timings${d.changed(i) ? "  ·  Edited" : ""}',
                          ),
                          onTap: () => Navigator.pop(ctx, i),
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
    if (mounted && result != null) navigate(result);
  }

  Future<void> exact() async {
    sample.stop();
    var amount = '$step';
    final result = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Adjustment size'),
        content: TextFormField(
          initialValue: amount,
          onChanged: (value) => amount = value,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(7),
          ],
          decoration: const InputDecoration(
            suffixText: 'ms',
            labelText: 'Milliseconds',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, int.tryParse(amount)),
            child: const Text('Set size'),
          ),
        ],
      ),
    );
    if (mounted && result != null && result > 0) setState(() => step = result);
  }

  Widget chapterBar(ThemeData t) {
    final free = candidate == null;
    return Row(
      children: [
        IconButton(
          tooltip: 'Previous chapter',
          onPressed: chapter > 0 && free ? () => navigate(chapter - 1) : null,
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        Expanded(
          child: ListTile(
            onTap: free ? choose : null,
            contentPadding: const EdgeInsets.symmetric(horizontal: 6),
            title: Text(
              title,
              style: t.textTheme.titleLarge?.copyWith(
                fontFamily: 'ReaderSerif',
                fontWeight: FontWeight.bold,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              '${chapter + 1} of ${d.original.length}   ·   ${after.length} timings',
            ),
            trailing: const Icon(Icons.unfold_more_rounded),
          ),
        ),
        IconButton(
          tooltip: 'Next chapter',
          onPressed: chapter + 1 < d.original.length && free
              ? () => navigate(chapter + 1)
              : null,
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
    );
  }

  Widget comparison(ThemeData t, BookCue active) {
    final c = t.colorScheme;
    final ref = diff.pairs[active];
    final offset = ref == null || ref.track != active.track
        ? null
        : active.startMs - ref.startMs;
    final base = candidate != null
        ? 'Current'
        : parent
        ? 'Parent edition'
        : 'Original';
    final target = candidate != null ? 'Precision preview' : 'Draft';
    Widget passage(
      List<BookCue> cues,
      String label,
      Color color,
      BookCue? matched,
    ) {
      final playing = _at(cues, active.track, cursor);
      final current = playing ?? matched;
      final line = current == null ? '' : d.line(current);
      final compact = MediaQuery.sizeOf(context).width < 600;
      final left = current == null
          ? 0
          : math.max(0, current.start - (compact ? 32 : 74));
      final right = current == null
          ? 0
          : math.min(line.length, current.end + (compact ? 40 : 94));
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 10,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Text(
                label,
                style: t.textTheme.labelLarge?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                matched == null
                    ? 'No match'
                    : '${clockMs(matched.startMs)} – ${clockMs(matched.endMs)}',
                style: t.textTheme.labelMedium,
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (current == null)
            const Text('No timing for this word.')
          else
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text:
                        '${left > 0 ? "…" : ""}${line.substring(left, current.start)}',
                  ),
                  TextSpan(
                    text: d.word(current),
                    style: TextStyle(
                      color: playing != null ? c.surface : color,
                      backgroundColor: playing != null
                          ? color
                          : color.withValues(alpha: .12),
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  TextSpan(
                    text:
                        '${line.substring(current.end, right)}${right < line.length ? "…" : ""}',
                  ),
                ],
              ),
              style: t.textTheme.bodyLarge?.copyWith(
                fontFamily: 'ReaderSerif',
                fontSize: 18,
                height: 1.35,
              ),
              maxLines: 5,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Track ${active.track + 1}   ·   ${d.book.tracks[active.track].title}',
          style: t.textTheme.labelLarge,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 12),
        passage(before, base, c.tertiary, ref),
        const SizedBox(height: 14),
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ColoredBox(
            color: c.surface,
            child: LayoutBuilder(
              builder: (context, box) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (tap) {
                  final at =
                      cursor +
                      ((tap.localPosition.dx / box.maxWidth - .5) * 6000)
                          .round();
                  final k = _firstAfter(after, active.track, at);
                  final a = k == 0 ? null : after[k - 1],
                      b = after.elementAtOrNull(k);
                  if (a != null &&
                      a.track == active.track &&
                      (b == null ||
                          b.track != active.track ||
                          at - a.endMs <= b.startMs - at)) {
                    setState(() => select(k - 1));
                  } else if (b != null && b.track == active.track) {
                    setState(() => select(k));
                  }
                },
                child: CustomPaint(
                  painter: _TimingLanes(before, after, active.track, cursor, c),
                  size: const Size(double.infinity, 74),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        passage(after, target, c.primary, active),
        const SizedBox(height: 14),
        Wrap(
          spacing: 10,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(
              onPressed: () => sample.listen(
                d.book.resolve(d.book.tracks[active.track].path),
                ref != null && ref.track == active.track
                    ? math.min(ref.startMs, active.startMs)
                    : active.startMs,
                d.book.tracks[active.track].durationMs,
              ),
              icon: Icon(
                sample.playing ? Icons.stop_rounded : Icons.play_arrow_rounded,
              ),
              label: Text(sample.playing ? 'Stop' : 'Listen & compare'),
            ),
            Text(clockMs(cursor), style: t.textTheme.labelLarge),
            if (offset != null && offset != 0)
              Text(
                '${offset > 0 ? "+" : ""}$offset ms',
                style: t.textTheme.labelLarge?.copyWith(color: c.primary),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10,
          children: [
            Text(diff.summary, style: t.textTheme.bodySmall),
            if (diff.added + diff.moved > 1)
              TextButton.icon(
                onPressed: () {
                  for (int j = 1; j <= after.length; j++) {
                    final i = (selected + j) % after.length;
                    final other = diff.pairs[after[i]];
                    if (other == null || !other.same(after[i])) {
                      setState(() => select(i));
                      break;
                    }
                  }
                },
                icon: const Icon(Icons.navigate_next_rounded),
                label: const Text('Next change'),
              ),
          ],
        ),
        if (widget.parent != null && candidate == null)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Compare with parent edition'),
            value: parent,
            onChanged: (v) => setState(() {
              parent = v;
              update();
            }),
          ),
      ],
    );
  }

  Widget controls(ThemeData t) {
    final c = t.colorScheme;
    final word = focus;
    final proposing = candidate != null;
    Widget shift(bool earlier) => OutlinedButton.icon(
      icon: Icon(earlier ? Icons.west_rounded : Icons.east_rounded),
      label: Text(earlier ? 'Earlier' : 'Later'),
      onPressed: () => change(
        () => d.shift(
          chapter,
          selected,
          scope,
          earlier ? -step : step,
          edge: edge,
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (word != null) ...[
          Row(
            children: [
              IconButton(
                tooltip: 'Previous word',
                onPressed: selected > 0
                    ? () => setState(() => select(selected - 1))
                    : null,
                icon: const Icon(Icons.skip_previous_rounded),
              ),
              Expanded(
                child: Column(
                  children: [
                    Text(
                      d.word(word),
                      style: t.textTheme.titleLarge?.copyWith(
                        fontFamily: 'ReaderSerif',
                        fontWeight: FontWeight.bold,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      'Word ${selected + 1} of ${after.length}',
                      style: t.textTheme.labelSmall,
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Next word',
                onPressed: selected + 1 < after.length
                    ? () => setState(() => select(selected + 1))
                    : null,
                icon: const Icon(Icons.skip_next_rounded),
              ),
            ],
          ),
          Slider(
            value: selected.toDouble(),
            max: math.max(1, after.length - 1).toDouble(),
            onChanged: after.length < 2
                ? null
                : (v) => setState(() => select(v.round())),
            semanticFormatterCallback: (v) => 'Word ${v.round() + 1}',
          ),
        ],
        if (proposing) ...[
          Text('Review Precision', style: t.textTheme.titleMedium),
          Text(
            '${before.length} → ${after.length} timings. Check missing words and timing by ear. Only this chapter will change.',
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: () => change(() {
              d.accept(chapter, candidate!);
              candidate = null;
            }),
            icon: const Icon(Icons.done),
            label: const Text('Keep in draft'),
          ),
          TextButton(
            onPressed: () => setState(() {
              candidate = null;
              update(at: 0);
            }),
            child: const Text('Discard result'),
          ),
        ] else ...[
          if (word != null) ...[
            Text('Adjust timing', style: t.textTheme.titleMedium),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              children: [
                for (final s in TimingScope.values)
                  ChoiceChip(
                    label: Text(switch (s) {
                      TimingScope.word => 'Word',
                      TimingScope.paragraph => 'Paragraph',
                      TimingScope.chapter => 'Chapter',
                    }),
                    selected: scope == s,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => scope = s),
                  ),
              ],
            ),
            if (scope == TimingScope.word)
              DropdownButton<WordEdge>(
                isExpanded: true,
                value: edge,
                items: const [
                  DropdownMenuItem(
                    value: WordEdge.both,
                    child: Text('Move entire word'),
                  ),
                  DropdownMenuItem(
                    value: WordEdge.start,
                    child: Text('Start only'),
                  ),
                  DropdownMenuItem(
                    value: WordEdge.end,
                    child: Text('End only'),
                  ),
                ],
                onChanged: (value) => setState(() => edge = value!),
              ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Move by $step ms',
                    style: t.textTheme.labelLarge,
                  ),
                ),
                TextButton.icon(
                  onPressed: exact,
                  icon: const Icon(Icons.edit_outlined, size: 17),
                  label: const Text('Set size'),
                ),
              ],
            ),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [shift(true), shift(false)],
            ),
            const SizedBox(height: 8),
            Text(
              'If highlighting lags behind the voice, move it earlier.',
              style: t.textTheme.bodySmall?.copyWith(color: c.onSurfaceVariant),
            ),
          ],
          if (widget.canRun != null) ...[
            const Divider(height: 30),
            OutlinedButton.icon(
              icon: const Icon(Icons.auto_awesome_outlined),
              label: const Text('Reprocess chapter'),
              onPressed: process,
            ),
          ] else ...[
            const SizedBox(height: 12),
            Text(
              'Chapter reprocessing is available on Windows.',
              style: t.textTheme.bodySmall,
            ),
          ],
          if (d.changed(chapter))
            TextButton(
              onPressed: () => change(() => d.reset(chapter)),
              child: const Text('Reset chapter'),
            ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context), c = t.colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final free = !locked && candidate == null;
    Widget panel(Widget child, {bool plain = false}) => DecoratedBox(
      decoration: BoxDecoration(
        color: plain ? c.surface : c.surfaceContainerLow,
        border: Border.all(color: c.outlineVariant.withValues(alpha: .65)),
        borderRadius: BorderRadius.circular(21),
      ),
      child: Padding(padding: EdgeInsets.all(wide ? 22 : 15), child: child),
    );
    final view = panel(
      focus == null
          ? const Text('No words have a timing in this chapter.')
          : comparison(t, focus!),
    );
    final tools = panel(controls(t), plain: true);
    return PopScope(
      canPop: !locked,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Correct timing'),
          actions: [
            IconButton(
              tooltip: 'Undo',
              onPressed: free && d.canUndo ? () => change(d.undo) : null,
              icon: const Icon(Icons.undo_rounded),
            ),
            IconButton(
              tooltip: 'Redo',
              onPressed: free && d.canRedo ? () => change(d.redo) : null,
              icon: const Icon(Icons.redo_rounded),
            ),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1140),
            child: IgnorePointer(
              ignoring: locked,
              child: SingleChildScrollView(
                padding: EdgeInsets.all(wide ? 24 : 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      d.book.title,
                      style: t.textTheme.labelLarge?.copyWith(color: c.primary),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                    ),
                    chapterBar(t),
                    const SizedBox(height: 12),
                    if (wide)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 5, child: view),
                          const SizedBox(width: 20),
                          Expanded(flex: 3, child: tools),
                        ],
                      )
                    else ...[
                      view,
                      const SizedBox(height: 12),
                      tools,
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
        bottomNavigationBar: Material(
          color: c.surfaceContainerLow,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (error != null)
                    Text(
                      error!,
                      style: t.textTheme.bodyMedium?.copyWith(color: c.error),
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                    ),
                  if (processing) ...[
                    LinearProgressIndicator(value: progress),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            cancelled ? 'Stopping…' : message,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        TextButton(
                          onPressed: cancelled
                              ? null
                              : () {
                                  setState(() => cancelled = true);
                                  kill?.call();
                                },
                          child: const Text('Cancel'),
                        ),
                      ],
                    ),
                  ] else if (candidate != null)
                    const Text(
                      'Preview only. Keep or discard this result below the comparison.',
                    )
                  else
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            saving
                                ? 'Saving…'
                                : d.count == 0
                                ? 'Original unchanged'
                                : 'Local draft  ·  ${d.count} ${d.count == 1 ? "chapter" : "chapters"}',
                            style: t.textTheme.labelLarge,
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: free && d.count > 0 ? install : null,
                          child: const Text('Save copy'),
                        ),
                      ],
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

int _firstAfter(List<BookCue> cues, int track, int ms) {
  int l = 0, h = cues.length;
  while (l < h) {
    final m = (l + h) ~/ 2, c = cues[m];
    if (c.track < track || c.track == track && c.startMs <= ms) {
      l = m + 1;
    } else {
      h = m;
    }
  }
  return l;
}

BookCue? _at(List<BookCue> cues, int track, int ms) {
  final i = _firstAfter(cues, track, ms);
  if (i == 0) return null;
  final c = cues[i - 1];
  return c.track == track && ms < c.endMs ? c : null;
}

/// Six seconds centered on a single playback clock, including during edits.
class _TimingLanes extends CustomPainter {
  _TimingLanes(this.a, this.b, this.track, this.ms, this.c);
  final List<BookCue> a, b;
  final int track, ms;
  final ColorScheme c;
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    double x(int value) => w * (.5 + (value - ms) / 6000);
    for (int s = ms ~/ 1000 - 3; s <= ms ~/ 1000 + 3; s++) {
      final dx = x(s * 1000);
      canvas.drawLine(
        Offset(dx, 0),
        Offset(dx, 74),
        Paint()..color = c.outlineVariant.withValues(alpha: .4),
      );
    }
    void lane(List<BookCue> cues, Color color, double y) {
      final ink = Paint();
      for (
        int i = math.max(0, _firstAfter(cues, track, ms - 3000) - 1);
        i < cues.length;
        i++
      ) {
        final cue = cues[i];
        if (cue.track < track) continue;
        if (cue.track > track || cue.startMs > ms + 3000) break;
        ink.color = color.withValues(
          alpha: cue.startMs <= ms && ms < cue.endMs ? 1 : .47,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              x(cue.startMs),
              y,
              math.max(1, x(cue.endMs) - x(cue.startMs) - 1),
              19,
            ),
            const Radius.circular(3),
          ),
          ink,
        );
      }
    }

    lane(a, c.tertiary, 12);
    lane(b, c.primary, 43);
    canvas.drawLine(
      Offset(w / 2, 3),
      Offset(w / 2, 71),
      Paint()
        ..color = c.onSurface
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_TimingLanes old) =>
      old.a != a ||
      old.b != b ||
      old.track != track ||
      old.ms != ms ||
      old.c != c;
}
