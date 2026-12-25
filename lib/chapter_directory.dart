import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import 'chapters.dart';

String readerTime(int milliseconds) {
  final seconds = math.max(0, milliseconds) ~/ 1000;
  final minutes = seconds ~/ 60;
  final remainder = (seconds % 60).toString().padLeft(2, '0');
  if (minutes < 60) return '$minutes:$remainder';
  return '${minutes ~/ 60}:${(minutes % 60).toString().padLeft(2, '0')}:$remainder';
}

/// The desk and the compact reader use the same list and chapter numbers.
class ChapterDirectory extends StatefulWidget {
  const ChapterDirectory({
    super.key,
    required this.index,
    required this.spans,
    required this.current,
    required this.absolute,
    required this.speed,
    required this.select,
    this.rail = false,
    this.tracks,
  });
  final ChapterIndex index;
  final List<ChapterSpan?> spans;
  final int current;
  final int? absolute;
  final double speed;
  final ValueChanged<int> select;
  final VoidCallback? tracks;
  final bool rail;
  @override
  State<ChapterDirectory> createState() => _ChapterDirectoryState();
}

class _ChapterDirectoryState extends State<ChapterDirectory> {
  final _search = TextEditingController();
  final _scroll = ItemScrollController();
  late List<int> _visible = widget.index.matching('');
  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(ChapterDirectory oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index) {
      _visible = widget.index.matching(_search.text);
    }
    if (oldWidget.current != widget.current &&
        _search.text.isEmpty &&
        widget.rail) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.isAttached && _search.text.isEmpty) {
          _scroll.jumpTo(index: math.max(0, widget.current - 1));
        }
      });
    }
  }

  void _filter(String query) =>
      setState(() => _visible = widget.index.matching(query));
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final position = widget.current;
    final first = _visible.indexOf(position);
    final count = widget.index.entries.length;
    return Column(
      children: [
        if (!widget.rail)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Chapters',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontFamily: 'ReaderSerif',
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (widget.tracks != null)
                  IconButton(
                    tooltip: 'Audio tracks',
                    onPressed: widget.tracks,
                    icon: const Icon(Icons.queue_music_rounded),
                  ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
        if (count > 1)
          Padding(
            padding: EdgeInsets.fromLTRB(14, widget.rail ? 10 : 0, 14, 10),
            child: TextField(
              controller: _search,
              onChanged: _filter,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search chapters',
                isDense: true,
                filled: true,
                fillColor: widget.rail
                    ? colors.surface
                    : colors.surfaceContainerLow,
                hintStyle: theme.textTheme.bodyMedium,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        onPressed: () {
                          _search.clear();
                          _filter('');
                        },
                        icon: const Icon(Icons.close_rounded, size: 18),
                      ),
              ),
            ),
          ),
        Expanded(
          child: _visible.isEmpty
              ? const Center(child: Text('No matching chapters'))
              : ScrollablePositionedList.builder(
                  key: ValueKey(_search.text),
                  itemScrollController: _scroll,
                  initialScrollIndex: math.max(0, first - 1),
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 18),
                  itemCount: _visible.length,
                  itemBuilder: (context, i) {
                    final number = _visible[i];
                    final chapter = widget.index.entries[number];
                    final span = widget.spans[number];
                    final cue = chapter.first;
                    final selected = number == position;
                    final absolute = widget.absolute;
                    final active =
                        span != null &&
                        absolute != null &&
                        absolute >= span.start &&
                        absolute < span.end;
                    final details = cue == null
                        ? 'Text only · no aligned audio'
                        : span == null
                        ? 'File ${cue.track + 1} · ${readerTime(cue.startMs)}'
                        : active
                        ? '${readerTime(span.listeningMsLeft(absolute, widget.speed))} left at ${widget.speed}×'
                        : 'Start ${readerTime(span.start)}  ·  ${(span.duration / 60000).ceil()} min';
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Material(
                        color: selected
                            ? colors.primaryContainer
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(14),
                        clipBehavior: Clip.antiAlias,
                        child: Semantics(
                          selected: selected,
                          button: true,
                          child: InkWell(
                            onTap: () => widget.select(number),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: 13,
                                horizontal: 10,
                              ),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 32,
                                    child: active
                                        ? Icon(
                                            Icons.graphic_eq_rounded,
                                            color: colors.primary,
                                            size: 21,
                                          )
                                        : Text(
                                            '${number + 1}'.padLeft(2, '0'),
                                            textAlign: TextAlign.center,
                                            style: theme.textTheme.labelMedium
                                                ?.copyWith(
                                                  color:
                                                      colors.onSurfaceVariant,
                                                  fontFeatures: const [
                                                    FontFeature.tabularFigures(),
                                                  ],
                                                ),
                                          ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          chapter.title,
                                          style: theme.textTheme.titleSmall
                                              ?.copyWith(
                                                fontFamily: 'ReaderSerif',
                                                fontSize: 16,
                                                fontWeight: selected
                                                    ? FontWeight.bold
                                                    : FontWeight.normal,
                                                color: selected
                                                    ? colors.onPrimaryContainer
                                                    : colors.onSurface,
                                              ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          details,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                color: colors.onSurfaceVariant,
                                                fontFeatures: const [
                                                  FontFeature.tabularFigures(),
                                                ],
                                              ),
                                        ),
                                        if (active) ...[
                                          const SizedBox(height: 7),
                                          LinearProgressIndicator(
                                            value:
                                                span.elapsed(absolute) /
                                                span.duration,
                                            minHeight: 3,
                                            borderRadius: BorderRadius.circular(
                                              2,
                                            ),
                                            backgroundColor: colors.primary
                                                .withValues(alpha: .13),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  if (!widget.rail)
                                    Icon(
                                      Icons.chevron_right_rounded,
                                      size: 18,
                                      color: colors.onSurfaceVariant,
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
