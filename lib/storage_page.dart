import 'dart:io';

import 'package:flutter/material.dart';

import 'appearance.dart';
import 'offline_rules.dart';
import 'remote_library.dart';
import 'unified_shelf.dart';

class StoragePage extends StatefulWidget {
  final DeviceStorage storage;
  final AppearanceController appearance;
  final List<ShelfItem> books;
  final String? playing;
  final RemoteLibrary? remote;
  const StoragePage({
    super.key,
    required this.storage,
    required this.appearance,
    required this.books,
    this.playing,
    this.remote,
  });
  @override
  State<StoragePage> createState() => _StorageState();
}

class _StorageState extends State<StoragePage> {
  late final data = StorageSnapshot.scan(widget.storage.library, widget.books);
  bool saving = false;
  late Future<int>? cache = widget.remote?.cacheSize();
  DeviceStorage get device => widget.storage;
  Future<void> change(Future<void> Function() work) async {
    if (saving) return;
    setState(() => saving = true);
    try {
      await work();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not complete this change. Check storage and sync.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> remove(ShelfItem b) async {
    final answer = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove this download?'),
        content: Text(
          '${b.title} will remain in your online library. Your position, status and notes stay on this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          if (b.format.audio &&
              b.format.text &&
              widget.remote != null &&
              b.source != null)
            OutlinedButton.icon(
              onPressed: () => Navigator.pop(ctx, 'audio'),
              icon: const Icon(Icons.menu_book_rounded),
              label: const Text('Remove audio, keep ebook'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'full'),
            child: const Text('Remove download'),
          ),
        ],
      ),
    );
    if (answer == null || !mounted) return;
    await change(() async {
      if ((answer == 'audio' || widget.remote?.keepEbooks == true) &&
          b.source != null) {
        final source = b.source!;
        await widget.remote!.saveEbook(
          source.server,
          source.entry,
          local: b.local,
        );
        if (!mounted) return;
      }
      final ok = await device.release(
        b,
        () => mounted && widget.playing != b.id,
      );
      if (!mounted) return;
      if (ok) {
        Navigator.pop(context, true);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Copy protected. Check your connection and sync this edition first.',
            ),
          ),
        );
      }
    });
  }

  Widget option(
    String title,
    int value,
    List<int> values,
    String Function(int) label,
    OfflineRules Function(int) select,
  ) => ListTile(
    title: Text(title),
    subtitle: Text(label(value)),
    trailing: PopupMenuButton<int>(
      tooltip: title,
      enabled: !saving,
      initialValue: value,
      onSelected: (v) => change(() => device.save(select(v))),
      itemBuilder: (_) => [
        for (final v in values)
          CheckedPopupMenuItem(
            value: v,
            checked: v == value,
            child: Text(label(v)),
          ),
      ],
      icon: const Icon(Icons.unfold_more_rounded),
    ),
  );
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context),
        colors = theme.colorScheme,
        r = device.rules;
    final settings = widget.appearance.value;
    Widget heading(String s) => Padding(
      padding: const EdgeInsets.fromLTRB(8, 26, 8, 10),
      child: Text(
        s,
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.bold,
        ),
      ),
    );
    return PopScope(
      canPop: !saving,
      child: Scaffold(
        appBar: AppBar(title: const Text('Storage and downloads')),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 710),
              child: FutureBuilder<StorageSnapshot>(
                future: data,
                builder: (context, snapshot) {
                  final stats = snapshot.data;
                  if (stats == null) {
                    return Center(
                      child: snapshot.hasError
                          ? const Text('Storage is unavailable.')
                          : const CircularProgressIndicator(),
                    );
                  }
                  final used = stats.used;
                  final copies =
                      widget.books.where((b) => b.local != null).toList()..sort(
                        (a, b) => (stats.sizes[b.key] ?? 0).compareTo(
                          stats.sizes[a.key] ?? 0,
                        ),
                      );
                  return ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 26),
                    itemCount: 1 + copies.length,
                    itemBuilder: (ctx, index) {
                      if (index > 0) {
                        final b = copies[index - 1], size = stats.sizes[b.key];
                        final reason = widget.playing == b.id
                            ? 'Open in the reader'
                            : !stats.managed.contains(b.key)
                            ? 'Original or unverified copy'
                            : r.pinned(b)
                            ? 'Pinned'
                            : !device.clean(b)
                            ? 'Waiting for sync'
                            : null;
                        return ListTile(
                          leading: Icon(
                            reason == null
                                ? Icons.offline_pin_outlined
                                : Icons.shield_outlined,
                          ),
                          title: Text(
                            b.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [
                              if (size != null) formatBytes(size),
                              reason ?? 'Downloaded',
                            ].join('  ·  '),
                          ),
                          trailing: reason != null
                              ? null
                              : IconButton(
                                  tooltip: 'Remove download',
                                  onPressed: saving ? null : () => remove(b),
                                  icon: const Icon(Icons.delete_outline),
                                ),
                        );
                      }
                      if (device.invalid) {
                        return ListTile(
                          title: const Text(
                            'Offline rules could not be read. Automatic changes are paused.',
                          ),
                          subtitle: TextButton(
                            onPressed: saving
                                ? null
                                : () => change(
                                    () => device.save(const OfflineRules()),
                                  ),
                            child: const Text('Reset offline settings'),
                          ),
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              color: colors.primary.withValues(alpha: .08),
                              borderRadius: BorderRadius.circular(24),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'This device',
                                  style: theme.textTheme.labelLarge,
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  '${formatBytes(used)} in books',
                                  style: TextStyle(
                                    fontFamily: 'ReaderSerif',
                                    fontSize: 25,
                                    fontWeight: FontWeight.bold,
                                    color: colors.primary,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                if (r.limit > 0)
                                  LinearProgressIndicator(
                                    minHeight: 7,
                                    borderRadius: BorderRadius.circular(9),
                                    value: (used / r.limit).clamp(0, 1),
                                  ),
                                const SizedBox(height: 8),
                                Text(
                                  [
                                    if (stats.free != null)
                                      '${formatBytes(stats.free!)} free',
                                    if (r.limit > 0)
                                      '${formatBytes(r.limit)} limit',
                                    '${stats.managed.length} verified downloads',
                                  ].join('  ·  '),
                                ),
                                if (widget.remote case final remote?) ...[
                                  const SizedBox(height: 12),
                                  Text(
                                    'Complete books  ·  ${formatBytes(used)}',
                                  ),
                                  Text(
                                    'Offline ebooks  ·  ${formatBytes(remote.ebookBytes)}',
                                  ),
                                  FutureBuilder<int>(
                                    future: cache,
                                    builder: (ctx, snapshot) => Wrap(
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        Text(
                                          'Search cache  ·  ${snapshot.hasData ? formatBytes(snapshot.data!) : "…"}',
                                        ),
                                        TextButton(
                                          onPressed:
                                              saving ||
                                                  remote.activeStorage ||
                                                  (snapshot.data ?? 0) == 0
                                              ? null
                                              : () => change(() async {
                                                  await remote.cacheSize(
                                                    clear: true,
                                                  );
                                                  cache = remote.cacheSize();
                                                }),
                                          child: const Text(
                                            'Clear search cache',
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const Text(
                                    'Search data rebuilds when connected. Offline ebooks are kept.',
                                  ),
                                ],
                                if (!stats.complete)
                                  const Text(
                                    'Some folders could not be measured.',
                                  ),
                                if (r.limit > 0 && used >= r.limit)
                                  const Text(
                                    'Downloads are paused at your limit. Existing books are kept.',
                                  ),
                              ],
                            ),
                          ),
                          heading('Automatic downloads'),
                          Card(
                            elevation: 0,
                            color: colors.surfaceContainerLow,
                            child: Column(
                              children: [
                                SwitchListTile(
                                  title: const Text('Keep Up Next offline'),
                                  subtitle: const Text(
                                    'While DoBooks is open. Pinned books download independently.',
                                  ),
                                  value: settings.downloadNext,
                                  onChanged: saving
                                      ? null
                                      : (v) => change(
                                          () => widget.appearance.update(
                                            settings.copyWith(downloadNext: v),
                                          ),
                                        ),
                                ),
                                option(
                                  'Books ahead',
                                  r.ahead,
                                  [1, 2, 3],
                                  (n) => n == 1 ? 'Next book' : 'Next $n books',
                                  (v) => r.copy(ahead: v),
                                ),
                                if (Platform.isAndroid)
                                  SwitchListTile(
                                    title: const Text('Start only on Wi-Fi'),
                                    subtitle: const Text(
                                      'Checks before each automatic transfer, including retries.',
                                    ),
                                    value: r.wifiOnly,
                                    onChanged: saving
                                        ? null
                                        : (v) => change(
                                            () => device.save(
                                              r.copy(wifiOnly: v),
                                            ),
                                          ),
                                  ),
                                option(
                                  'Installed book limit',
                                  r.limitMB,
                                  OfflineRules.limits,
                                  (v) => v == 0
                                      ? 'Unlimited'
                                      : formatBytes(v * 1048576),
                                  (v) => r.copy(limitMB: v),
                                ),
                                option(
                                  'Remove finished downloads',
                                  r.cleanupDays,
                                  OfflineRules.days,
                                  (v) => v == 0
                                      ? 'Never'
                                      : v == 1
                                      ? 'After 1 day'
                                      : 'After $v days',
                                  (v) => r.copy(cleanupDays: v),
                                ),
                              ],
                            ),
                          ),
                          const Padding(
                            padding: EdgeInsets.fromLTRB(10, 8, 10, 0),
                            child: Text(
                              'Cleanup applies only to verified downloads after sync. Imported, pinned and open books are protected. Lowering the limit does not delete books.',
                            ),
                          ),
                          if (r.groups.isNotEmpty) ...[
                            heading('Kept offline'),
                            for (final group in r.groups)
                              ListTile(
                                title: Text(
                                  group == OfflineRules.all
                                      ? 'Entire library'
                                      : group.replaceFirst('/', '  ·  '),
                                ),
                                trailing: IconButton(
                                  tooltip: 'Unpin group',
                                  icon: const Icon(Icons.push_pin),
                                  onPressed: saving
                                      ? null
                                      : () => change(
                                          () => device.save(
                                            r.toggle(group, group: true),
                                          ),
                                        ),
                                ),
                              ),
                          ],
                          heading('Books on this device  ·  ${copies.length}'),
                          if (copies.isEmpty)
                            const Padding(
                              padding: EdgeInsets.all(12),
                              child: Text('Downloads will appear here.'),
                            ),
                        ],
                      );
                    },
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
