import 'dart:io';

import 'package:flutter/material.dart';

import 'reading_sync.dart';
import 'timeline.dart';
import 'unified_shelf.dart';

String _duration(int ms) {
  final minutes = ms ~/ 60000;
  return minutes == 0
      ? '${ms ~/ 1000} sec'
      : minutes < 60
      ? '$minutes min'
      : '${minutes ~/ 60} hr ${minutes % 60} min';
}

class _Availability extends StatelessWidget {
  const _Availability(this.item);
  final ShelfItem item;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final conflict = item.status == SyncState.conflict;
    final label = item.detailsError
        ? 'Check book details'
        : item.detailsConflict != null
        ? 'Review edits'
        : conflict
        ? 'Choose position'
        : item.location;
    final icon =
        item.detailsError ||
            item.detailsConflict != null ||
            conflict ||
            item.differentEdition
        ? Icons.sync_problem_rounded
        : item.local == null
        ? Icons.cloud_outlined
        : item.source != null
        ? Icons.offline_pin_outlined
        : Icons.book_outlined;
    final color =
        item.detailsError ||
            item.detailsConflict != null ||
            conflict ||
            item.differentEdition
        ? colors.error
        : colors.primary;
    return Row(
      children: [
        Icon(icon, size: 15, color: color),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}

class _BookProgress extends StatelessWidget {
  const _BookProgress(this.book);
  final ShelfItem book;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final saved = book.progress;
    final timeline = BookTimeline(book.durations ?? []);
    final total = timeline.totalMs;
    final position = timeline.positionMs(saved.track, saved.positionMs);
    final fraction = position == null || total == null
        ? null
        : (position / total).clamp(0.0, 1.0);
    final elapsed = Duration(milliseconds: saved.positionMs)
        .toString()
        .split('.')
        .first
        .replaceFirst(RegExp(r'^0:'), '');
    final track = book.local?.tracks.elementAtOrNull(saved.track)?.title;
    final description = book.started
        ? (fraction == null
              ? 'Track ${saved.track + 1} · $elapsed'
              : book.finished
              ? 'Finished'
              : '${(fraction * 100).floor()}%  ·  $elapsed  ·  ${track ?? "Track ${saved.track + 1}"}')
        : total == null
        ? null
        : _duration(total);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (book.started && fraction != null) ...[
          LinearProgressIndicator(
            value: fraction,
            minHeight: 4,
            backgroundColor: theme.colorScheme.primary.withValues(alpha: .13),
            borderRadius: BorderRadius.circular(4),
          ),
          const SizedBox(height: 6),
        ],
        if (description != null)
          Text(
            description,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

class _Actions extends StatelessWidget {
  const _Actions(this.book, this.edit, this.favorite, {this.vertical = false});
  final ShelfItem book;
  final VoidCallback? edit, favorite;
  final bool vertical;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final starred = book.details.favorite;
    return Flex(
      direction: vertical ? Axis.vertical : Axis.horizontal,
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          onPressed: favorite,
          tooltip: starred ? 'Remove from favorites' : 'Add to favorites',
          icon: Icon(
            starred ? Icons.star_rounded : Icons.star_outline_rounded,
            color: starred ? colors.primary : colors.onSurfaceVariant,
            size: 24,
          ),
        ),
        IconButton(
          onPressed: edit,
          tooltip: 'Edit book details',
          icon: Icon(
            book.detailsConflict != null
                ? Icons.sync_problem_rounded
                : Icons.edit_outlined,
            size: 20,
            color: book.detailsConflict != null
                ? colors.error
                : colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _Series extends StatelessWidget {
  const _Series(this.book, {this.select});
  final ShelfItem book;
  final VoidCallback? select;
  @override
  Widget build(BuildContext context) {
    final label = Text(
      book.details.seriesLabel,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
        color: Theme.of(context).colorScheme.primary,
        fontWeight: FontWeight.w700,
      ),
    );
    if (select == null) return label;
    return InkWell(
      onTap: select,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: label),
            const Icon(Icons.chevron_right_rounded, size: 16),
          ],
        ),
      ),
    );
  }
}

class ShelfBook extends StatelessWidget {
  const ShelfBook({
    super.key,
    required this.book,
    required this.onTap,
    this.onDownload,
    required this.onEdit,
    required this.onFavorite,
  });
  final ShelfItem book;
  final VoidCallback? onTap, onDownload, onEdit, onFavorite;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(17),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 5, 14),
          child: Row(
            children: [
              ShelfCover(book: book),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (book.details.series.isNotEmpty) _Series(book),
                    Text(
                      book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'ReaderSerif',
                        fontSize: 19,
                        height: 1.18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (book.author.isNotEmpty)
                      Text(
                        book.author,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: colors.onSurfaceVariant),
                      ),
                    const SizedBox(height: 8),
                    _Availability(book),
                    const SizedBox(height: 5),
                    _BookProgress(book),
                  ],
                ),
              ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _Actions(book, onEdit, onFavorite, vertical: true),
                  if (onDownload != null)
                    IconButton(
                      onPressed: onDownload,
                      tooltip: 'Download for offline use',
                      icon: const Icon(Icons.download_rounded),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ShelfCover extends StatelessWidget {
  const ShelfCover({super.key, required this.book, this.original = false});
  final bool original;
  final ShelfItem book;
  @override
  Widget build(BuildContext context) {
    final image = book.local?.blocks.map((b) => b.image).nonNulls.firstOrNull;
    final base = const [
      Color(0xff145548),
      Color(0xff813f36),
      Color(0xff354962),
      Color(0xff725034),
    ][book.id.codeUnits.fold(0, (a, b) => a + b) % 4];
    final fallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            Color.lerp(base, Colors.black, .35)!,
            base,
            Color.lerp(base, Colors.white, .14)!,
          ],
          stops: const [0, .1, 1],
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
        ),
      ),
      child: Center(
        child: Container(
          margin: const EdgeInsets.fromLTRB(9, 7, 6, 7),
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0x80ffe3ac), width: .75),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              const Icon(
                Icons.auto_stories_outlined,
                color: Color(0xfff7db9c),
                size: 13,
              ),
              SizedBox(
                width: 60,
                child: Text(
                  book.title.characters.firstOrNull ?? 'D',
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  style: const TextStyle(
                    fontFamily: 'ReaderSerif',
                    fontSize: 37,
                    height: 1.1,
                    fontStyle: FontStyle.italic,
                    color: Color(0xffffedc7),
                  ),
                  textScaler: TextScaler.noScaling,
                ),
              ),
              const SizedBox(
                width: 19,
                child: Divider(height: 1, color: Color(0xfff1d494)),
              ),
            ],
          ),
        ),
      ),
    );
    Widget file(File f) => Image.file(
      f,
      cacheWidth: 360,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => fallback,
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
              color: Color(0x32000000),
              offset: Offset(0, 4),
              blurRadius: 8,
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: !original && book.details.cover != null
            ? Image.memory(
                book.details.cover!,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => fallback,
              )
            : image != null
            ? file(File(book.local!.resolve(image)))
            : book.local != null
            ? fallback
            : FutureBuilder<File?>(
                key: ValueKey(book.source?.entry.revision),
                future: book.artwork,
                builder: (_, snap) =>
                    snap.data == null ? fallback : file(snap.data!),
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
  final List<ShelfItem> books;
  final ShelfItem selected;
  final ValueChanged<ShelfItem> onSelect;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final items = books.any((b) => b.key == selected.key)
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
              final active = selected.key == book.key;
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
                              child: Stack(
                                fit: StackFit.expand,
                                clipBehavior: Clip.none,
                                children: [
                                  FittedBox(child: ShelfCover(book: book)),
                                  if (book.details.favorite)
                                    Positioned(
                                      right: -4,
                                      top: -4,
                                      child: CircleAvatar(
                                        radius: 9,
                                        backgroundColor: colors.primary,
                                        child: Icon(
                                          Icons.star_rounded,
                                          size: 14,
                                          color: colors.onPrimary,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (book.details.series.isNotEmpty)
                                    _Series(book),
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
                                  const SizedBox(height: 4),
                                  _Availability(book),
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
    required this.onOpen,
    this.onDownload,
    required this.onEdit,
    required this.onFavorite,
    required this.onCollection,
    required this.onSeries,
    this.wide = false,
  });
  final ShelfItem book;
  final VoidCallback? onOpen, onDownload, onEdit, onFavorite, onSeries;
  final ValueChanged<String> onCollection;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final saved = book.progress;
    final local = book.local;
    final near = wide
        ? local?.cues
              .where(
                (c) => c.track == saved.track && c.endMs > saved.positionMs,
              )
              .firstOrNull
        : null;
    final paragraph = wide
        ? local?.blocks
              .where(
                (b) => near == null
                    ? b.text.trim().isNotEmpty
                    : b.id == near.blockId,
              )
              .firstOrNull
        : null;
    final compact = MediaQuery.sizeOf(context).width < 360;
    final label = book.finished
        ? 'FINISHED'
        : book.started
        ? 'CONTINUE READING'
        : 'READY TO READ';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: colors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(color: colors.primary.withValues(alpha: .14)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Ink(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  colors.primary.withValues(alpha: .15),
                  colors.primary.withValues(alpha: .045),
                ],
              ),
            ),
            child: InkWell(
              onTap: onOpen,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 14 : 22,
                  vertical: wide ? 18 : 12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            label,
                            style: TextStyle(
                              color: colors.primary,
                              fontSize: 11,
                              letterSpacing: 1.6,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        _Actions(book, onEdit, onFavorite),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Transform.rotate(
                          angle: -.04,
                          child: SizedBox(
                            width: compact
                                ? 64
                                : wide
                                ? 108
                                : 86,
                            child: FittedBox(child: ShelfCover(book: book)),
                          ),
                        ),
                        SizedBox(width: compact ? 16 : 23),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (book.details.series.isNotEmpty)
                                _Series(book, select: onSeries),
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
                              if (book.details.narrator.isNotEmpty)
                                Text(
                                  'Read by ${book.details.narrator}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              const SizedBox(height: 12),
                              _Availability(book),
                              const SizedBox(height: 8),
                              _BookProgress(book),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (book.details.collections.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (final group in book.details.collections)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ActionChip(
                                  avatar: const Icon(
                                    Icons.collections_bookmark_outlined,
                                    size: 15,
                                  ),
                                  label: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 180,
                                    ),
                                    child: Text(
                                      group,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  onPressed: () => onCollection(group),
                                  side: BorderSide.none,
                                  backgroundColor: colors.surface.withValues(
                                    alpha: .7,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 9,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: onOpen,
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: Text(
                            book.started
                                ? 'Resume'
                                : book.local == null
                                ? 'Stream'
                                : 'Read',
                          ),
                        ),
                        if (onDownload != null)
                          OutlinedButton.icon(
                            onPressed: onDownload,
                            icon: const Icon(Icons.download_rounded, size: 19),
                            label: const Text('Download'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (paragraph != null && paragraph.text.trim().isNotEmpty) ...[
          const SizedBox(height: 28),
          Row(
            children: [
              Icon(Icons.menu_book_rounded, size: 18, color: colors.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  paragraph.chapter.isEmpty
                      ? 'From the book'
                      : paragraph.chapter,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: colors.primary,
                  ),
                ),
              ),
            ],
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
        ] else if (wide && book.source != null) ...[
          const SizedBox(height: 24),
          Text(book.source!.server.name, style: theme.textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(
            book.differentEdition
                ? 'Another edition uses this book ID on your device. Assign a separate ID before importing it.'
                : 'Stream directly or download ${(book.source!.entry.packageBytes / 1048576).ceil()} MB to listen offline.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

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
