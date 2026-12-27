import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'annotations.dart';
import 'library.dart';
import 'details_store.dart';
import 'passage_store.dart';
import 'remote_library.dart';
import 'unified_shelf.dart';

/// A small local preview for the selected edition. It doesn't open a store,
/// start another sync or take control of playback.
class DeskNotebook extends StatefulWidget {
  const DeskNotebook({
    super.key,
    required this.book,
    required this.library,
    required this.open,
  });
  final ShelfItem book;
  final BookLibrary library;
  final VoidCallback? open;
  @override
  State<DeskNotebook> createState() => _DeskNotebookState();
}

class _DeskNotebookState extends State<DeskNotebook> {
  late final future = _read(widget.book, widget.library);
  static Future<(int, String)> _read(
    ShelfItem item,
    BookLibrary library,
  ) async {
    try {
      final source = item.source;
      final local = item.local;
      final digest = local == null
          ? source!.entry.syncManifest ?? source.entry.revision
          : await RemoteLibrary.manifestHash(local);
      final f = File(
        p.join(
          PassageStore.directory(library).path,
          '${editionKey(item.id, digest)}.json',
        ),
      );
      if (!await f.exists()) return (0, '');
      final entries =
          (await PassageStore.read(f)).records.entries
              .where((e) => e.value != null)
              .toList()
            ..sort((a, b) {
              final x = PassageId.pinned(a.key), y = PassageId.pinned(b.key);
              return x != y
                  ? (x ? -1 : 1)
                  : (PassageId.created(b.key)?.millisecondsSinceEpoch ?? 0)
                        .compareTo(
                          PassageId.created(a.key)?.millisecondsSinceEpoch ?? 0,
                        );
            });
      String excerpt(Passage mark) {
        if (mark.note.isNotEmpty) return mark.note;
        final b = local?.blocks.where((b) => b.id == mark.block).firstOrNull;
        if (b == null || mark.end > b.text.length) return '';
        return b.text.substring(mark.start, mark.end);
      }

      return (
        entries.length,
        entries
                .map((e) => excerpt(e.value!))
                .where((v) => v.isNotEmpty)
                .firstOrNull ??
            '',
      );
    } catch (_) {
      return (0, '');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context), c = t.colorScheme;
    return FutureBuilder<(int, String)>(
      future: future,
      builder: (context, snap) {
        final (n, text) = snap.data ?? (0, '');
        return Material(
          color: c.primary.withValues(alpha: .07),
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: widget.open,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.bookmarks_outlined,
                        size: 17,
                        color: c.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          n == 0 ? 'Book notebook' : '$n saved in this book',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.textTheme.labelLarge?.copyWith(
                            color: c.primary,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.arrow_forward_rounded,
                        size: 16,
                        color: c.primary,
                      ),
                    ],
                  ),
                  const SizedBox(height: 7),
                  Text(
                    text.isEmpty ? widget.book.title : text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.textTheme.bodyLarge?.copyWith(
                      fontFamily: 'ReaderSerif',
                      height: 1.27,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
