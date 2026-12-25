import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';

RenderParagraph? readerParagraph(RenderObject? object) {
  if (object is RenderParagraph) return object;
  RenderParagraph? paragraph;
  object?.visitChildren((child) {
    paragraph ??= readerParagraph(child);
  });
  return paragraph;
}

/// Paint behind the actual laid-out characters. Inserting padded widgets in
/// the text would change wrapping, selection, and the book's UTF-16 offsets.
typedef TextMark = ({TextRange range, Color color, bool search});

class ReadingMarker extends SingleChildRenderObjectWidget {
  const ReadingMarker({
    super.key,
    required this.range,
    this.saved = const [],
    required this.color,
    required super.child,
  });

  final TextRange range;
  final List<TextMark> saved;
  final Color color;

  @override
  RenderReadingMarker createRenderObject(BuildContext context) =>
      RenderReadingMarker(range, color, saved);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderReadingMarker renderObject,
  ) => renderObject.update(range, color, saved);
}

class RenderReadingMarker extends RenderProxyBox {
  RenderReadingMarker(this._range, this._color, this._saved);
  List<TextMark> _saved;
  TextRange _range;
  Color _color;

  void update(TextRange range, Color color, List<TextMark> saved) {
    if (_range == range && _color == color && listEquals(_saved, saved)) {
      return;
    }
    _saved = saved;
    _range = range;
    _color = color;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final paragraph = readerParagraph(child);
    if (paragraph != null && _saved.isNotEmpty) {
      final origin =
          offset + paragraph.localToGlobal(Offset.zero, ancestor: this);
      final paint = Paint();
      for (final mark in _saved) {
        final range = mark.range;
        paint.color = mark.search
            ? mark.color.withValues(alpha: .18)
            : mark.color;
        for (final box in paragraph.getBoxesForSelection(
          TextSelection(baseOffset: range.start, extentOffset: range.end),
        )) {
          context.canvas.drawRRect(
            RRect.fromRectAndRadius(
              box.toRect().shift(origin),
              const Radius.circular(3),
            ),
            paint,
          );
        }
      }
    }
    if (paragraph != null && _range.isValid && !_range.isCollapsed) {
      final origin =
          offset + paragraph.localToGlobal(Offset.zero, ancestor: this);
      final paint = Paint()..color = _color;
      void draw(Rect box) {
        final rect = Rect.fromLTRB(
          box.left - 2.5,
          box.top - 1,
          box.right + 2.5,
          box.bottom + 1,
        );
        context.canvas.drawRRect(
          RRect.fromRectAndRadius(rect.shift(origin), const Radius.circular(5)),
          paint,
        );
      }

      // One line can contain several adjoining runs (e.g. italic words).
      Rect? previous;
      for (final box in paragraph.getBoxesForSelection(
        TextSelection(baseOffset: _range.start, extentOffset: _range.end),
      )) {
        final current = box.toRect();
        if (current.isEmpty) continue;
        if (previous != null &&
            previous.inflate(0.5).overlaps(current) &&
            (previous.center.dy - current.center.dy).abs() <
                current.height / 2) {
          previous = previous.expandToInclude(current);
        } else {
          if (previous != null) draw(previous);
          previous = current;
        }
      }
      if (previous != null) draw(previous);
    }
    if (paragraph != null && _saved.isNotEmpty && _saved.last.search) {
      final mark = _saved.last;
      final origin =
          offset + paragraph.localToGlobal(Offset.zero, ancestor: this);
      final line = Paint()
        ..color = mark.color
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round;
      for (final box in paragraph.getBoxesForSelection(
        TextSelection(
          baseOffset: mark.range.start,
          extentOffset: mark.range.end,
        ),
      )) {
        final rect = box.toRect().shift(origin);
        context.canvas.drawLine(rect.bottomLeft, rect.bottomRight, line);
      }
    }
    super.paint(context, offset);
  }
}

class ChapterOrnament extends StatelessWidget {
  const ChapterOrnament({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final accent = colors.brightness == Brightness.dark
        ? colors.primary
        : const Color(0xffa77839);
    return ExcludeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 36,
            child: Divider(color: accent.withValues(alpha: 0.55)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Transform.rotate(
              angle: 0.7854,
              child: SizedBox.square(
                dimension: 6,
                child: ColoredBox(color: accent),
              ),
            ),
          ),
          SizedBox(
            width: 36,
            child: Divider(color: accent.withValues(alpha: 0.55)),
          ),
        ],
      ),
    );
  }
}

/// Expose the original UTF-16 selection, including when the text contains
/// inline formatting or the same phrase elsewhere in the book.
class ReadingSelection extends StatefulWidget {
  const ReadingSelection({
    super.key,
    required this.onChanged,
    required this.child,
  });
  final ValueChanged<TextRange?> onChanged;
  final Widget child;
  @override
  State<ReadingSelection> createState() => _ReadingSelectionState();
}

class _ReadingSelectionState extends State<ReadingSelection> {
  final _notifier = SelectionListenerNotifier();

  @override
  void initState() {
    super.initState();
    _notifier.addListener(_changed);
  }

  void _changed() {
    final range = _notifier.selection.range;
    final a = range?.startOffset;
    final b = range?.endOffset;
    widget.onChanged(
      a == null || b == null || a == b
          ? null
          : TextRange(start: a < b ? a : b, end: a < b ? b : a),
    );
  }

  @override
  void dispose() {
    widget.onChanged(null);
    _notifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      SelectionListener(selectionNotifier: _notifier, child: widget.child);
}
