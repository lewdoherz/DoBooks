import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'book_search.dart';
import 'chapter_directory.dart';
import 'chapters.dart';
import 'reading_navigation.dart';
import 'timeline.dart';

typedef SearchChoice = ({BookHit hit, CueSpan? span, bool play});

class SearchPanel extends StatefulWidget {
  const SearchPanel({
    super.key,
    required this.session,
    required this.chapters,
    required this.timeline,
    required this.navigation,
    required this.onPick,
    required this.close,
    required this.rail,
    required this.focus,
  });
  final SearchSession session;
  final ChapterIndex chapters;
  final BookTimeline timeline;
  final ReadingNavigation navigation;
  final ValueChanged<SearchChoice> onPick;
  final VoidCallback close;
  final bool rail;
  final FocusNode focus;
  @override
  State<SearchPanel> createState() => _SearchPanelState();
}

class _SearchPanelState extends State<SearchPanel> {
  SearchSession get session => widget.session;
  late final _text = TextEditingController(text: session.query);
  late final ScrollController _scroll =
      ScrollController(
        initialScrollOffset: session.scroll,
        keepScrollOffset: false,
      )..addListener(() {
        if (_scroll.hasClients) session.scroll = _scroll.offset;
      });
  Timer? _debounce;
  bool _pending = false;

  @override
  void dispose() {
    _debounce?.cancel();
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _search() {
    _debounce?.cancel();
    setState(() {
      _pending = false;
      if (session.query != _text.text && _scroll.hasClients) _scroll.jumpTo(0);
      session.search(_text.text);
    });
  }

  void _pick(int i, bool play) {
    final hit = session.hits[i];
    final span = hit.audio(session.index.book, widget.navigation);
    setState(() => session.selected = i);
    widget.focus.unfocus();
    widget.onPick((hit: hit, span: span, play: play));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), c = theme.colorScheme;
    final hits = session.hits;
    final blank = _text.text.trim().isEmpty;
    return LayoutBuilder(
      builder: (context, box) {
        final short = box.maxHeight < 240;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!widget.rail && !short)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 8, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Find in book',
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontFamily: 'ReaderSerif',
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close search',
                      onPressed: widget.close,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
            if (box.maxHeight >= 60)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  12,
                  short ? 0 : 6,
                  12,
                  short ? 0 : 8,
                ),
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.escape):
                        widget.close,
                  },
                  child: TextField(
                    focusNode: widget.focus,
                    autofocus: true,
                    controller: _text,
                    textInputAction: TextInputAction.search,
                    inputFormatters: [LengthLimitingTextInputFormatter(160)],
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: c.surfaceContainerHigh,
                      hintText: 'Find in book',
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: blank
                          ? null
                          : IconButton(
                              tooltip: 'Clear search',
                              onPressed: () {
                                _text.clear();
                                _search();
                                widget.focus.requestFocus();
                              },
                              icon: const Icon(Icons.close_rounded, size: 19),
                            ),
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none,
                      ),
                    ),
                    onChanged: (_) {
                      _debounce?.cancel();
                      setState(() => _pending = true);
                      _debounce = Timer(
                        const Duration(milliseconds: 180),
                        _search,
                      );
                    },
                    onSubmitted: (_) {
                      _search();
                      if (hits.isNotEmpty) _pick(0, false);
                    },
                  ),
                ),
              ),
            if (!short && !blank && hits.isNotEmpty && !_pending)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 5, 14, 10),
                child: Text(
                  '${hits.length}${session.more ? '+' : ''} ${hits.length == 1 ? 'match' : 'matches'}',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: c.primary,
                    letterSpacing: .3,
                  ),
                ),
              ),
            Expanded(
              child: _pending
                  ? const SizedBox.shrink()
                  : hits.isEmpty
                  ? SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 24,
                      ),
                      child: Column(
                        children: [
                          Icon(
                            blank
                                ? Icons.manage_search_rounded
                                : Icons.search_off_rounded,
                            color: c.primary,
                            size: 34,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            blank
                                ? 'Search the whole book'
                                : 'No matches found',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontFamily: 'ReaderSerif',
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            blank
                                ? 'Find a name, word or phrase. Preview a passage without losing your place.'
                                : 'Try a shorter phrase or check the spelling.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: c.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    )
                  : ListView.builder(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(10, 0, 10, 14),
                      itemCount: hits.length + (session.more ? 1 : 0),
                      itemBuilder: (context, i) {
                        if (i == hits.length) {
                          return TextButton(
                            onPressed: () => setState(session.load),
                            child: const Text('Show more matches'),
                          );
                        }
                        final hit = hits[i];
                        final chapter = widget.chapters.forBlock(hit.first);
                        final cue = hit
                            .audio(session.index.book, widget.navigation)
                            ?.first;
                        final absolute = cue == null
                            ? null
                            : widget.timeline.positionMs(
                                cue.track,
                                cue.startMs,
                              );
                        final stamp = cue == null
                            ? 'Text only'
                            : absolute == null
                            ? 'File ${cue.track + 1} · ${readerTime(cue.startMs)}'
                            : readerTime(absolute);
                        final (before, match, after) = session.index.snippet(
                          hit,
                        );
                        final active = session.selected == i;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 7),
                          child: Material(
                            color: active ? c.secondaryContainer : c.surface,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(15),
                              side: BorderSide(
                                color: active
                                    ? c.primary
                                    : c.outlineVariant.withValues(alpha: .55),
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              key: ValueKey('book-hit-$i'),
                              onTap: () => _pick(i, false),
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  10,
                                  10,
                                  12,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                widget
                                                    .chapters
                                                    .entries[chapter]
                                                    .title,
                                                style: theme
                                                    .textTheme
                                                    .labelLarge
                                                    ?.copyWith(
                                                      color: c.primary,
                                                      fontWeight:
                                                          FontWeight.bold,
                                                    ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                              Text(
                                                stamp,
                                                style: theme
                                                    .textTheme
                                                    .labelSmall
                                                    ?.copyWith(
                                                      color: c.onSurfaceVariant,
                                                    ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        if (cue != null)
                                          IconButton.filledTonal(
                                            tooltip: 'Listen to match ${i + 1}',
                                            onPressed: () => _pick(i, true),
                                            icon: const Icon(
                                              Icons.play_arrow_rounded,
                                            ),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 6),
                                    Text.rich(
                                      TextSpan(
                                        children: [
                                          TextSpan(text: before),
                                          TextSpan(
                                            text: match,
                                            style: TextStyle(
                                              backgroundColor: c.primary,
                                              color: c.onPrimary,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          TextSpan(text: after),
                                        ],
                                      ),
                                      style: theme.textTheme.bodyLarge
                                          ?.copyWith(
                                            fontFamily: 'ReaderSerif',
                                            height: 1.38,
                                          ),
                                    ),
                                  ],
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
      },
    );
  }
}
