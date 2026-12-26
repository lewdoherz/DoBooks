import 'package:flutter/material.dart';

import 'bookshelf.dart';
import 'shelf_catalog.dart';
import 'timeline.dart';
import 'unified_shelf.dart';

enum BrowseAction { read, details, downloadSeries, filterSeries }

typedef BrowsePick = ({BrowseAction action, ShelfItem book, String group});
const _heading = TextStyle(
  fontFamily: 'ReaderSerif',
  fontWeight: FontWeight.bold,
  height: 1.13,
);

IconData _symbol(SmartShelf rule) => switch (rule) {
  SmartShelf.continuing => Icons.play_circle_outline,
  SmartShelf.recent => Icons.new_releases_outlined,
  SmartShelf.want => Icons.bookmark_border,
  SmartShelf.offline => Icons.offline_pin_outlined,
  SmartShelf.unfinished => Icons.library_books_outlined,
  SmartShelf.finished => Icons.task_alt,
  SmartShelf.rated => Icons.star_outline,
  SmartShelf.short => Icons.timelapse,
};

class _Covers extends StatelessWidget {
  final List<ShelfItem> books;
  final double edge;
  const _Covers(this.books, this.edge);
  @override
  Widget build(BuildContext context) {
    final count = books.length.clamp(1, 3);
    return SizedBox(
      width: edge * (1 + (count - 1) * .26),
      height: edge * 1.55,
      child: Stack(
        children: [
          for (int i = count - 1; i >= 0; i--)
            Positioned(
              left: i * edge * .26,
              top: edge * .045 * (2 - i),
              child: Container(
                width: edge,
                height: edge * 1.42,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x28000000),
                      blurRadius: 7,
                      offset: Offset(0, 3),
                    ),
                  ],
                ),
                child: FittedBox(child: ShelfCover(book: books[i])),
              ),
            ),
        ],
      ),
    );
  }
}

class CatalogPage extends StatefulWidget {
  final UnifiedShelf shelf;
  final BrowseKind kind;
  final Widget? mini;
  const CatalogPage({
    super.key,
    required this.shelf,
    required this.kind,
    this.mini,
  });
  @override
  State<CatalogPage> createState() => _CatalogState();
}

class _CatalogState extends State<CatalogPage> {
  late BrowseKind kind = widget.kind;
  late List<ShelfGroup> groups = catalog(widget.shelf, kind);
  String query = '';
  final controller = TextEditingController();
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> open(ShelfGroup group) async {
    final answer = await Navigator.push<BrowsePick>(
      context,
      MaterialPageRoute(
        builder: (_) => GroupPage(group: group, shelf: widget.shelf),
      ),
    );
    if (answer != null && mounted) Navigator.pop(context, answer);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final visible = groups
        .where((g) => g.name.toLowerCase().contains(query))
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(kind.label, style: _heading.copyWith(fontSize: 24)),
      ),
      bottomNavigationBar: widget.mini,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1020),
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(18, 4, 18, 16),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 2,
                          children: [
                            for (final view in BrowseKind.values)
                              if (view != kind)
                                ActionChip(
                                  label: Text(view.label),
                                  onPressed: () => setState(() {
                                    kind = view;
                                    groups = catalog(widget.shelf, view);
                                    query = '';
                                    controller.clear();
                                  }),
                                ),
                          ],
                        ),
                        if (groups.length > 6 && kind != BrowseKind.smart) ...[
                          const SizedBox(height: 14),
                          TextField(
                            controller: controller,
                            decoration: InputDecoration(
                              filled: true,
                              hintText: 'Search ${kind.label.toLowerCase()}',
                              prefixIcon: const Icon(Icons.search),
                              border: OutlineInputBorder(
                                borderSide: BorderSide.none,
                                borderRadius: BorderRadius.circular(18),
                              ),
                            ),
                            onChanged: (value) => setState(
                              () => query = value.trim().toLowerCase(),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (visible.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          query.isEmpty
                              ? 'Add ${kind == BrowseKind.series
                                    ? "a series and volume number"
                                    : kind == BrowseKind.author
                                    ? "an author"
                                    : "a narrator"} in Edit book details.'
                              : 'No matches for this search.',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  )
                else
                  SliverLayoutBuilder(
                    builder: (ctx, constraints) {
                      final columns =
                          constraints.crossAxisExtent >= 770 &&
                              MediaQuery.textScalerOf(ctx).scale(14) <= 18
                          ? 2
                          : 1;
                      return SliverList.builder(
                        itemCount: (visible.length / columns).ceil(),
                        itemBuilder: (ctx, i) => Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (int j = 0; j < columns; j++)
                                Expanded(
                                  child: Builder(
                                    builder: (ctx) {
                                      final index = i * columns + j;
                                      if (index >= visible.length) {
                                        return const SizedBox.shrink();
                                      }
                                      final group = visible[index],
                                          n = group.books.length;
                                      return Card(
                                        elevation: 0,
                                        color: colors.surfaceContainerLow,
                                        clipBehavior: Clip.antiAlias,
                                        child: InkWell(
                                          onTap: () => open(group),
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 14,
                                              vertical: 18,
                                            ),
                                            child: Row(
                                              children: [
                                                if (group.smart != null)
                                                  CircleAvatar(
                                                    backgroundColor: colors
                                                        .primary
                                                        .withValues(alpha: .10),
                                                    foregroundColor:
                                                        colors.primary,
                                                    child: Icon(
                                                      _symbol(group.smart!),
                                                    ),
                                                  )
                                                else
                                                  SizedBox(
                                                    width: 72,
                                                    child: Align(
                                                      alignment:
                                                          Alignment.centerLeft,
                                                      child: _Covers(
                                                        group.books,
                                                        46,
                                                      ),
                                                    ),
                                                  ),
                                                const SizedBox(width: 14),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Text(
                                                        group.name,
                                                        style: _heading
                                                            .copyWith(
                                                              fontSize: 19,
                                                            ),
                                                        maxLines: 2,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                      ),
                                                      const SizedBox(height: 6),
                                                      Text(
                                                        group
                                                                .smart
                                                                ?.description ??
                                                            '$n ${n == 1 ? "book" : "books"}   ·   ${group.finished} finished',
                                                        style: theme
                                                            .textTheme
                                                            .bodySmall,
                                                      ),
                                                      if (kind ==
                                                          BrowseKind
                                                              .series) ...[
                                                        const SizedBox(
                                                          height: 9,
                                                        ),
                                                        LinearProgressIndicator(
                                                          value:
                                                              group.finished /
                                                              n,
                                                          minHeight: 4,
                                                          borderRadius:
                                                              BorderRadius.circular(
                                                                8,
                                                              ),
                                                        ),
                                                      ],
                                                    ],
                                                  ),
                                                ),
                                                if (group.smart != null)
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                          left: 6,
                                                        ),
                                                    child: Text(
                                                      '$n',
                                                      style: theme
                                                          .textTheme
                                                          .titleMedium,
                                                    ),
                                                  ),
                                                const Icon(
                                                  Icons.chevron_right,
                                                  size: 19,
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class GroupPage extends StatelessWidget {
  final UnifiedShelf shelf;
  final ShelfGroup group;
  final Widget? mini;
  const GroupPage({
    super.key,
    required this.shelf,
    required this.group,
    this.mini,
  });
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final books = group.books, n = books.length;
    final series = group.kind == BrowseKind.series;
    final next = group.resume(shelf);
    final people =
        group.kind == BrowseKind.author || group.kind == BrowseKind.narrator;
    final hint = group.sequenceHint;
    final remaining = group.remaining;
    void pick(BrowseAction action, ShelfItem b) => Navigator.pop<BrowsePick>(
      context,
      (action: action, book: b, group: group.name),
    );
    return Scaffold(
      appBar: AppBar(title: Text(group.kind.label)),
      bottomNavigationBar: mini,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
              itemCount: n + 1,
              itemBuilder: (ctx, index) {
                if (index == 0) {
                  final wide = MediaQuery.sizeOf(ctx).width >= 530;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        padding: EdgeInsets.all(wide ? 26 : 18),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              colors.primary.withValues(alpha: .14),
                              colors.surfaceContainerLow,
                            ],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                if (n > 0) ...[
                                  _Covers(books, wide ? 86 : 52),
                                  const SizedBox(width: 18),
                                ],
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        group.name,
                                        style: _heading.copyWith(
                                          fontSize: wide ? 34 : 25,
                                        ),
                                      ),
                                      const SizedBox(height: 7),
                                      if (group.smart != null)
                                        Text(group.smart!.description),
                                      if (series &&
                                          books
                                                  .map((b) => b.author)
                                                  .toSet()
                                                  .length ==
                                              1)
                                        Text(books.first.author),
                                      if (people)
                                        Text(
                                          '$n ${n == 1 ? "book" : "books"}   ·   ${books.map((b) => b.details.series.toLowerCase()).where((s) => s.isNotEmpty).toSet().length} series',
                                        ),
                                      if (series && n > 0)
                                        Text(
                                          '${(group.finished / n * 100).round()}% complete',
                                          style: TextStyle(
                                            color: colors.primary,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            if (n > 0) ...[
                              const SizedBox(height: 20),
                              LinearProgressIndicator(
                                value: group.finished / n,
                                minHeight: 5,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                group.summary,
                                style: theme.textTheme.bodyMedium,
                              ),
                              if (remaining == null)
                                Text(
                                  'Some recording times are unavailable.',
                                  style: theme.textTheme.bodySmall,
                                ),
                              if (hint != null)
                                Padding(
                                  padding: const EdgeInsets.only(top: 10),
                                  child: Text(
                                    hint,
                                    style: TextStyle(
                                      color: colors.tertiary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              if (series || next != null) ...[
                                const SizedBox(height: 14),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    if (next != null)
                                      FilledButton.icon(
                                        icon: const Icon(Icons.play_arrow),
                                        label: Text(
                                          series
                                              ? (group.finished > 0 ||
                                                        next.started
                                                    ? 'Continue series'
                                                    : 'Start series')
                                              : 'Resume',
                                        ),
                                        onPressed: () =>
                                            pick(BrowseAction.read, next),
                                      ),
                                    if (series &&
                                        books.any((b) => b.source != null))
                                      OutlinedButton.icon(
                                        icon: const Icon(
                                          Icons.download_outlined,
                                        ),
                                        label: const Text('Download series'),
                                        onPressed: () => pick(
                                          BrowseAction.downloadSeries,
                                          books.first,
                                        ),
                                      ),
                                    if (series)
                                      TextButton(
                                        onPressed: () => pick(
                                          BrowseAction.filterSeries,
                                          books.first,
                                        ),
                                        child: const Text('Show on shelf'),
                                      ),
                                  ],
                                ),
                              ],
                            ],
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(6, 24, 0, 10),
                        child: Text(
                          n == 0
                              ? 'No matching books yet'
                              : series
                              ? 'Reading order'
                              : 'Books',
                          style: _heading.copyWith(fontSize: 21),
                        ),
                      ),
                    ],
                  );
                }
                final i = index - 1, b = books[i], s = b.details.series;
                final duration = BookTimeline(b.durations ?? []).totalMs;
                final details = [
                  if (!people || group.kind == BrowseKind.narrator) b.author,
                  if (s.isNotEmpty) b.details.seriesLabel,
                  if (duration != null) durationText(duration),
                  if (b.plan.rating > 0) '★ ${b.plan.rating}',
                ].where((s) => s.isNotEmpty).join('  ·  ');
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (people &&
                        (i == 0 ||
                            books[i - 1].details.series.toLowerCase() !=
                                s.toLowerCase()))
                      Padding(
                        padding: const EdgeInsets.fromLTRB(6, 13, 0, 6),
                        child: Text(
                          s.isEmpty ? 'Standalone' : s,
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: colors.primary,
                          ),
                        ),
                      ),
                    Material(
                      color: b == next
                          ? colors.primary.withValues(alpha: .065)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(16),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => pick(BrowseAction.details, b),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(10, 12, 0, 12),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 50,
                                height: 73,
                                child: FittedBox(child: ShelfCover(book: b)),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      b.title,
                                      style: _heading.copyWith(fontSize: 18),
                                      maxLines: 3,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    if (details.isNotEmpty)
                                      Text(
                                        details,
                                        style: theme.textTheme.bodySmall,
                                        maxLines: 3,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    const SizedBox(height: 5),
                                    Text(
                                      '${b.readingLabel}  ·  ${b.location}',
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(color: colors.primary),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: 'Open ${b.title}',
                                icon: Icon(
                                  b.finished
                                      ? Icons.check_circle_outline
                                      : Icons.play_circle_outline,
                                  color: colors.primary,
                                ),
                                onPressed: () => pick(BrowseAction.read, b),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
