import 'dart:io';

import 'package:flutter/material.dart';

import 'appearance.dart';
import 'book.dart';
import 'pagination.dart' show readerStyle;
import 'reader_modes.dart';
import 'reading_session.dart';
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
        : item.local?.alignment['engine'] == 'corrected' &&
              !item.differentEdition
        ? 'Corrected  ·  ${item.location}'
        : item.location;
    final icon =
        item.detailsError ||
            item.detailsConflict != null ||
            conflict ||
            item.differentEdition
        ? Icons.sync_problem_rounded
        : item.local == null && item.ebookOffline
        ? Icons.menu_book_rounded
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
      mainAxisSize: MainAxisSize.min,
      children: [
        Tooltip(
          message: item.details.editionGroup == null
              ? item.format.label
              : 'Linked · ${item.format.label}',
          child: Icon(
            item.details.editionGroup != null &&
                    !conflict &&
                    !item.detailsError &&
                    item.detailsConflict == null
                ? Icons.link_rounded
                : switch (item.format) {
                    BookFormat.ebook => Icons.auto_stories_rounded,
                    BookFormat.audiobook => Icons.headphones_rounded,
                    BookFormat.paired => icon,
                  },
            size: 15,
            color: color,
          ),
        ),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            item.format == BookFormat.paired ||
                    conflict ||
                    item.differentEdition ||
                    item.detailsError ||
                    item.detailsConflict != null
                ? label
                : '${item.format.label}  ·  $label',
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
    final remaining = timeline.remainingMs(saved.track, saved.positionMs);
    final description = book.started
        ? (fraction == null
              ? 'Track ${saved.track + 1} · $elapsed'
              : book.atEnd
              ? 'Finished'
              : '${(fraction * 100).floor()}%  ·  ${_duration((remaining! / saved.speed).ceil())} left')
        : total == null
        ? null
        : _duration(total);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (book.plan.textPlace case final place?) ...[
          _PositionLine(
            icon: Icons.menu_book_outlined,
            label: place.label,
            value: place.percent / 100,
            color: theme.colorScheme.tertiary,
          ),
          if (description != null) const SizedBox(height: 8),
        ],
        if (description != null)
          _PositionLine(
            icon: Icons.headphones_rounded,
            label: description,
            value: fraction,
            color: theme.colorScheme.primary,
          ),
      ],
    );
  }
}

class _PositionLine extends StatelessWidget {
  const _PositionLine({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });
  final IconData icon;
  final String label;
  final double? value;
  final Color color;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 17, color: color),
      const SizedBox(width: 8),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: Theme.of(context).textTheme.labelMedium
                  ?.copyWith(fontWeight: FontWeight.w600, letterSpacing: .05),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (value != null) ...[
              const SizedBox(height: 4),
              LinearProgressIndicator(
                value: value,
                minHeight: 5,
                color: color,
                backgroundColor: color.withValues(alpha: .13),
                borderRadius: BorderRadius.circular(3),
              ),
            ],
          ],
        ),
      ),
    ],
  );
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
    required this.onDetails,
    required this.onFavorite,
  });
  final ShelfItem book;
  final VoidCallback? onTap, onDownload, onDetails, onEdit, onFavorite;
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
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ShelfCover(book: book),
                  TextButton(
                    onPressed: onDetails,
                    child: const Text('Details'),
                  ),
                ],
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (book.details.series.isNotEmpty) _Series(book),
                    Text(
                      book.title,
                      maxLines: 3,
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

const _jackets = [
  Color(0xff11433e),
  Color(0xff6c3038),
  Color(0xff213554),
  Color(0xff53365b),
  Color(0xff1a505e),
  Color(0xff7d4129),
];

int _jacketSeed(ShelfItem book) =>
    book.id.codeUnits.fold(0, (a, b) => (a * 31 + b) % 65521);
Color _jacketColor(ShelfItem book) =>
    _jackets[_jacketSeed(book) % _jackets.length];

class _BookTint extends StatefulWidget {
  const _BookTint({
    required this.book,
    required this.enabled,
    required this.child,
  });
  final ShelfItem book;
  final bool enabled;
  final Widget child;
  @override
  State<_BookTint> createState() => _BookTintState();
}

class _BookTintState extends State<_BookTint> {
  Future<Color?>? _tint;
  Object? _source;
  Future<Color?> _load(ShelfItem book, Brightness brightness) async {
    try {
      final bytes = book.details.cover;
      final path = book.local?.blocks.map((b) => b.image).nonNulls.firstOrNull;
      final file = bytes != null
          ? null
          : path == null
          ? await book.artwork
          : File(book.local!.resolve(path));
      if (bytes == null && file == null) return _jacketColor(book);
      final ImageProvider image = bytes != null
          ? MemoryImage(bytes)
          : FileImage(file!);
      final palette = await ColorScheme.fromImageProvider(
        provider: ResizeImage(image, width: 64),
        brightness: brightness,
      );
      return palette.primary;
    } catch (_) {
      return _jacketColor(book);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final source = (
      widget.enabled,
      widget.book.key,
      widget.book.details.cover,
      colors.brightness,
      widget.book.source?.entry.revision,
    );
    if (source != _source) {
      _source = source;
      _tint = widget.enabled ? _load(widget.book, colors.brightness) : null;
    }
    return FutureBuilder<Color?>(
      future: _tint,
      builder: (context, snap) {
        final ink = widget.enabled
            ? snap.data ?? colors.primary
            : colors.primary;
        return Ink(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color.alphaBlend(ink.withValues(alpha: .18), colors.surface),
                Color.alphaBlend(ink.withValues(alpha: .045), colors.surface),
                colors.surfaceContainerLow,
              ],
              stops: const [0, .76, 1],
            ),
          ),
          child: CustomPaint(painter: _ShelfRings(ink), child: widget.child),
        );
      },
    );
  }
}

/// Fine concentric lines echo the progress ring without obscuring the cover.
class _ShelfRings extends CustomPainter {
  const _ShelfRings(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .8
      ..color = color.withValues(alpha: .095);
    final center = Offset(4, size.height * .44);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (var i = 0; i < 10; i++) {
      canvas.drawCircle(center, 70 + i * 10, pen);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ShelfRings old) => old.color != color;
}

/// Original jacket for editions that have no artwork. All dimensions use the
/// same display space, from the small rail thumbnail to the large details card.
class _Jacket extends StatelessWidget {
  const _Jacket(this.book);
  final ShelfItem book;
  @override
  Widget build(BuildContext context) {
    final seed = _jacketSeed(book);
    final base = _jacketColor(book);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(base, Colors.white, .08)!,
            base,
            Color.lerp(base, Colors.black, .35)!,
          ],
        ),
      ),
      child: CustomPaint(
        painter: _JacketArt(seed),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 9, 7, 7),
          child: Column(
            children: [
              SizedBox(
                height: 39,
                child: Center(
                  child: RichText(
                    textScaler: TextScaler.noScaling,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    maxLines: 4,
                    text: TextSpan(
                      text: book.title,
                      style: TextStyle(
                        fontFamily: 'ReaderSerif',
                        fontWeight: FontWeight.bold,
                        fontSize: book.title.length > 30 ? 7 : 8.5,
                        height: 1.05,
                        color: const Color(0xffffedc6),
                      ),
                    ),
                  ),
                ),
              ),
              const Spacer(),
              SizedBox(
                height: 12,
                child: Center(
                  child: Text(
                    book.author.toUpperCase(),
                    textScaler: TextScaler.noScaling,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    style: const TextStyle(
                      fontSize: 4.6,
                      fontWeight: FontWeight.bold,
                      letterSpacing: .55,
                      height: 1.18,
                      color: Color(0xffffdfa4),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _JacketArt extends CustomPainter {
  const _JacketArt(this.seed);
  final int seed;
  @override
  void paint(Canvas c, Size size) {
    c.save();
    c.scale(size.width / 76, size.height / 108);
    final gold = Paint()..color = const Color(0xffefc587);
    final fine = Paint()
      ..color = const Color(0xabefc587)
      ..style = PaintingStyle.stroke
      ..strokeWidth = .48;
    c.drawRect(const Rect.fromLTRB(8, 5, 72, 103), fine);
    for (final x in [8.0, 72.0]) {
      for (final y in [5.0, 103.0]) {
        c.drawCircle(Offset(x, y), 1, gold);
      }
    }
    c.save();
    c.clipRect(const Rect.fromLTRB(8, 48, 72, 86));
    final motif = (seed ~/ 59) % 5;
    if (motif == 3) {
      // Gilt botanical plate with mirrored fronds and a small flower.
      c.save();
      c.translate(40, 68);
      for (final side in [-1.0, 1.0]) {
        c.save();
        c.scale(side, 1);
        c.drawPath(
          Path()
            ..moveTo(-4, 16)
            ..quadraticBezierTo(18, 10, 25, -13),
          fine,
        );
        for (var i = 0; i < 5; i++) {
          final x = 5.0 + i * 4.5;
          final y = 12.0 - i * 3.1 - i * i * .48;
          for (final outer in [false, true]) {
            c.save();
            c.translate(x, y);
            c.rotate(outer ? 0.97 - i * .1 : -.38 + i * .1);
            final leaf = Path()
              ..moveTo(0, 0)
              ..quadraticBezierTo(-4, -5, 0, -10)
              ..quadraticBezierTo(4, -5, 0, 0);
            c.drawPath(leaf, outer ? fine : gold);
            c.restore();
          }
        }
        c.restore();
      }
      c.translate(0, -6);
      for (var i = 0; i < 8; i++) {
        c.drawOval(const Rect.fromLTWH(-1.9, -10, 3.8, 7), fine);
        c.rotate(.7853981634);
      }
      c.drawCircle(Offset.zero, 2, gold);
      c.restore();
    } else if (motif == 4) {
      // An orrery in fine gold lines.
      c.save();
      c.translate(40, 67);
      c.rotate(-.28);
      c.drawCircle(Offset.zero, 7, gold);
      for (var i = 0; i < 4; i++) {
        final r = 12.0 + i * 6;
        c.drawOval(
          Rect.fromCenter(center: Offset.zero, width: r * 2, height: r + 2),
          fine,
        );
        c.drawCircle(Offset(i.isEven ? -r : r, 0), i == 3 ? 2.5 : 1.5, gold);
      }
      c.restore();
      for (final pos in [
        const Offset(15, 55),
        const Offset(25, 51),
        const Offset(64, 78),
        const Offset(56, 81),
      ]) {
        c.drawLine(pos - const Offset(0, 2), pos + const Offset(0, 2), fine);
        c.drawLine(
          pos - const Offset(1.6, 0),
          pos + const Offset(1.6, 0),
          fine,
        );
      }
    } else if (motif == 1) {
      // A brass compass rose, centered within the jacket frame.
      c.save();
      c.translate(40, 67);
      for (final radius in [10.5, 15.0, 16.5]) {
        c.drawCircle(Offset.zero, radius, fine);
      }
      for (var i = 0; i < 32; i++) {
        if (i % 4 == 0) {
          final reach = i % 8 == 0 ? 19.0 : 11.0;
          c.drawPath(
            Path()
              ..moveTo(0, -reach)
              ..lineTo(2.7, -3)
              ..lineTo(0, 0)
              ..close(),
            gold,
          );
          c.drawPath(
            Path()
              ..moveTo(0, -reach)
              ..lineTo(-2.7, -3)
              ..lineTo(0, 0)
              ..close(),
            fine,
          );
        }
        c.drawLine(const Offset(0, -15), const Offset(0, -13.5), fine);
        c.rotate(.19634954084936207);
      }
      c.restore();
      for (final dx in [18.0, 62.0]) {
        c.drawLine(Offset(dx - 5, 67), Offset(dx + 5, 67), fine);
        c.drawCircle(Offset(dx, 67), 1, gold);
      }
    } else {
      final x = 26.0 + seed % 28;
      c.drawCircle(Offset(x, 62), 8, gold);
      c.drawCircle(Offset(x, 62), 10, fine);
      for (var i = 0; i < 7; i++) {
        final p = Offset(
          13.0 + (i * 17 + seed) % 57,
          50.0 + (i * 7 + seed) % 13,
        );
        if ((p.dx - x).abs() < 12) continue;
        c.drawLine(p - const Offset(0, 1.4), p + const Offset(0, 1.4), fine);
        c.drawLine(p - const Offset(1.1, 0), p + const Offset(1.1, 0), fine);
      }
      if (motif == 2) {
        for (var i = 0; i < 6; i++) {
          final y = 66 + i * 3.6;
          final dx = i.isEven ? 0.0 : 6.0;
          final wave = Path()..moveTo(-10 + dx, y);
          for (var k = 0; k < 4; k++) {
            wave.relativeCubicTo(6, -5, 12, -5, 18, 0);
            wave.relativeCubicTo(6, 5, 12, 5, 18, 0);
          }
          wave
            ..lineTo(90, 88)
            ..lineTo(-10, 88)
            ..close();
          c.drawPath(
            wave,
            Paint()
              ..color = Color.lerp(
                const Color(0xff487479),
                const Color(0xff13252c),
                i / 5,
              )!,
          );
          c.drawPath(wave, fine);
        }
      } else {
        for (var layer = 0; layer < 3; layer++) {
          final y = 64.0 + layer * 6;
          final path = Path()..moveTo(6, y + 5);
          for (var i = 0; i < 8; i++) {
            final dy =
                ((seed + i * 11 + layer * 7) % 17 - 8) * (.85 - layer * .18);
            path.lineTo(10 + i * 10.0, y + dy);
          }
          path
            ..lineTo(80, 88)
            ..lineTo(6, 88)
            ..close();
          c.drawPath(
            path,
            Paint()
              ..color = [
                const Color(0xff927548),
                const Color(0xff39484a),
                const Color(0xff19292f),
              ][layer],
          );
          c.drawPath(path, fine);
        }
      }
    }
    c.restore();
    c.drawLine(const Offset(8, 86), const Offset(72, 86), fine);
    c.drawRect(
      const Rect.fromLTRB(0, 0, 7, 108),
      Paint()
        ..shader = const LinearGradient(
          colors: [
            Color(0x92000000),
            Color(0x27ffffff),
            Color(0x53000000),
            Color(0x00000000),
          ],
          stops: [0, .48, .7, 1],
        ).createShader(const Rect.fromLTRB(0, 0, 7, 108)),
    );
    c.restore();
  }

  @override
  bool shouldRepaint(_JacketArt old) => seed != old.seed;
}

class ShelfCover extends StatelessWidget {
  const ShelfCover({super.key, required this.book, this.original = false});
  final bool original;
  final ShelfItem book;
  @override
  Widget build(BuildContext context) {
    final image = book.local?.blocks.map((b) => b.image).nonNulls.firstOrNull;
    final fallback = _Jacket(book);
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
class ShelfMeter extends StatelessWidget {
  const ShelfMeter(this.book, {super.key});
  final ShelfItem book;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).colorScheme;
    final saved = book.progress;
    final timeline = BookTimeline(book.durations ?? []);
    final total = timeline.totalMs;
    final position = timeline.positionMs(saved.track, saved.positionMs);
    final text = book.plan.textPlace;
    final audio = book.started && position != null && total != null && total > 0
        ? (position / total).clamp(0.0, 1.0)
        : null;
    Widget meter(double value, Color color, String label) =>
        LinearProgressIndicator(
          semanticsLabel: label,
          value: value,
          minHeight: 3,
          color: color,
          backgroundColor: color.withValues(alpha: .13),
          borderRadius: BorderRadius.circular(4),
        );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (text != null)
          meter(text.percent / 100, theme.tertiary, 'Reading progress'),
        if (text != null && audio != null) const SizedBox(height: 3),
        if (audio != null) meter(audio, theme.primary, 'Listening progress'),
      ],
    );
  }
}

class DeskRail extends StatelessWidget {
  const DeskRail({
    super.key,
    this.heading = 'My library',
    required this.books,
    required this.selected,
    required this.onSelect,
    this.width,
    this.navigation,
    this.review,
  });
  final String heading;
  final VoidCallback? review;
  final double? width;
  final Widget? navigation;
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
          width:
              width ??
              (MediaQuery.sizeOf(context).width * .29).clamp(213.0, 312.0),
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(10, 16, 10, 22),
            itemCount: items.length + 1,
            itemBuilder: (context, i) {
              if (i == 0) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ?navigation,
                    Padding(
                      padding: review == null
                          ? const EdgeInsets.fromLTRB(12, 4, 8, 14)
                          : const EdgeInsets.fromLTRB(12, 0, 8, 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              heading,
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(
                                    fontFamily: 'ReaderSerif',
                                    fontWeight: FontWeight.bold,
                                    fontSize: 19,
                                  ),
                            ),
                          ),
                          if (review != null)
                            SizedBox(
                              height: 36,
                              width: 36,
                              child: IconButton(
                                tooltip: 'Library review',
                                onPressed: review,
                                icon: const Icon(
                                  Icons.fact_check_outlined,
                                  size: 19,
                                ),
                                padding: EdgeInsets.zero,
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints.tightFor(
                                  width: 36,
                                  height: 30,
                                ),
                              ),
                            ),
                          Text(
                            '${items.length}',
                            style: Theme.of(context).textTheme.labelLarge
                                ?.copyWith(color: colors.primary),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              }
              final book = items[i - 1];
              final active = selected.key == book.key;
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Material(
                  color: active ? colors.primaryContainer : Colors.transparent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(15),
                    side: active
                        ? BorderSide(
                            color: colors.primary.withValues(alpha: .3),
                          )
                        : BorderSide.none,
                  ),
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
                                  if (book.started) ...[
                                    const SizedBox(height: 7),
                                    ShelfMeter(book),
                                  ],
                                  if (!book.started &&
                                      book.plan.textPlace != null) ...[
                                    const SizedBox(height: 7),
                                    _PositionLine(
                                      icon: Icons.menu_book_outlined,
                                      label:
                                          '${book.plan.textPlace!.percent}% read',
                                      value: book.plan.textPlace!.percent / 100,
                                      color: active
                                          ? colors.onPrimaryContainer
                                          : colors.tertiary,
                                    ),
                                  ],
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

String _excerpt(String text, int offset) {
  if (offset <= 0 || offset >= text.length) return text;
  final boundary = RegExp(r'\s')
      .allMatches(text.substring(0, offset))
      .lastOrNull;
  final start = boundary == null || offset - boundary.end > 48
      ? offset
      : boundary.end;
  final safe =
      text.codeUnitAt(start) >= 0xdc00 && text.codeUnitAt(start) <= 0xdfff
      ? start - 1
      : start;
  return '… ${text.substring(safe).trimLeft()}';
}

/// All three entry points stay visible after a mode change. The filled
/// action follows the same resume path as tapping the card.
class _ModeBar extends StatelessWidget {
  const _ModeBar({
    required this.primary,
    required this.resume,
    required this.open,
  });
  final ReaderMode primary;
  final VoidCallback? resume;
  final ValueChanged<ReaderMode> open;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth / MediaQuery.textScalerOf(context).scale(1);
        final stacked = width < 246;
        final horizontal = width >= 442 || stacked;
        Widget action(ReaderMode mode) {
          final selected = mode == primary;
          final ink = selected ? colors.onPrimary : colors.primary;
          final label = mode == ReaderMode.read ? 'Read only' : mode.label;
          final icon = Icon(
            mode == ReaderMode.combined
                ? Icons.auto_stories_rounded
                : mode.icon,
            size: 19,
            color: ink,
          );
          final title = Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color: ink,
              fontSize: horizontal
                  ? 14
                  : width < 300
                  ? 11.5
                  : 12.5,
            ),
          );
          return Semantics(
            button: true,
            selected: selected,
            child: Material(
              color: selected
                  ? colors.primary
                  : colors.surface.withValues(alpha: .85),
              borderRadius: BorderRadius.circular(14),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: selected ? resume : () => open(mode),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: horizontal ? 48 : 62),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 6,
                    ),
                    child: horizontal
                        ? Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              icon,
                              const SizedBox(width: 7),
                              Flexible(child: title),
                            ],
                          )
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [icon, const SizedBox(height: 4), title],
                          ),
                  ),
                ),
              ),
            ),
          );
        }

        return Flex(
          direction: stacked ? Axis.vertical : Axis.horizontal,
          crossAxisAlignment: stacked
              ? CrossAxisAlignment.stretch
              : CrossAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          spacing: 7,
          children: [
            for (final mode in ReaderMode.values)
              if (stacked)
                action(mode)
              else
                Expanded(
                  flex: mode == ReaderMode.combined ? 14 : 10,
                  child: action(mode),
                ),
          ],
        );
      },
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
    required this.onDetails,
    required this.onFavorite,
    required this.onCollection,
    required this.onSeries,
    this.wide = false,
    this.active = false,
    this.onPlan,
    this.onQueue,
    this.afterBook,
    this.preferences = const ReaderPreferences(),
    this.onThemes,
    this.onMode,
    this.preferred,
    this.tint = false,
  });
  final ShelfItem book;
  final VoidCallback? onOpen,
      onDownload,
      onDetails,
      onEdit,
      onFavorite,
      onSeries;
  final ValueChanged<String> onCollection;
  final bool wide, active;
  final Widget? afterBook;
  final ReaderPreferences preferences;
  final VoidCallback? onThemes;
  final ReaderMode? preferred;
  final bool tint;
  final ValueChanged<ReaderMode>? onMode;
  final VoidCallback? onPlan, onQueue;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final saved = book.progress;
    final local = book.local;
    final primary = switch (book.format) {
      BookFormat.ebook => ReaderMode.read,
      BookFormat.audiobook => ReaderMode.listen,
      BookFormat.paired => preferred ?? ReaderMode.combined,
    };
    final place = book.plan.textPlace;
    // Keep the excerpt and its tap destination on the same timeline. A
    // saved ebook bookmark can be far ahead of the current narration.
    final reading = place != null && primary == ReaderMode.read
        ? local?.blocks.elementAtOrNull(place.block)
        : null;
    final cueIndex =
        primary != ReaderMode.read && local != null && (wide || book.started)
        ? local.cueIndexAtOrBefore(saved.track, saved.positionMs)
        : -1;
    final near = cueIndex >= 0 ? local!.cues[cueIndex] : null;
    final paragraph =
        reading ??
        (near != null
            ? local?.blocks.where((b) => b.id == near.blockId).firstOrNull
            : wide && (primary == ReaderMode.read || !book.started)
            ? local?.blocks.where((b) => b.text.trim().isNotEmpty).firstOrNull
            : null);
    final start = reading != null ? place!.offset : near?.start ?? 0;
    final excerptInk = near == null ? colors.tertiary : colors.primary;
    final compact = MediaQuery.sizeOf(context).width < 360;
    final textOrigin = book.planRecord.base;
    final hasModes =
        onMode != null && !active && book.format == BookFormat.paired;
    final label = book.planRecord.conflict != null
        ? 'Review changes'
        : active
        ? 'Now listening'
        : book.readingLabel;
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
          child: _BookTint(
            book: book,
            enabled: tint,
            child: InkWell(
              onTap: onOpen,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: compact
                      ? 12
                      : wide
                      ? 22
                      : 16,
                  vertical: wide ? 16 : 12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Tooltip(
                              message: 'Reading status',
                              child: TextButton(
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                  ),
                                  backgroundColor: colors.surface.withValues(
                                    alpha: .65,
                                  ),
                                  minimumSize: const Size(40, 32),
                                  foregroundColor:
                                      book.planRecord.conflict != null
                                      ? colors.error
                                      : colors.primary,
                                ),
                                onPressed: onPlan,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Flexible(
                                      child: Text(
                                        label,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                    const Icon(
                                      Icons.expand_more_rounded,
                                      size: 18,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (!active)
                          IconButton(
                            tooltip: book.queued
                                ? 'Remove from Up Next'
                                : 'Add to Up Next',
                            icon: Icon(
                              book.queued
                                  ? Icons.playlist_add_check_rounded
                                  : Icons.playlist_add_rounded,
                              color: book.queued ? colors.primary : null,
                            ),
                            onPressed: onQueue,
                          ),
                        _Actions(book, onEdit, onFavorite),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        TweenAnimationBuilder<double>(
                          key: ValueKey(book.key),
                          duration: MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          tween: Tween(begin: 0, end: 1),
                          builder: (_, value, cover) => Transform.translate(
                            offset: Offset(0, (1 - value) * 5),
                            child: Opacity(
                              opacity: .65 + value * .35,
                              child: cover,
                            ),
                          ),
                          child: Transform.rotate(
                            angle: wide ? -.017 : -.012,
                            child: SizedBox(
                              width: compact
                                  ? 84
                                  : wide
                                  ? 184
                                  : active
                                  ? 90
                                  : 126,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(9),
                                  boxShadow: [
                                    BoxShadow(
                                      color: colors.shadow.withValues(
                                        alpha: .23,
                                      ),
                                      offset: const Offset(1, 9),
                                      blurRadius: 17,
                                      spreadRadius: -5,
                                    ),
                                  ],
                                ),
                                child: FittedBox(child: ShelfCover(book: book)),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: compact
                              ? 13
                              : wide
                              ? 24
                              : 16,
                        ),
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
                                  fontSize: wide ? 30 : 22,
                                  letterSpacing: wide ? -.45 : -.22,
                                  height: 1.14,
                                  fontWeight: FontWeight.bold,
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
                              const SizedBox(height: 4),
                              Row(
                                children: [
                                  Flexible(
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: colors.surface.withValues(
                                          alpha: .74,
                                        ),
                                        borderRadius: BorderRadius.circular(9),
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                          vertical: 5,
                                        ),
                                        child: _Availability(book),
                                      ),
                                    ),
                                  ),
                                  if (hasModes)
                                    IconButton(
                                      tooltip: 'Details',
                                      icon: const Icon(
                                        Icons.info_outline_rounded,
                                        size: 19,
                                      ),
                                      color: colors.primary,
                                      onPressed: onDetails,
                                    ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              _BookProgress(book),
                              if (!active &&
                                  place != null &&
                                  !book.planRecord.pending &&
                                  textOrigin.textSavedAt > 0) ...[
                                const SizedBox(height: 7),
                                Text(
                                  [
                                    'Text saved',
                                    if (textOrigin.textDevice != null)
                                      'on ${textOrigin.textDevice}',
                                    activityWhen(textOrigin.textSavedAt),
                                  ].join(' '),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                              if (!active &&
                                  book.lastDevice != null &&
                                  book.status == SyncState.synced) ...[
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Icon(
                                      switch (book.lastDevice) {
                                        'PC' => Icons.computer_rounded,
                                        'Tablet' =>
                                          Icons.tablet_android_rounded,
                                        _ => Icons.phone_android_rounded,
                                      },
                                      size: 15,
                                      color: colors.primary,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        'Last saved on ${book.lastDevice}',
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(color: colors.primary),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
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
                    SizedBox(height: active ? 6 : 10),
                    if (!active)
                      Divider(
                        color: colors.outlineVariant.withValues(alpha: .5),
                        height: 14,
                      ),
                    if (hasModes) ...[
                      _ModeBar(primary: primary, resume: onOpen, open: onMode!),
                      if (onDownload != null)
                        Center(
                          child: TextButton.icon(
                            onPressed: onDownload,
                            icon: const Icon(Icons.download_rounded, size: 18),
                            label: const Text('Download'),
                          ),
                        ),
                    ] else
                      Wrap(
                        spacing: wide ? 9 : 5,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            onPressed: onOpen,
                            icon: Icon(
                              active
                                  ? Icons.open_in_full_rounded
                                  : book.format != BookFormat.paired
                                  ? primary.icon
                                  : Icons.menu_book_rounded,
                            ),
                            label: Text(
                              active
                                  ? 'Open reader'
                                  : book.format != BookFormat.paired
                                  ? switch (primary) {
                                      ReaderMode.read =>
                                        place == null
                                            ? 'Read'
                                            : compact
                                            ? 'Resume'
                                            : 'Resume reading',
                                      ReaderMode.combined => 'Read & Listen',
                                      ReaderMode.listen =>
                                        book.started
                                            ? compact
                                                  ? 'Resume'
                                                  : 'Resume listening'
                                            : 'Listen',
                                    }
                                  : book.started
                                  ? 'Resume'
                                  : book.local == null
                                  ? 'Stream'
                                  : 'Read',
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: onDetails,
                            icon: const Icon(
                              Icons.info_outline_rounded,
                              size: 18,
                            ),
                            label: const Text('Details'),
                          ),
                          if (onDownload != null)
                            OutlinedButton.icon(
                              onPressed: onDownload,
                              icon: const Icon(
                                Icons.download_rounded,
                                size: 19,
                              ),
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
          SizedBox(height: wide ? 14 : 10),
          Material(
            color: Color.alphaBlend(
              excerptInk.withValues(alpha: .045),
              colors.surface,
            ),
            shape: RoundedRectangleBorder(
              side: BorderSide(color: excerptInk.withValues(alpha: .15)),
              borderRadius: BorderRadius.circular(18),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onMode != null && !active
                  ? () => onMode!(
                      reading != null || near == null
                          ? ReaderMode.read
                          : ReaderMode.combined,
                    )
                  : onOpen,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  wide ? 20 : 14,
                  4,
                  10,
                  wide ? 18 : 12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          reading != null
                              ? Icons.bookmark_rounded
                              : near != null
                              ? Icons.graphic_eq_rounded
                              : Icons.menu_book_rounded,
                          size: 17,
                          color: excerptInk,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            paragraph.chapter.isNotEmpty
                                ? wide && (reading != null || near != null)
                                      ? '${near == null ? 'Reading place' : 'Last heard'}  ·  ${paragraph.chapter}'
                                      : paragraph.chapter
                                : reading != null
                                ? 'Your reading place'
                                : near != null
                                ? 'Last heard'
                                : 'From the book',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: excerptInk,
                            ),
                          ),
                        ),
                        if (onThemes != null)
                          Tooltip(
                            message: 'Reading themes',
                            child: TextButton.icon(
                              onPressed: onThemes,
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                              ),
                              icon: const Text(
                                'Aa',
                                style: TextStyle(
                                  fontFamily: 'ReaderSerif',
                                  fontSize: 17,
                                ),
                              ),
                              label: const Text('Themes'),
                            ),
                          ),
                      ],
                    ),
                    Container(
                      decoration: BoxDecoration(
                        border: Border(
                          left: BorderSide(
                            color: excerptInk.withValues(alpha: .56),
                            width: 3,
                          ),
                        ),
                      ),
                      padding: const EdgeInsets.only(left: 13, right: 6),
                      child: Text(
                        _excerpt(paragraph.text, start),
                        maxLines: wide ? 4 : 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: preferences.justify
                            ? TextAlign.justify
                            : TextAlign.start,
                        style: readerStyle(theme, preferences, paragraph),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ] else if (wide && book.source != null) ...[
          const SizedBox(height: 24),
          Text(book.source!.server.name, style: theme.textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(
            book.differentEdition
                ? 'Another edition uses this book ID on your device. Assign a separate ID before importing it.'
                : book.ebookOffline
                ? 'The ebook and its illustrations are here. Connect to listen or download the complete book.'
                : 'Stream directly or download ${(book.source!.entry.packageBytes / 1048576).ceil()} MB to listen offline.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
        ?afterBook,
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

class TimingShortcut extends StatelessWidget {
  const TimingShortcut({
    super.key,
    required this.book,
    required this.open,
    this.edit,
  });
  final ShelfItem book;
  final VoidCallback? open, edit;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context), c = t.colorScheme;
    final tracks = book.local!.tracks;
    final seconds = tracks.fold<int>(0, (n, b) => n + b.durationMs) ~/ 1000;
    final time = seconds >= 3600
        ? '${seconds ~/ 3600} hr ${seconds ~/ 60 % 60} min'
        : seconds >= 60
        ? '${seconds ~/ 60} min'
        : '$seconds sec';
    final edited = book.local!.alignment['engine'] == 'corrected';
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Material(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: c.outlineVariant.withValues(alpha: .44)),
        ),
        color: c.surfaceContainerLow,
        child: LayoutBuilder(
          builder: (context, box) {
            final inline =
                box.maxWidth > 525 * MediaQuery.textScalerOf(context).scale(1);
            final info = Row(
              children: [
                CircleAvatar(
                  radius: 17,
                  backgroundColor: c.primary.withValues(alpha: .10),
                  child: Icon(
                    edited
                        ? Icons.playlist_add_check_circle_outlined
                        : Icons.graphic_eq_rounded,
                    color: c.primary,
                    size: 21,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        edited ? 'Corrected edition' : 'Word timing',
                        style: t.textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        '${tracks.length} ${tracks.length == 1 ? "track" : "tracks"}  ·  $time',
                        style: t.textTheme.bodySmall?.copyWith(
                          color: c.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
            if (!inline &&
                box.maxWidth >
                    295 * MediaQuery.textScalerOf(context).scale(1)) {
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                child: Row(
                  children: [
                    Expanded(
                      child: TextButton.icon(
                        onPressed: open,
                        icon: Icon(
                          edited
                              ? Icons.playlist_add_check_circle_outlined
                              : Icons.graphic_eq_rounded,
                          size: 19,
                        ),
                        label: const Text('Review timing'),
                      ),
                    ),
                    SizedBox(
                      height: 21,
                      child: VerticalDivider(color: c.outlineVariant),
                    ),
                    Expanded(
                      child: TextButton.icon(
                        onPressed: edit,
                        icon: const Icon(Icons.tune_rounded, size: 18),
                        label: const Text('Correct timing'),
                      ),
                    ),
                  ],
                ),
              );
            }
            final buttons = Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton(onPressed: open, child: const Text('Review timing')),
                TextButton.icon(
                  onPressed: edit,
                  icon: const Icon(Icons.tune_rounded, size: 18),
                  label: const Text('Correct timing'),
                ),
              ],
            );
            return Padding(
              padding: EdgeInsets.fromLTRB(14, 10, 10, inline ? 10 : 2),
              child: inline
                  ? Row(
                      children: [
                        Expanded(child: info),
                        buttons,
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [info, buttons],
                    ),
            );
          },
        ),
      ),
    );
  }
}
