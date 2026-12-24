import 'dart:io';

import 'package:flutter/material.dart';

import 'book.dart';
import 'timeline.dart';

class ShelfBook extends StatelessWidget {
  const ShelfBook({
    super.key,
    required this.book,
    required this.progress,
    required this.onTap,
  });

  final ReaderBook book;
  final Future<ReadingProgress> progress;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final timeline = BookTimeline(book.tracks.map((t) => t.durationMs));
    final total = timeline.totalMs;
    final files = book.tracks.length;
    final mode = switch (book.alignment['engine']) {
      'fast' => 'Fast · ',
      'hybrid' => 'Hybrid · ',
      _ => '',
    };
    final minutes = total == null ? 0 : total ~/ 60000;
    final duration = total == null
        ? '$files audio ${files == 1 ? "file" : "files"}'
        : minutes == 0
        ? '${total ~/ 1000} sec'
        : minutes < 60
        ? '$minutes min'
        : '${minutes ~/ 60} hr ${minutes % 60} min';
    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              _Cover(book: book),
              const SizedBox(width: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'ReaderSerif',
                        fontSize: 19,
                        height: 1.25,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (book.author.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        book.author,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: colors.onSurfaceVariant),
                      ),
                    ],
                    const SizedBox(height: 15),
                    FutureBuilder(
                      future: progress,
                      builder: (context, snapshot) {
                        final value = snapshot.data;
                        final position = value == null
                            ? null
                            : timeline.positionMs(
                                value.track,
                                value.positionMs,
                              );
                        final fraction =
                            position == null || total == null || position == 0
                            ? null
                            : (position / total).clamp(0.0, 1.0);
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.headphones_rounded,
                                  color: colors.primary,
                                  size: 16,
                                ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    fraction == null
                                        ? '$mode$duration'
                                        : '$mode${(fraction * 100).floor()}%  ·  $duration',
                                    style: TextStyle(
                                      color: colors.primary,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (fraction != null) ...[
                              const SizedBox(height: 8),
                              LinearProgressIndicator(
                                value: fraction,
                                backgroundColor: colors.outlineVariant,
                                minHeight: 3,
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ],
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded, color: colors.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.book});
  final ReaderBook book;

  @override
  Widget build(BuildContext context) {
    final image = book.isRemote
        ? null
        : book.blocks.map((b) => b.image).nonNulls.firstOrNull;
    final fallback = ColoredBox(
      color: const [
        Color(0xff145548),
        Color(0xff763f35),
        Color(0xff354962),
      ][book.id.codeUnits.fold(0, (a, b) => a + b) % 3],
      child: Center(
        child: Text(
          book.title.characters.firstOrNull ?? 'A',
          style: const TextStyle(
            fontFamily: 'ReaderSerif',
            fontSize: 44,
            fontStyle: FontStyle.italic,
            color: Color(0xffffe7b6),
          ),
        ),
      ),
    );
    return ExcludeSemantics(
      child: Container(
        width: 76,
        height: 108,
        decoration: const BoxDecoration(
          borderRadius: BorderRadius.horizontal(
            left: Radius.circular(3),
            right: Radius.circular(7),
          ),
          boxShadow: [
            BoxShadow(
              color: Color(0x29000000),
              offset: Offset(0, 3),
              blurRadius: 7,
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: image == null
            ? fallback
            : Image.file(
                File(book.resolve(image)),
                cacheWidth: 256,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => fallback,
              ),
      ),
    );
  }
}

bool useReadingDesk(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width >= 740 && (Platform.isWindows || size.shortestSide >= 600);
}

/// The same selection rail is used on the shelf and next to the active reader.
class DeskRail extends StatelessWidget {
  const DeskRail({
    super.key,
    required this.books,
    required this.selected,
    required this.onSelect,
  });
  final List<ReaderBook> books;
  final ReaderBook selected;
  final ValueChanged<ReaderBook> onSelect;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final items = books.any((b) => b.id == selected.id)
        ? books
        : [selected, ...books];
    return Material(
      color: colors.surfaceContainerLow,
      child: SafeArea(
        child: SizedBox(
          width: (MediaQuery.sizeOf(context).width * .29).clamp(213.0, 312.0),
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(10, 16, 10, 22),
            itemCount: items.length + 1,
            itemBuilder: (context, i) {
              if (i == 0) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(13, 8, 8, 18),
                  child: Text(
                    'My library',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                );
              }
              final book = items[i - 1];
              final active = selected.id == book.id;
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Material(
                  color: active ? colors.primaryContainer : Colors.transparent,
                  borderRadius: BorderRadius.circular(13),
                  clipBehavior: Clip.antiAlias,
                  child: Semantics(
                    selected: active,
                    child: InkWell(
                      onTap: active ? null : () => onSelect(book),
                      child: Padding(
                        padding: const EdgeInsets.all(11),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 42,
                              height: 61,
                              child: FittedBox(child: _Cover(book: book)),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    book.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: active
                                          ? colors.onPrimaryContainer
                                          : colors.onSurface,
                                    ),
                                  ),
                                  if (book.author.isNotEmpty)
                                    Text(
                                      book.author,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: colors.onSurfaceVariant,
                                      ),
                                    ),
                                ],
                              ),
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
      ),
    );
  }
}

class ContinueBook extends StatelessWidget {
  const ContinueBook({
    super.key,
    required this.book,
    required this.progress,
    required this.onOpen,
    this.wide = false,
  });
  final ReaderBook book;
  final Future<ReadingProgress> progress;
  final VoidCallback? onOpen;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return FutureBuilder<ReadingProgress>(
      future: progress,
      builder: (context, snapshot) {
        final saved = snapshot.data ?? const ReadingProgress();
        final timeline = BookTimeline(book.tracks.map((t) => t.durationMs));
        final at = timeline.positionMs(saved.track, saved.positionMs) ?? 0;
        final fraction = (at / (timeline.totalMs ?? 1)).clamp(0.0, 1.0);
        final started = at > 0;
        final track = book.tracks.elementAtOrNull(saved.track);
        final near = wide
            ? book.cues
                  .where(
                    (c) => c.track == saved.track && c.endMs > saved.positionMs,
                  )
                  .firstOrNull
            : null;
        final paragraph = wide
            ? book.blocks
                  .where(
                    (b) => near == null
                        ? b.text.trim().isNotEmpty
                        : b.id == near.blockId,
                  )
                  .firstOrNull
            : null;
        final compact = MediaQuery.sizeOf(context).width < 360;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Material(
              color: colors.primary.withValues(alpha: .105),
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onOpen,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 14 : 22,
                    vertical: 24,
                  ),
                  child: Row(
                    children: [
                      Transform.rotate(
                        angle: -.055,
                        child: SizedBox(
                          width: compact
                              ? 60
                              : wide
                              ? 112
                              : 83,
                          child: FittedBox(child: _Cover(book: book)),
                        ),
                      ),
                      SizedBox(width: compact ? 15 : 24),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              started ? 'CONTINUE READING' : 'READY TO READ',
                              style: TextStyle(
                                color: colors.primary,
                                fontSize: 11,
                                letterSpacing: 1.4,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              book.title,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: 'ReaderSerif',
                                fontSize: wide ? 29 : 22,
                                height: 1.16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (book.author.isNotEmpty) ...[
                              const SizedBox(height: 5),
                              Text(
                                book.author,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                            if (started) ...[
                              const SizedBox(height: 12),
                              LinearProgressIndicator(
                                value: fraction,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              const SizedBox(height: 5),
                              Text(
                                '${(fraction * 100).floor()}% · ${track?.title ?? "Track ${saved.track + 1}"}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall,
                              ),
                            ],
                            const SizedBox(height: 15),
                            FilledButton.icon(
                              onPressed: onOpen,
                              icon: const Icon(Icons.play_arrow_rounded),
                              label: Text(started ? 'Resume' : 'Read'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (paragraph != null && paragraph.text.trim().isNotEmpty) ...[
              const SizedBox(height: 32),
              Text(
                paragraph.chapter,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colors.primary,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                paragraph.text,
                maxLines: 7,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'ReaderSerif',
                  fontSize: 20,
                  height: 1.65,
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// A small open book with a landscape rising out of the fold.
class LibraryIllustration extends StatelessWidget {
  const LibraryIllustration({super.key});
  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    child: CustomPaint(
      size: const Size(292, 186),
      painter: _BookLandscape(Theme.of(context).brightness == Brightness.dark),
    ),
  );
}

class _BookLandscape extends CustomPainter {
  const _BookLandscape(this.dark);
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    const gold = Color(0xffe5a647);
    final forest = dark ? const Color(0xff383444) : const Color(0xff18574b);
    const cream = Color(0xfffff6de);
    final ink = dark ? const Color(0xffe7c69a) : forest;
    void fill(Path path, Color color) =>
        canvas.drawPath(path, Paint()..color = color);
    void line(Path path, Color color, double width) => canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawCircle(
      const Offset(146, 94),
      84,
      Paint()..color = dark ? const Color(0xff454253) : const Color(0xfff6ebd4),
    );
    canvas.drawCircle(
      const Offset(168, 58),
      22,
      Paint()..color = const Color(0xffffc365),
    );
    for (final point in const [
      Offset(50, 58),
      Offset(241, 31),
      Offset(261, 82),
    ]) {
      final x = point.dx, y = point.dy;
      fill(
        Path()
          ..moveTo(x, y - 8)
          ..quadraticBezierTo(x + 1, y, x + 6, y)
          ..quadraticBezierTo(x, y + 1, x, y + 8)
          ..quadraticBezierTo(x - 1, y, x - 6, y)
          ..quadraticBezierTo(x, y - 1, x, y - 8),
        gold,
      );
    }
    for (final p in const [Offset(111, 43), Offset(129, 32), Offset(130, 55)]) {
      line(
        Path()
          ..moveTo(p.dx - 6, p.dy - 2)
          ..relativeQuadraticBezierTo(4, 0, 6, 3)
          ..relativeQuadraticBezierTo(2, -4, 7, -5),
        ink,
        1.6,
      );
    }
    fill(
      Path()
        ..moveTo(62, 101)
        ..quadraticBezierTo(104, 52, 143, 76)
        ..quadraticBezierTo(182, 94, 214, 53)
        ..lineTo(235, 112)
        ..lineTo(146, 148),
      dark ? const Color(0xffb8a6ab) : const Color(0xffa3c8ad),
    );
    fill(
      Path()
        ..moveTo(53, 104)
        ..quadraticBezierTo(90, 68, 145, 97)
        ..quadraticBezierTo(165, 108, 231, 75)
        ..lineTo(249, 121)
        ..lineTo(143, 151),
      dark ? const Color(0xff766d85) : const Color(0xff579482),
    );
    for (final tree in const [
      (72.0, 57.0),
      (91.0, 39.0),
      (105.0, 25.0),
      (212.0, 42.0),
      (230.0, 61.0),
    ]) {
      final (x, h) = tree;
      for (var i = 0; i < 3; i++) {
        final y = 112 - h + i * h * .22;
        final w = h * (.14 + .04 * i);
        fill(
          Path()
            ..moveTo(x, y)
            ..lineTo(x + w, y + h * .53)
            ..lineTo(x - w, y + h * .53),
          forest,
        );
      }
    }
    for (final side in [-1.0, 1.0]) {
      canvas.save();
      canvas.translate(146, 0);
      canvas.scale(side, 1);
      final cover = Path()
        ..moveTo(0, 171)
        ..quadraticBezierTo(38, 151, 107, 160)
        ..lineTo(127, 109)
        ..quadraticBezierTo(51, 99, 0, 136);
      fill(cover, ink);
      final page = Path()
        ..moveTo(0, 165)
        ..quadraticBezierTo(41, 141, 103, 153)
        ..lineTo(120, 105)
        ..quadraticBezierTo(55, 93, 0, 135)
        ..close();
      fill(page, cream);
      line(page, forest, 1.6);
      final leaf = Path()
        ..moveTo(0, 164)
        ..quadraticBezierTo(42, 134, 97, 140)
        ..lineTo(108, 91)
        ..quadraticBezierTo(51, 85, 0, 129)
        ..close();
      fill(leaf, cream);
      line(leaf, forest, 2);
      for (var i = 0; i < 3; i++) {
        line(
          Path()
            ..moveTo(14, 130 + 8.0 * i)
            ..relativeQuadraticBezierTo(31, -22, 72 - i * 4.0, -24 + 1.0 * i),
          dark ? const Color(0xffab968b) : const Color(0xff98ad96),
          1.5,
        );
      }
      canvas.restore();
    }
    fill(
      Path()
        ..moveTo(189, 103)
        ..lineTo(203, 99)
        ..lineTo(197, 150)
        ..lineTo(191, 145)
        ..lineTo(183, 153),
      gold,
    );
  }

  @override
  bool shouldRepaint(_BookLandscape oldDelegate) => oldDelegate.dark != dark;
}
