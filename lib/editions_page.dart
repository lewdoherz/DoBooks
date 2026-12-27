import 'package:flutter/material.dart';

import 'linked_preparation.dart';
import 'preparation.dart';
import 'book.dart';
import 'book_names.dart';
import 'bookshelf.dart';
import 'editions.dart';
import 'correction_upgrade.dart';
import 'reading_sync.dart';
import 'unified_shelf.dart';

IconData _icon(ShelfItem book) => switch (book.format) {
  BookFormat.ebook => Icons.auto_stories_outlined,
  BookFormat.audiobook => Icons.headphones_rounded,
  BookFormat.paired => Icons.library_music_outlined,
};

/// One compact switcher shared by the Bookshelf and Reading desk.
class LinkedFormats extends StatelessWidget {
  const LinkedFormats(
    this.members, {
    super.key,
    this.open,
    this.manage,
    this.preferred,
  });
  final ShelfItem? preferred;
  final List<ShelfItem> members;
  final ValueChanged<ShelfItem>? open;
  final VoidCallback? manage;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context), c = t.colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 8, 10),
      margin: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        color: c.surfaceContainerLow,
        border: Border.all(color: c.outlineVariant.withValues(alpha: .72)),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: members.length > 2 ? 48 : 38,
                height: 42,
                child: Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    for (final (i, b)
                        in members.take(3).indexed.toList().reversed)
                      Positioned(
                        left: 11.0 * i,
                        child: Transform.rotate(
                          angle: (i - 1) * .07,
                          child: SizedBox(
                            width: 24,
                            child: FittedBox(child: ShelfCover(book: b)),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Linked editions',
                  style: t.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                    fontFamily: 'ReaderSerif',
                  ),
                ),
              ),
              TextButton(onPressed: manage, child: const Text('Manage')),
            ],
          ),
          if (members.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 6, 6, 4),
              child: Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  for (final (i, b) in members.take(4).indexed)
                    Material(
                      color: i == 0 ? c.primaryContainer : c.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(13),
                        side: BorderSide(
                          color: i == 0
                              ? c.primary.withValues(alpha: .42)
                              : c.outlineVariant,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: open == null ? null : () => open!(b),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _icon(b),
                                size: 18,
                                color: i == 0
                                    ? c.onPrimaryContainer
                                    : c.primary,
                              ),
                              const SizedBox(width: 9),
                              Flexible(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      b.local?.alignment['engine'] ==
                                              'corrected'
                                          ? 'Corrected timing'
                                          : members.any(
                                              (c) => correctionOf(b, c),
                                            )
                                          ? 'Original'
                                          : b.format.label,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: t.textTheme.labelLarge?.copyWith(
                                        color: i == 0
                                            ? c.onPrimaryContainer
                                            : c.onSurface,
                                      ),
                                    ),
                                    Text(
                                      [
                                        if (i == 0) 'Selected',
                                        if (b == preferred) 'Default',
                                        if (b.format.text &&
                                            b.plan.textPlace != null)
                                          '${b.plan.textPlace!.percent}% read'
                                        else if (b.started)
                                          'Track ${b.progress.track + 1}'
                                        else if (i != 0)
                                          b.location,
                                      ].join(' · '),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: t.textTheme.labelSmall?.copyWith(
                                        color: i == 0
                                            ? c.onPrimaryContainer
                                            : c.onSurfaceVariant,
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
                  if (members.length > 4)
                    TextButton(
                      onPressed: manage,
                      child: Text('+${members.length - 4} more'),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class EditionsPage extends StatefulWidget {
  const EditionsPage({
    super.key,
    required this.model,
    required this.initial,
    this.onPrepared,
    this.onDefault,
    this.playing,
    this.player,
  });
  final void Function(LinkedPreparation, String)? onPrepared;
  final Editions model;
  final ValueChanged<ShelfItem>? onDefault;
  final ShelfItem initial;
  final String? playing;
  final Widget? player;
  @override
  State<EditionsPage> createState() => _EditionsPageState();
}

class _EditionsPageState extends State<EditionsPage> {
  late ShelfItem focus = widget.initial;
  Editions get model => widget.model;
  bool busy = false;
  String? notice;
  final search = TextEditingController();
  final scroll = ScrollController();

  @override
  void dispose() {
    search.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<ShelfItem?> _choose(List<ShelfItem> options, String kind) async {
    if (options.length == 1) return options.single;
    return showDialog<ShelfItem>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('Choose $kind'),
        children: [
          for (final b in options)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, b),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: SizedBox(
                  width: 36,
                  height: 54,
                  child: FittedBox(child: ShelfCover(book: b)),
                ),
                title: Text(b.title),
                subtitle: Text([b.editionInfo, b.id].join('\n')),
              ),
            ),
        ],
      ),
    );
  }

  Widget _prepare(List<ShelfItem> members) {
    final texts = members.where((b) => b.format == BookFormat.ebook).toList();
    final recordings = members
        .where((b) => b.format == BookFormat.audiobook)
        .toList();
    if (texts.isEmpty || recordings.isEmpty) return const SizedBox.shrink();
    final ebooks = texts.where(LinkedPreparation.available).toList();
    final audio = recordings.where(LinkedPreparation.available).toList();
    final ready =
        widget.onPrepared != null && ebooks.isNotEmpty && audio.isNotEmpty;
    return Card(
      elevation: 0,
      color: Theme.of(context).colorScheme.secondaryContainer
          .withValues(alpha: .56),
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Read & Listen',
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                fontFamily: 'ReaderSerif',
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              ready
                  ? 'Align the installed text and recordings as a new edition. Your originals stay separate.'
                  : widget.playing != null && widget.onPrepared == null
                  ? 'Close playback before preparing a new edition on Windows.'
                  : 'To prepare a synchronized edition, download a full ebook and audiobook on Windows and resolve any details conflicts.',
            ),
            if (ready) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: busy
                    ? null
                    : () => run(() async {
                        final text = await _choose(ebooks, 'an ebook');
                        if (!mounted || text == null) return null;
                        final sound = await _choose(audio, 'an audiobook');
                        if (!mounted || sound == null) return null;
                        final pair = await LinkedPreparation.select(
                          text,
                          sound,
                        );
                        if (!mounted) return null;
                        final output = await Navigator.push<String>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => PreparationScreen(linked: pair),
                          ),
                        );
                        if (mounted && output != null) {
                          widget.onPrepared!(pair, output);
                          Navigator.pop(context);
                        }
                        return null;
                      }),
                icon: const Icon(Icons.graphic_eq),
                label: const Text('Prepare Read & Listen'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void select(ShelfItem b) {
    search.clear();
    if (scroll.hasClients) scroll.jumpTo(0);
    setState(() {
      focus = b;
      notice = null;
    });
  }

  Future<void> run(Future<String?> Function() job) async {
    if (busy) return;
    setState(() {
      busy = true;
      notice = null;
    });
    String? message;
    try {
      message = await job();
    } on FormatException catch (e) {
      message = e.message;
    } catch (_) {
      message = 'Could not update this edition. Check storage and the library connection.';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          notice = message;
        });
        if (message != null && scroll.hasClients) scroll.jumpTo(0);
      }
    }
  }

  Future<void> change(ShelfItem b, {bool remove = false}) => run(() async {
    if (remove) {
      await model.unlink(b);
      return 'Edition unlinked. All progress and notes are still here.';
    }
    await model.link(focus, b);
    search.clear();
    return 'Linked on the shelf. Each edition keeps its own place.';
  });

  Future<void> copy(ShelfItem from, ShelfItem to, bool text) => run(() async {
    final change = await model.preview(from, to, text: text);
    if (!mounted) return null;
    final place = change.reading;
    final before = text
        ? change.targetText?.label ?? 'No reading position'
        : recordingPlace(change.targetAudio);
    final after = text ? place!.label : recordingPlace(change.listening!);
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          text ? 'Copy reading position?' : 'Copy listening position?',
        ),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('From ${from.title} · ${from.format.label}'),
            const SizedBox(height: 12),
            Text(
              '${to.title} · ${to.format.label}',
              style: Theme.of(ctx).textTheme.titleMedium,
            ),
            Text('Current  ·  $before'),
            Text(
              'New  ·  $after',
              style: TextStyle(
                color: Theme.of(ctx).colorScheme.primary,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 12),
            if (place != null)
              Text(
                change.target.blocks[place.block].text,
                style: const TextStyle(fontFamily: 'ReaderSerif', height: 1.5),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
              )
            else
              const Text(
                'The track lengths match within one second. Verify that this is the same recording.',
              ),
            const SizedBox(height: 14),
            const Text(
              'Only the destination position changes. Notes, history and the original position stay in place.',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Copy position'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return null;
    await model.apply(change);
    return !text && to.canSync && to.status != SyncState.synced
        ? 'Copied locally. Check sync on the shelf.'
        : 'Position copied to ${to.title} · ${to.format.label}.';
  });

  Future<void> upgrade(ShelfItem from, ShelfItem to) => run(() async {
    setState(
      () => notice = 'Verifying the text and recording. Large audiobooks can take a moment.',
    );
    if (scroll.hasClients) scroll.jumpTo(0);
    final update = await CorrectionUpgrade.review(model, from, to);
    if (!mounted) return null;
    if (update.empty) {
      return 'No missing positions or saved passages to copy. Existing positions stay in place.';
    }
    var read = update.reading != null,
        listen = update.listening != null,
        notes = update.passages.isNotEmpty;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: const Text('Continue in corrected edition'),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(to.title, style: Theme.of(ctx).textTheme.titleMedium),
              const SizedBox(height: 8),
              const Text(
                'Text and recording verified. Choose what to copy from the original. Existing positions and notes stay in place.',
              ),
              if (update.reading case final copy?)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: read,
                  onChanged: (v) => refresh(() => read = v!),
                  title: const Text('Reading position'),
                  subtitle: Text(copy.reading!.label),
                ),
              if (update.listening case final copy?)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: listen,
                  onChanged: (v) => refresh(() => listen = v!),
                  title: const Text('Listening position'),
                  subtitle: Text(recordingPlace(copy.listening!)),
                ),
              if (update.passages.isNotEmpty)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: notes,
                  onChanged: (v) => refresh(() => notes = v!),
                  title: const Text('Notebook'),
                  subtitle: Text(
                    '${update.passages.length} new saved ${update.passages.length == 1 ? "passage" : "passages"}',
                  ),
                ),
              Text(
                to.source == null
                    ? 'Copies stay on this device until this edition is shared.'
                    : 'Changes to this edition will sync with ${to.source!.server.name}.',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: read || listen || notes
                  ? () => Navigator.pop(ctx, true)
                  : null,
              child: const Text('Copy selected'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || ok != true) return null;
    await update.apply(read: read, listen: listen, notebook: notes);
    if (mounted) focus = to;
    return 'Copied to the corrected edition. The original is unchanged.';
  });

  Future<void> fill(EditionSuggestions edits) => run(() async {
    final choices = edits.fields;
    final checked = choices.keys.toSet();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: const Text('Fill missing details?'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('From ${focus.title} · ${focus.format.label}'),
              const SizedBox(height: 10),
              Text(
                'Apply to ${edits.to.title} · ${edits.to.format.label}',
                style: Theme.of(ctx).textTheme.titleSmall,
              ),
              for (final field in choices.entries)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(field.key),
                  subtitle: Text(field.value),
                  secondary: field.key == 'Cover'
                      ? SizedBox(
                          width: 34,
                          child: FittedBox(child: ShelfCover(book: focus)),
                        )
                      : null,
                  value: checked.contains(field.key),
                  onChanged: (v) => refresh(() {
                    if (v == true) {
                      checked.add(field.key);
                    } else {
                      checked.remove(field.key);
                    }
                  }),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: checked.isEmpty
                  ? null
                  : () => Navigator.pop(ctx, true),
              child: const Text('Apply details'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || ok != true) return null;
    await model.fill(edits, checked);
    return 'Details updated for ${edits.to.title}.';
  });

  Widget card(ShelfItem b, {bool candidate = false, bool available = true}) {
    final t = Theme.of(context), c = t.colorScheme;
    final selected = b == focus;
    final edits = EditionSuggestions(focus, b);
    final title = Text(
      b.title,
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: selected ? 24 : 19,
        height: 1.22,
        fontWeight: FontWeight.bold,
        fontFamily: 'ReaderSerif',
      ),
    );
    final playing = widget.playing == b.id || widget.playing == focus.id;
    final forward = correctionOf(focus, b);
    final revision = forward || correctionOf(b, focus);
    final canCopy = !busy && !playing && b.canLink && focus.canLink;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: EdgeInsets.all(selected ? 18 : 14),
      decoration: BoxDecoration(
        color: selected ? c.primaryContainer.withValues(alpha: .4) : c.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: selected
              ? c.primary.withValues(alpha: .35)
              : c.outlineVariant.withValues(alpha: .6),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: selected ? 76 : 58,
                child: FittedBox(child: ShelfCover(book: b)),
              ),
              const SizedBox(width: 15),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(_icon(b), size: 16, color: c.primary),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            b.editionInfo,
                            style: t.textTheme.labelMedium?.copyWith(
                              color: c.primary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    title,
                    if (b.author.isNotEmpty)
                      Text(
                        b.author,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    const SizedBox(height: 6),
                    Text(
                      [
                        if (b.plan.textPlace != null) b.plan.textPlace!.label,
                        if (b.started) recordingPlace(b.progress),
                        if (!b.started && b.plan.textPlace == null)
                          b.readingLabel,
                      ].join('\n'),
                      style: t.textTheme.bodySmall?.copyWith(
                        color: c.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 5,
            children: [
              if (candidate && available && focus.canLink && b.canLink)
                FilledButton.tonalIcon(
                  onPressed: busy ? null : () => change(b),
                  icon: const Icon(Icons.add_link_rounded, size: 19),
                  label: const Text('Link edition'),
                ),
              if (!candidate)
                FilledButton.icon(
                  onPressed: busy ? null : () => Navigator.pop(context, b),
                  icon: Icon(_icon(b), size: 18),
                  label: Text(switch (b.format) {
                    BookFormat.ebook => 'Read',
                    BookFormat.audiobook => 'Listen',
                    BookFormat.paired => 'Read & Listen',
                  }),
                ),
              if (!candidate && !selected && revision)
                FilledButton.tonalIcon(
                  icon: const Icon(Icons.upgrade_rounded),
                  onPressed: canCopy
                      ? () => upgrade(forward ? focus : b, forward ? b : focus)
                      : null,
                  label: const Text('Review upgrade'),
                ),
              if (!candidate && !selected && edits.fields.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: busy || !b.canLink || !focus.canLink
                      ? null
                      : () => fill(edits),
                  icon: const Icon(Icons.auto_fix_high_outlined, size: 18),
                  label: const Text('Fill details'),
                ),
              if (!selected)
                TextButton(
                  onPressed: busy ? null : () => select(b),
                  child: Text(candidate ? 'Manage' : 'Use as source'),
                ),
              if (!candidate && b.group != null && b.detailsKey != null)
                TextButton.icon(
                  onPressed: busy || !b.canLink
                      ? null
                      : () => run(() async {
                          await model.toggleDefault(b);
                          if (model.preferred(b)) {
                            widget.onDefault?.call(b);
                            return 'This edition is the default on this device.';
                          }
                          return 'This device will use your most recent edition.';
                        }),
                  icon: Icon(
                    model.preferred(b)
                        ? Icons.push_pin_rounded
                        : Icons.push_pin_outlined,
                    size: 17,
                  ),
                  label: Text(
                    model.preferred(b) ? 'Clear default' : 'Make default',
                  ),
                ),
              if (!candidate && b.group != null)
                TextButton(
                  onPressed: busy || !b.canLink
                      ? null
                      : () => change(b, remove: true),
                  child: const Text('Unlink'),
                ),
            ],
          ),
          if (candidate && !available)
            const Text(
              'This edition belongs to another group. Manage it there to unlink it first.',
            ),
          if (!b.canLink)
            const Text(
              'Check this edition and resolve any details conflicts before linking.',
            ),
          if (b.source != null && !b.source!.entry.editionLinks)
            const Text('Update this server to sync linked editions.'),
          if (!candidate &&
              !selected &&
              (focus.plan.textPlace != null && b.format.text ||
                  focus.started && b.format.audio)) ...[
            const Divider(),
            if (playing)
              const Text('Close the mini-player before copying a position.')
            else
              Wrap(
                spacing: 8,
                runSpacing: 5,
                children: [
                  if (focus.plan.textPlace != null && b.format.text)
                    OutlinedButton(
                      onPressed: canCopy ? () => copy(focus, b, true) : null,
                      child: const Text('Copy reading position'),
                    ),
                  if (focus.started && b.format.audio)
                    OutlinedButton(
                      onPressed: canCopy ? () => copy(focus, b, false) : null,
                      child: const Text('Copy listening position'),
                    ),
                ],
              ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final members = model.members(focus);
    final query = catalogName(search.text);
    final choices = model.shelf.items
        .where(
          (b) =>
              !members.contains(b) &&
              catalogName('${b.title} ${b.author} ${b.details.narrator}')
                  .contains(query),
        )
        .toList();
    final suggested = choices
        .where((b) => Editions.suggested(focus, b))
        .toSet();
    int rank(ShelfItem b) => suggested.contains(b) ? 0 : 1;
    choices.sort(
      (a, b) => rank(a).compareTo(rank(b)) != 0
          ? rank(a) - rank(b)
          : a.title.compareTo(b.title),
    );
    final wide = MediaQuery.sizeOf(context).width >= 860;
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 12),
      child: Text(
        text,
        style: t.textTheme.headlineSmall?.copyWith(
          fontFamily: 'ReaderSerif',
          fontWeight: FontWeight.bold,
        ),
      ),
    );
    final group = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          container: true,
          child: heading(
            members.length > 1 ? 'Linked editions' : 'Selected edition',
          ),
        ),
        if (notice != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Semantics(
              liveRegion: true,
              child: Text(
                notice!,
                style: TextStyle(color: t.colorScheme.primary),
              ),
            ),
          ),
        _prepare(members),
        for (final b in members)
          Semantics(container: true, explicitChildNodes: true, child: card(b)),
        if (members.length == 1 && focus.group != null)
          const Text(
            'No linked companion on this device. Refresh your library or link another edition.',
          ),
        const Text(
          'Linked editions share one spot on the shelf. Each keeps its own notes and progress. For synchronized playback, link a prepared Read & Listen edition.',
        ),
        const SizedBox(height: 18),
      ],
    );
    final list = ListView.builder(
      controller: wide ? null : scroll,
      primary: false,
      itemCount: choices.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!wide) group,
              Semantics(
                header: true,
                container: true,
                child: heading('Find another edition'),
              ),
              TextField(
                controller: search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search_rounded),
                  hintText: 'Title, author or narrator',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(20),
                  ),
                  suffixIcon: search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          onPressed: () {
                            search.clear();
                            setState(() {});
                          },
                          icon: const Icon(Icons.close_rounded),
                        ),
                ),
              ),
              const SizedBox(height: 14),
              if (choices.isEmpty)
                Text(
                  query.isEmpty
                      ? 'Add another ebook or recording to link it here.'
                      : 'No other editions found.',
                ),
              if (choices.isNotEmpty && rank(choices.first) == 0)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text('Matching titles', style: t.textTheme.titleSmall),
                ),
            ],
          );
        }
        final b = choices[i - 1];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (rank(b) == 1 && (i == 1 || rank(choices[i - 2]) == 0))
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text('Other books', style: t.textTheme.titleSmall),
              ),
            card(
              b,
              candidate: true,
              available: focus.group == null || b.group == null,
            ),
          ],
        );
      },
    );
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Editions'),
          bottom: busy
              ? const PreferredSize(
                  preferredSize: Size.fromHeight(3),
                  child: LinearProgressIndicator(),
                )
              : null,
        ),
        bottomNavigationBar: widget.player,
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1130),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  wide ? 28 : 16,
                  10,
                  wide ? 28 : 16,
                  0,
                ),
                child: wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: SingleChildScrollView(
                              controller: scroll,
                              child: group,
                            ),
                          ),
                          const SizedBox(width: 28),
                          Expanded(child: list),
                        ],
                      )
                    : list,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
