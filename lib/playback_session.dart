import 'dart:async';

import 'package:flutter/material.dart';

import 'bookshelf.dart';
import 'notebook.dart';
import 'unified_shelf.dart';

/// The reader is the sole owner of the decoder, media session and save queue.
/// Shelf and detail controls issue commands to that same reader.
typedef PlayerSnapshot = ({
  String chapter,
  int position,
  int duration,
  bool playing,
  bool available,
});

class PlaybackSession {
  PlaybackSession(this.item, this.invalidate);
  final ShelfItem item;
  final VoidCallback invalidate;
  final _done = Completer<void>();
  Future<void> get closed => _done.future;
  bool collapsed = false;
  final state = ValueNotifier<PlayerSnapshot?>(null);
  VoidCallback? toggle, restore, checkPosition;
  ValueChanged<int>? skip;
  ValueChanged<LibraryJump>? visit;
  void Function({ShelfItem? switchTo})? close;

  void showShelf(PlayerSnapshot value) {
    if (_done.isCompleted) return;
    collapsed = true;
    state.value = value;
    invalidate();
  }

  void expand() {
    if (_done.isCompleted || !collapsed) return;
    collapsed = false;
    invalidate();
    restore?.call();
  }

  void finish() {
    if (_done.isCompleted) return;
    state.value = null;
    _done.complete();
  }

  void dispose() {
    checkPosition = null;
    toggle = null;
    restore = null;
    skip = null;
    visit = null;
    close = null;
    state.dispose();
  }
}

String miniTime(int ms) {
  final d = Duration(milliseconds: ms);
  final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  if (d.inHours == 0) return '${d.inMinutes}:$seconds';
  final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  return '${d.inHours}:$minutes:$seconds';
}

class MiniPlayer extends StatelessWidget {
  const MiniPlayer(this.session, {super.key, this.onOpen});
  final PlaybackSession session;
  final VoidCallback? onOpen;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final w = MediaQuery.sizeOf(context).width;
    final wide = w >= 700;
    final ink = colors.onPrimary;
    return ValueListenableBuilder(
      valueListenable: session.state,
      builder: (context, now, child) {
        if (now == null || !session.collapsed) return const SizedBox.shrink();
        final caption = now.chapter;
        final total = now.duration;
        final fraction = total > 0
            ? (now.position / total).clamp(0.0, 1.0)
            : null;
        final clock = miniTime(now.position);
        final open = onOpen ?? session.expand;
        Widget skip(bool forward) => IconButton(
          tooltip: forward ? 'Forward 15 seconds' : 'Back 15 seconds',
          icon: Stack(
            alignment: Alignment.center,
            children: [
              Transform.flip(
                flipX: forward,
                child: const Icon(Icons.replay_rounded, size: 32),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Text(
                  '15',
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 9,
                    color: ink,
                  ),
                ),
              ),
            ],
          ),
          onPressed: now.available
              ? () => session.skip?.call(forward ? 15000 : -15000)
              : null,
        );
        return Material(
          color: colors.surface,
          child: SafeArea(
            top: false,
            child: Center(
              heightFactor: 1,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1240),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    wide ? 18 : 8,
                    5,
                    wide ? 18 : 8,
                    8,
                  ),
                  child: Material(
                    color: colors.primary,
                    borderRadius: BorderRadius.circular(20),
                    clipBehavior: Clip.antiAlias,
                    child: IconTheme(
                      data: IconThemeData(color: ink),
                      child: Theme(
                        data: theme.copyWith(
                          iconButtonTheme: IconButtonThemeData(
                            style: IconButton.styleFrom(
                              foregroundColor: ink,
                              disabledForegroundColor: ink.withValues(
                                alpha: .4,
                              ),
                            ),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Semantics(
                                    button: true,
                                    label: 'Return to reader',
                                    child: InkWell(
                                      onTap: open,
                                      child: Padding(
                                        padding: EdgeInsets.fromLTRB(
                                          wide ? 20 : 11,
                                          10,
                                          3,
                                          10,
                                        ),
                                        child: Row(
                                          children: [
                                            SizedBox(
                                              width: wide ? 39 : 33,
                                              height: wide ? 55 : 47,
                                              child: child,
                                            ),
                                            SizedBox(width: wide ? 15 : 10),
                                            Expanded(
                                              child: Column(
                                                mainAxisSize: MainAxisSize.min,
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    session.item.title,
                                                    style: TextStyle(
                                                      fontFamily: 'ReaderSerif',
                                                      fontWeight:
                                                          FontWeight.bold,
                                                      fontSize: wide ? 19 : 16,
                                                      color: ink,
                                                    ),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                  const SizedBox(height: 3),
                                                  Text(
                                                    wide
                                                        ? caption
                                                        : '$clock  ·  $caption',
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: theme
                                                        .textTheme
                                                        .bodySmall
                                                        ?.copyWith(
                                                          color: ink.withValues(
                                                            alpha: .85,
                                                          ),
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
                                if (wide)
                                  Text(
                                    total > 0
                                        ? '$clock  /  ${miniTime(total)}'
                                        : clock,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: ink,
                                    ),
                                  ),
                                if (wide) const SizedBox(width: 18),
                                if (w >= 360) skip(false),
                                IconButton.filled(
                                  tooltip: now.playing ? 'Pause' : 'Play',
                                  style: IconButton.styleFrom(
                                    backgroundColor: ink,
                                    foregroundColor: colors.primary,
                                  ),
                                  icon: Icon(
                                    now.playing
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                    size: 29,
                                  ),
                                  onPressed: now.available
                                      ? session.toggle
                                      : null,
                                ),
                                if (w >= 440) skip(true),
                                IconButton(
                                  tooltip: 'Close book',
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    size: 20,
                                  ),
                                  onPressed: () => session.close?.call(),
                                ),
                                if (wide) const SizedBox(width: 8),
                              ],
                            ),
                            if (fraction != null)
                              LinearProgressIndicator(
                                value: fraction,
                                color: ink,
                                backgroundColor: ink.withValues(alpha: .2),
                                minHeight: 3,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      child: FittedBox(child: ShelfCover(book: session.item)),
    );
  }
}
