import 'dart:io';

import 'package:flutter/material.dart';

import 'standalone.dart';

enum AddChoice { ebook, audio, pair, prepared, bulk, synchronization }

Future<AddChoice?> showAddBooks(BuildContext context) =>
    showModalBottomSheet<AddChoice>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (ctx) {
        final theme = Theme.of(ctx), colors = theme.colorScheme;
        Widget option(
          AddChoice value,
          IconData icon,
          String title,
          String hint,
          Color surface,
          Color ink,
        ) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Material(
            color: colors.surfaceContainerLowest,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(17),
              side: BorderSide(
                color: colors.outlineVariant.withValues(alpha: .6),
              ),
            ),
            child: ListTile(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(17),
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 6,
              ),
              leading: Container(
                width: 44,
                height: 48,
                decoration: BoxDecoration(
                  color: surface,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(icon, color: ink),
              ),
              title: Text(
                title,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              subtitle: Text(hint),
              trailing: const Icon(Icons.chevron_right_rounded, size: 19),
              onTap: () => Navigator.pop(ctx, value),
            ),
          ),
        );
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Add books',
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontFamily: 'ReaderSerif',
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 18),
                option(
                  AddChoice.ebook,
                  Icons.auto_stories_rounded,
                  'Ebook',
                  'Read an EPUB without narration',
                  colors.primaryContainer,
                  colors.onPrimaryContainer,
                ),
                option(
                  AddChoice.audio,
                  Icons.headphones_rounded,
                  'Audiobook',
                  'One or more MP3, M4B, M4A or WAV files',
                  colors.tertiaryContainer,
                  colors.onTertiaryContainer,
                ),
                if (Platform.isWindows)
                  option(
                    AddChoice.pair,
                    Icons.auto_awesome_rounded,
                    'Ebook + audiobook',
                    'Match narration to an EPUB on this PC',
                    colors.secondaryContainer,
                    colors.onSecondaryContainer,
                  ),
                option(
                  AddChoice.prepared,
                  Icons.inventory_2_outlined,
                  'Prepared book',
                  'Open a DoBooks .abook file',
                  colors.surfaceContainerHighest,
                  colors.onSurface,
                ),
                option(
                  AddChoice.bulk,
                  Icons.playlist_add_rounded,
                  'Bulk import',
                  Platform.isWindows
                      ? 'Files, folders and import queue'
                      : 'Select multiple books and review imports',
                  colors.primaryContainer,
                  colors.onPrimaryContainer,
                ),
                if (Platform.isWindows)
                  option(
                    AddChoice.synchronization,
                    Icons.graphic_eq_rounded,
                    'Synchronization',
                    'Prepare multiple pairs and review timing',
                    colors.secondaryContainer,
                    colors.onSecondaryContainer,
                  ),
                const SizedBox(height: 8),
                Text(
                  Platform.isWindows
                      ? 'You can also drop files onto your library.'
                      : 'For synchronized reading, prepare the pair on Windows and open it here.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

Future<List<BookInput>?> reviewTracks(
  BuildContext context,
  List<BookInput> selection, {
  bool sorted = false,
  String action = 'Add audiobook',
}) {
  final tracks = List<BookInput>.of(selection);
  if (!sorted) tracks.sort((a, b) => naturalFileOrder(a.name, b.name));
  return showDialog<List<BookInput>>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, change) {
        void move(int from, int to) =>
            change(() => tracks.insert(to, tracks.removeAt(from)));
        return AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 12,
          ),
          title: const Text('Recording order'),
          contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          content: SizedBox(
            width: 470,
            height: (tracks.length * 76.0 + 14).clamp(120.0, 440.0),
            child: ListView.builder(
              itemCount: tracks.length,
              itemBuilder: (_, i) => Row(
                children: [
                  SizedBox(
                    width: 32,
                    child: Text('${i + 1}', textAlign: TextAlign.center),
                  ),
                  Expanded(
                    child: Text(
                      tracks[i].name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Move earlier',
                    onPressed: i == 0 ? null : () => move(i, i - 1),
                    icon: const Icon(Icons.arrow_upward_rounded),
                  ),
                  IconButton(
                    tooltip: 'Move later',
                    onPressed: i + 1 == tracks.length
                        ? null
                        : () => move(i, i + 1),
                    icon: const Icon(Icons.arrow_downward_rounded),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, tracks),
              child: Text(action),
            ),
          ],
        );
      },
    ),
  );
}
