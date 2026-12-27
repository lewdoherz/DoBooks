import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'appearance.dart';
import 'book.dart';
import 'chapters.dart';
import 'reading_plan.dart';
import 'passage_breaks.dart';

bool headingBlock(BookBlock block) =>
    const {'h1', 'h2', 'h3'}.contains(block.kind);

TextStyle readerStyle(ThemeData theme, ReaderPreferences p, BookBlock block) {
  final heading = headingBlock(block);
  final scale = switch (block.kind) {
    'h1' => 1.55,
    'h2' => 1.32,
    'h3' => 1.13,
    'image' => .86,
    _ => 1.0,
  };
  return theme.textTheme.bodyLarge!.copyWith(
    fontFamily: p.fontFamily,
    fontFamilyFallback: const [],
    fontSize: p.fontSize * scale,
    fontWeight: heading
        ? FontWeight.bold
        : p.strongText
        ? FontWeight.w600
        : FontWeight.normal,
    wordSpacing: p.wordSpacing.em * p.fontSize * scale,
    height: heading ? 1.25 : p.lineSpacing.height,
    letterSpacing: p.letterSpacing.em * p.fontSize * scale,
    color: block.kind == 'image'
        ? theme.colorScheme.onSurfaceVariant
        : theme.colorScheme.onSurface,
  );
}

TextStyle runStyle(TextStyle base, BookRun run, Brightness brightness) =>
    base.copyWith(
      fontWeight: run.bold ? FontWeight.bold : base.fontWeight,
      color:
          brightness == Brightness.dark &&
              (base.fontWeight == FontWeight.bold || run.bold)
          ? Colors.white
          : base.color,
      fontStyle: run.italic ? FontStyle.italic : base.fontStyle,
      fontFamily: run.monospace ? 'ReaderMono' : base.fontFamily,
      decoration: run.strike || run.underline
          ? TextDecoration.combine([
              if (run.strike) TextDecoration.lineThrough,
              if (run.underline) TextDecoration.underline,
            ])
          : base.decoration,
    );

class PagePart {
  final int block, start, end;
  final double imageHeight;
  const PagePart(this.block, this.start, this.end, {this.imageHeight = 0});
  bool contains(int index, int char) =>
      index == block && char >= start && (char < end || start == end);
}

/// Compute only the current chapter. Break at the same shaped lines and UTF-16
/// offsets Flutter uses to draw each run, including inline emphasis and RTL.
class PageMap {
  final List<List<PagePart>> pages;
  PageMap(this.pages);
  int locate(int block, int offset) {
    var lo = 0, hi = pages.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2, part = pages[mid].first;
      if (part.block < block || (part.block == block && part.start <= offset)) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return math.max(0, lo - 1);
  }

  static PageMap compose({
    required List<BookBlock> blocks,
    required int first,
    required int until,
    required Size size,
    required ThemeData theme,
    required ReaderPreferences preferences,
    required TextScaler scaler,
    required TextDirection direction,
    Locale? locale,
  }) {
    final pages = <List<PagePart>>[];
    var page = <PagePart>[];
    final height = math.max(1.0, size.height - 3);
    var left = height;
    void finish() {
      if (page.isNotEmpty) pages.add(page);
      page = <PagePart>[];
      left = height;
    }

    final gap = preferences.paragraphGap.toDouble();
    for (var i = first; i < until; i++) {
      final block = blocks[i];
      final base = readerStyle(theme, preferences, block);
      final heading = headingBlock(block);
      final inset = block.kind == 'li'
          ? scaler.scale(preferences.fontSize) + 14
          : block.kind == 'blockquote'
          ? 22
          : 0;
      final width = math.max(1.0, size.width - inset);
      final painter = TextPainter(
        text: TextSpan(
          style: base,
          children: [
            for (final run in block.runs)
              TextSpan(
                text: run.text,
                style: runStyle(base, run, theme.brightness),
              ),
          ],
        ),
        textScaler: scaler,
        textDirection: direction,
        locale: locale,
        textAlign: heading || block.kind == 'image'
            ? TextAlign.center
            : preferences.justify
            ? TextAlign.justify
            : TextAlign.start,
      );
      try {
        painter.layout(maxWidth: width);
        final lines = painter.computeLineMetrics();
        final text = block.text;
        var decoration = heading ? (block.kind == 'h1' ? 64.0 : 22.0) : 0.0;
        var image = 0.0;
        if (block.kind == 'image' && block.image != null) {
          image = math.min(360.0, math.max(1.0, height * .65));
          decoration += image + (text.isEmpty ? 0 : 8);
        }
        final full = painter.height.ceilToDouble() + decoration + gap;
        final reserve = heading && i + 1 < until
            ? math.min(height / 3, scaler.scale(preferences.fontSize) * 2.2)
            : 0.0;
        if (page.isNotEmpty &&
            ((heading || image > 0 || lines.length <= 3) &&
                    full <= height &&
                    full + reserve > left ||
                decoration + gap + (lines.firstOrNull?.height ?? 0) > left)) {
          finish();
        }
        if (lines.isEmpty || full <= left || text.isEmpty) {
          page.add(PagePart(i, 0, text.length, imageHeight: image));
          left -= full;
          continue;
        }
        final breaks = PassageBreaks(text);
        int line = 0, start = 0;
        while (line < lines.length && start < text.length) {
          var used = gap + decoration;
          var next = line;
          while (next < lines.length && used + lines[next].height <= left) {
            used += lines[next].height;
            next++;
          }
          if (next == line && page.isNotEmpty) {
            finish();
            continue;
          }
          if (next == line) {
            used += lines[next++].height;
          }
          if (next == line + 1 && page.isNotEmpty && next < lines.length) {
            finish();
            continue;
          }
          if (next == lines.length - 1 && next - line >= 3) {
            used -= lines[--next].height;
          }
          int end = text.length;
          if (next < lines.length) {
            final metric = lines[next];
            final inside = Offset(
              metric.left + metric.width * .5,
              metric.baseline - metric.ascent * .5,
            );
            final caret = painter.getPositionForOffset(inside);
            end = painter
                .getLineBoundary(
                  TextPosition(offset: caret.offset, affinity: caret.affinity),
                )
                .start;
            if (end <= start) {
              final previous = lines[next - 1];
              final last = painter.getPositionForOffset(
                Offset(
                  previous.left + previous.width * .5,
                  previous.baseline - previous.ascent * .5,
                ),
              );
              end = painter.getLineBoundary(last).end;
              if (end < text.length && text.codeUnitAt(end) == 10) end++;
            }
            if (end <= start) end = text.length;
            // Move at most two lines to the next page when a sentence
            // begins on a fresh line. Never create a one-line fragment.
            if (end < text.length && next - line >= 3) {
              final sentence = breaks.rangeAt(end).start;
              if (sentence > start && sentence < end) {
                for (var i = next - 1; i >= next - 2 && i >= line + 2; i--) {
                  final candidate = lines[i];
                  final point = Offset(
                    candidate.left + candidate.width * .5,
                    candidate.baseline - candidate.ascent * .5,
                  );
                  final beginning = painter
                      .getLineBoundary(painter.getPositionForOffset(point))
                      .start;
                  if (beginning < sentence &&
                      text.substring(beginning, sentence).trim().isNotEmpty) {
                    break;
                  }
                  if (beginning > start && beginning <= sentence) {
                    while (next > i) {
                      used -= lines[--next].height;
                    }
                    end = beginning;
                    break;
                  }
                }
              }
            }
          }
          page.add(PagePart(i, start, end, imageHeight: image));
          start = end;
          left -= used;
          image = 0;
          decoration = heading ? 22 : 0;
          line = next;
          if (start < text.length) finish();
        }
      } finally {
        painter.dispose();
      }
    }
    finish();
    return PageMap(pages);
  }
}

/// Stable text progress across displays. A visual page number has no meaning
/// on another device with a different type size or available width.
class TextLocations {
  final ReaderBook book;
  final ChapterIndex index;
  final offsets = <int>[0];
  TextLocations(this.book, this.index) {
    for (final block in book.blocks) {
      offsets.add(offsets.last + math.max(1, block.text.length));
    }
  }
  TextPlace at(int indexOfBlock, [int offset = 0]) {
    if (book.blocks.isEmpty) return const TextPlace(0, 0);
    final block = indexOfBlock.clamp(0, book.blocks.length - 1);
    final value = offset.clamp(0, book.blocks[block].text.length);
    return TextPlace(
      block,
      value,
      chapter: index.forBlock(block),
      percent: ((offsets[block] + value) * 100 / offsets.last).floor(),
    );
  }

  TextPlace? forCue(BookCue? cue) {
    if (cue == null) return null;
    final block = index.blocks[cue.blockId];
    return block == null ? null : at(block, cue.start);
  }

  static final _word = RegExp(r'\S+');
  late final _words = () {
    final sums = <int>[0];
    for (final b in book.blocks) {
      sums.add(sums.last + _word.allMatches(b.text).length);
    }
    return sums;
  }();
  int wordAt(TextPlace place) {
    if (book.blocks.isEmpty) return 0;
    return _words[place.block] +
        _word
            .allMatches(
              book.blocks[place.block].text.substring(0, place.offset),
            )
            .length;
  }

  int wordsBetween(TextPlace from, TextPlace to) => wordAt(to) - wordAt(from);
  int bookMinutes(TextPlace place, int? wpm) => wpm == null
      ? ((offsets.last - offsets[place.block] - place.offset) / 1200).ceil()
      : ((_words.last - wordAt(place)) / wpm).ceil();

  int remainingMinutes(TextPlace place, {int? wpm}) {
    final until =
        index.entries.elementAtOrNull(place.chapter + 1)?.block ??
        book.blocks.length;
    if (wpm != null) return ((_words[until] - wordAt(place)) / wpm).ceil();
    return ((offsets[until] - offsets[place.block] - place.offset) / 1200)
        .ceil()
        .clamp(0, 99999);
  }
}
