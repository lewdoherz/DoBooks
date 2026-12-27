import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'appearance.dart';
import 'pagination.dart';
import 'reading_plan.dart';

/// The visible spread is derived from the text location every time the
/// viewport changes. A page turn is the only operation that changes it.
class ChapterPages extends StatefulWidget {
  const ChapterPages({
    super.key,
    required this.locations,
    required this.place,
    required this.preferences,
    required this.spread,
    required this.onTurn,
    required this.render,
    required this.canTurn,
    this.onFinish,
    this.wpm,
  });
  final TextLocations locations;
  final TextPlace place;
  final ReaderPreferences preferences;
  final bool spread;
  final ValueChanged<TextPlace> onTurn;
  final Widget Function(PagePart part) render;
  final bool Function() canTurn;
  final VoidCallback? onFinish;
  final int? wpm;
  @override
  State<ChapterPages> createState() => ChapterPagesState();
}

class ChapterPagesState extends State<ChapterPages> {
  Object? _key;
  final _cache = <int, PageMap>{};
  void Function(int)? _turn;
  void turn(int direction) => _turn?.call(direction);
  double _distance = 0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = widget.locations;
    final chapters = text.index.entries;
    final place = widget.place;
    final chapter = place.chapter;
    final prefs = widget.preferences;
    final scaler = MediaQuery.textScalerOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    final direction = Directionality.of(context);
    final rtl = direction == TextDirection.rtl;
    return LayoutBuilder(
      builder: (context, box) {
        final columns = widget.spread && box.maxWidth >= 720 ? 2 : 1;
        final width = math.min(
          box.maxWidth / columns,
          prefs.readingWidth.constraints.maxWidth,
        );
        final margin = math.min(
          width * .18,
          prefs.margin.toDouble() + (width >= 600 ? 20 : 0),
        );
        final footer =
            box.maxHeight >= 180 ||
                (box.maxHeight >= 80 &&
                    !prefs.swipePages &&
                    prefs.pageTaps == PageTaps.off)
            ? 48.0
            : 0.0;
        final size = Size(
          math.max(1.0, width - margin * 2),
          math.max(1.0, box.maxHeight - footer - 24),
        );
        final key = (text, size, theme, prefs, scaler, direction, locale);
        if (key != _key) {
          _cache.clear();
          _key = key;
        }
        PageMap compose(int index) => _cache.putIfAbsent(
          index,
          () => PageMap.compose(
            blocks: text.book.blocks,
            first: chapters[index].block,
            until:
                chapters.elementAtOrNull(index + 1)?.block ??
                text.book.blocks.length,
            size: size,
            theme: theme,
            preferences: prefs,
            scaler: scaler,
            direction: direction,
            locale: locale,
          ),
        );
        _cache.removeWhere((i, _) => (i - chapter).abs() > 1);
        final map = compose(chapter);
        final count = map.pages.length;
        final first =
            map.locate(place.block, place.offset) ~/ columns * columns;
        final last = math.min(count, first + columns);
        final back = first > 0 || chapter > 0;
        final ahead = last < count || chapter + 1 < chapters.length;
        _turn = (delta) {
          if (!mounted || !widget.canTurn() || (delta < 0 ? !back : !ahead)) {
            return;
          }
          var next = first + delta * columns;
          var pages = map.pages;
          if (next < 0) {
            pages = compose(chapter - 1).pages;
            next = (pages.length - 1) ~/ columns * columns;
          } else if (next >= count) {
            pages = compose(chapter + 1).pages;
            next = 0;
          }
          final target = pages[next].first;
          widget.onTurn(text.at(target.block, target.start));
        };
        final label = last == first + 1
            ? 'Page $last of $count'
            : 'Pages ${first + 1}–$last of $count';
        final minutes = text.remainingMinutes(place, wpm: widget.wpm);
        Widget sheet(int i) => SizedBox(
          width: width,
          child: i >= count
              ? null
              : Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: margin,
                    vertical: 12,
                  ),
                  // Accessibility sizes can make even a single line taller than a
                  // short landscape viewport. Keep that exceptional content reachable.
                  child: SingleChildScrollView(
                    key: ValueKey((chapter, i, size)),
                    primary: false,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final part in map.pages[i])
                          Padding(
                            padding: EdgeInsets.symmetric(
                              vertical: prefs.paragraphGap / 2,
                            ),
                            child: widget.render(part),
                          ),
                      ],
                    ),
                  ),
                ),
        );
        return Column(
          children: [
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: !prefs.swipePages
                    ? null
                    : (_) => _distance = 0,
                onHorizontalDragUpdate: !prefs.swipePages
                    ? null
                    : (details) => _distance += details.delta.dx,
                onHorizontalDragEnd: !prefs.swipePages
                    ? null
                    : (details) {
                        final speed = details.primaryVelocity ?? 0;
                        if (_distance.abs() > 42 || speed.abs() > 380) {
                          final forward =
                              (speed.abs() > 380 ? speed : _distance) < 0;
                          turn(forward != rtl ? 1 : -1);
                        }
                      },
                onTapUp: prefs.pageTaps == PageTaps.off
                    ? null
                    : (event) {
                        final step = prefs.pageTaps.step(
                          event.localPosition.dx,
                          box.maxWidth,
                          rtl: rtl,
                          reversed: prefs.reverseTaps,
                        );
                        if (step != 0) turn(step);
                      },
                child: Stack(
                  alignment: Alignment.center,
                  fit: StackFit.expand,
                  children: [
                    if (columns == 2)
                      Center(
                        child: VerticalDivider(
                          width: 1,
                          indent: 22,
                          endIndent: 22,
                          color: theme.colorScheme.outlineVariant,
                        ),
                      ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = first; i < first + columns; i++) sheet(i),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (footer > 0)
              SizedBox(
                height: footer,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      tooltip: 'Previous page',
                      onPressed: back ? () => turn(-1) : null,
                      icon: const Icon(Icons.chevron_left_rounded),
                    ),
                    Flexible(
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          box.maxWidth >= 450
                              ? '$label   ·   ~$minutes min left in chapter'
                              : label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                    if (!ahead && widget.onFinish != null)
                      IconButton.filledTonal(
                        tooltip: 'Finish book',
                        onPressed: widget.onFinish,
                        icon: const Icon(Icons.done_all_rounded),
                      )
                    else
                      IconButton(
                        tooltip: 'Next page',
                        onPressed: ahead ? () => turn(1) : null,
                        icon: const Icon(Icons.chevron_right_rounded),
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}
