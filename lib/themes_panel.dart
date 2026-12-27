import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';

import 'appearance.dart';
import 'reading_style.dart';
import 'style_sync.dart';

const readerPresets = <String, ReaderPreferences>{
  'Paper': ReaderPreferences(
    themeMode: ThemeMode.light,
    fontSize: 20,
    highlightRange: HighlightRangeMode.dual,
  ),
  'Dusk': ReaderPreferences(
    themeMode: ThemeMode.dark,
    paperArgb: 0xff27252a,
    accentArgb: 0xfff3bc88,
    highlightArgb: 0xffefb477,
    fontSize: 20,
    highlightRange: HighlightRangeMode.dual,
  ),
  'Midnight': ReaderPreferences(
    themeMode: ThemeMode.dark,
    palette: ReadingPalette.midnight,
    highlightArgb: 0xff9ac9fc,
    highlightRange: HighlightRangeMode.dual,
  ),
  'Large print': ReaderPreferences(
    font: ReaderFont.sans,
    fontSize: 26,
    wordSpacing: WordSpacing.open,
    strongText: true,
    lineSpacing: LineSpacing.relaxed,
    highlightRange: HighlightRangeMode.sentence,
  ),
};

class ThemesPanel extends StatefulWidget {
  const ThemesPanel({
    super.key,
    required this.controller,
    required this.change,
    this.sync,
  });
  final AppearanceController controller;
  final ValueChanged<ReaderPreferences> change;
  final StyleSync? sync;

  @override
  State<ThemesPanel> createState() => _ThemesPanelState();
}

class _ThemesPanelState extends State<ThemesPanel> {
  AppearanceController get controller => widget.controller;
  ValueChanged<ReaderPreferences> get change => widget.change;
  StyleSync? get sync => widget.sync;

  ({String name, StyleMap original, StyleMap? replacement})? _undo;
  bool _canUndo(String name, StyleMap? replacement) {
    final now = controller.value.savedStyles;
    return replacement == null
        ? now.length < maxStyles &&
              !now.keys.any((k) => k.toLowerCase() == name.toLowerCase())
        : mapEquals(now[name], replacement);
  }

  Future<void> _name(BuildContext context, [String? old]) async {
    final key = GlobalKey<FormState>();
    var name = old ?? '';
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) {
        void submit() {
          if (key.currentState!.validate()) Navigator.pop(ctx, name.trim());
        }

        return AlertDialog(
          scrollable: true,
          title: Text(old == null ? 'Save theme' : 'Rename theme'),
          content: Form(
            key: key,
            child: TextFormField(
              initialValue: name,
              autofocus: true,
              maxLength: 36,
              decoration: const InputDecoration(
                labelText: 'Theme name',
                hintText: 'Evening reading',
              ),
              onChanged: (v) => name = v,
              onFieldSubmitted: (_) => submit(),
              validator: (v) {
                final trimmed = (v ?? '').trim();
                if (!validStyleName(trimmed)) return 'Enter a short name.';
                if ([
                  ...readerPresets.keys,
                  ...controller.value.savedStyles.keys,
                ].any(
                  (n) => n != old && n.toLowerCase() == trimmed.toLowerCase(),
                )) {
                  return 'Choose another name.';
                }
                return null;
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(onPressed: submit, child: const Text('Save')),
          ],
        );
      },
    );
    if (result == null || !context.mounted) return;
    final current = controller.value;
    final saved = {...current.savedStyles};
    final style = old == null ? current.style : saved.remove(old);
    if (style == null || saved.length >= maxStyles) return;
    if (saved.keys.any((key) => key.toLowerCase() == result.toLowerCase())) {
      return;
    }
    saved[result] = style;
    _undo = null;
    change(current.copyWith(savedStyles: saved));
  }

  void _manage(BuildContext context, String name, String action) async {
    if (action == 'rename') {
      await _name(context, name);
      return;
    }
    final saved = {...controller.value.savedStyles};
    final previous = saved[name];
    if (previous == null) return;
    if (action == 'update') {
      saved[name] = controller.value.style;
    } else {
      saved.remove(name);
    }
    change(controller.value.copyWith(savedStyles: saved));
    setState(
      () => _undo = (name: name, original: previous, replacement: saved[name]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = controller.value;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final styles = p.savedStyles;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sync != null) _CloudStyle(sync!),
        Text('Reading themes', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        LayoutBuilder(
          builder: (ctx, box) {
            final cell = box.maxWidth < 260
                ? box.maxWidth
                : (box.maxWidth - 10) / 2;
            return Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final preset in readerPresets.entries)
                  SizedBox(
                    width: cell,
                    child: _ThemeCard(
                      title: preset.key,
                      prefs: preset.value,
                      onTap: () => change(p.applyStyle(preset.value.style)),
                      selected: mapEquals(p.style, preset.value.style),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: () async {
            final result = await showDialog<ReaderPreferences>(
              context: context,
              builder: (_) => _ColorsDialog(p),
            );
            if (result != null && context.mounted) {
              change(
                controller.value.copyWith(
                  paperArgb: result.paperArgb,
                  accentArgb: result.accentArgb,
                  themeMode: result.themeMode,
                ),
              );
            }
          },
          icon: const Icon(Icons.palette_outlined),
          label: const Text('Custom page & accent'),
        ),
        const SizedBox(height: 16),
        Text('My themes', style: theme.textTheme.titleMedium),
        const SizedBox(height: 6),
        Text(
          'Save your current colors, type, spacing and highlights together.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        if (_undo case final undo? when _canUndo(undo.name, undo.replacement))
          Row(
            children: [
              Expanded(
                child: Text(
                  '${undo.name} ${undo.replacement == null ? "removed" : "updated"}',
                  style: theme.textTheme.bodySmall,
                ),
              ),
              TextButton(
                onPressed: () {
                  if (!_canUndo(undo.name, undo.replacement)) return;
                  final current = controller.value;
                  change(
                    current.copyWith(
                      savedStyles: {
                        ...current.savedStyles,
                        undo.name: undo.original,
                      },
                    ),
                  );
                  setState(() => _undo = null);
                },
                child: const Text("Undo"),
              ),
            ],
          ),
        for (final e in styles.entries)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                Expanded(
                  child: _ThemeCard(
                    title: e.key,
                    prefs: p.applyStyle(e.value),
                    selected: mapEquals(p.style, e.value),
                    onTap: () => change(p.applyStyle(e.value)),
                    compact: true,
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Manage ${e.key}',
                  onSelected: (action) => _manage(context, e.key, action),
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'update',
                      child: Text('Replace with current style'),
                    ),
                    PopupMenuItem(value: 'rename', child: Text('Rename theme')),
                    PopupMenuItem(value: 'delete', child: Text('Delete theme')),
                  ],
                ),
              ],
            ),
          ),
        const SizedBox(height: 10),
        FilledButton.tonalIcon(
          onPressed: styles.length >= maxStyles ? null : () => _name(context),
          icon: const Icon(Icons.add),
          label: Text(
            styles.length >= maxStyles
                ? 'Theme limit reached'
                : 'Save current theme',
          ),
        ),
        const SizedBox(height: 16),
      ],
    );
  }
}

class _ThemeCard extends StatelessWidget {
  const _ThemeCard({
    required this.title,
    required this.prefs,
    this.selected = false,
    this.onTap,
    this.compact = false,
  });
  final String title;
  final ReaderPreferences prefs;
  final VoidCallback? onTap;
  final bool selected, compact;
  @override
  Widget build(BuildContext context) {
    final night =
        prefs.themeMode == ThemeMode.dark ||
        (prefs.themeMode == ThemeMode.system &&
            MediaQuery.platformBrightnessOf(context) == Brightness.dark);
    final c = prefs
        .theme(night ? Brightness.dark : Brightness.light)
        .colorScheme;
    final sample = Text(
      'Aa',
      style: TextStyle(
        color: c.primary,
        fontFamily: prefs.fontFamily,
        fontSize: compact ? 21 : 26,
        fontWeight: prefs.strongText ? FontWeight.bold : FontWeight.w500,
      ),
    );
    return Semantics(
      selected: selected,
      button: onTap != null,
      child: Material(
        color: c.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: selected ? c.primary : c.outlineVariant,
            width: selected ? 2 : 1,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    sample,
                    const SizedBox(width: 10),
                    if (compact)
                      Expanded(
                        child: Text(
                          title,
                          style: TextStyle(
                            color: c.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      )
                    else
                      const Spacer(),
                    if (selected)
                      Icon(
                        Icons.check_circle_rounded,
                        size: 18,
                        color: c.primary,
                      )
                    else
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: prefs.markerColor(c),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const SizedBox(width: 20, height: 9),
                      ),
                  ],
                ),
                if (!compact) ...[
                  const SizedBox(height: 5),
                  Text(
                    title,
                    style: TextStyle(
                      color: c.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ColorsDialog extends StatefulWidget {
  const _ColorsDialog(this.prefs);
  final ReaderPreferences prefs;
  @override
  State<_ColorsDialog> createState() => _ColorsState();
}

class _ColorsState extends State<_ColorsDialog> {
  String? page, accent;
  String hex(Color color) =>
      '#${color.toARGB32().toRadixString(16).substring(2).toUpperCase()}';
  int? parse(String value) {
    final raw = value.trim().replaceFirst(RegExp(r'^#'), '');
    return RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(raw)
        ? int.parse('ff$raw', radix: 16)
        : null;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    page ??= hex(colors.surface);
    accent ??= hex(
      widget.prefs.accentArgb == 0
          ? colors.primary
          : Color(widget.prefs.accentArgb),
    );
    final bg = parse(page!), ink = parse(accent!);
    final draft = widget.prefs.copyWith(
      paperArgb: bg,
      accentArgb: ink,
      themeMode: bg == null
          ? null
          : ThemeData.estimateBrightnessForColor(Color(bg)) == Brightness.dark
          ? ThemeMode.dark
          : ThemeMode.light,
    );
    Widget field(String label, String value, ValueChanged<String> update) =>
        TextFormField(
          initialValue: value,
          onChanged: update,
          autocorrect: false,
          maxLength: 7,
          decoration: InputDecoration(
            labelText: label,
            counterText: '',
            errorText: parse(value) == null ? 'Enter six hex digits' : null,
            hintText: '#FDF6E3',
            prefixIcon: Icon(
              Icons.circle,
              color: Color(parse(value) ?? 0xffaaaaaa),
            ),
          ),
        );
    return AlertDialog(
      scrollable: true,
      title: const Text('Custom page & accent'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ThemeCard(title: 'A page of your own', prefs: draft),
            const SizedBox(height: 12),
            field('Page color', page!, (v) => setState(() => page = v)),
            const SizedBox(height: 8),
            field('Accent color', accent!, (v) => setState(() => accent = v)),
            const SizedBox(height: 10),
            const Text(
              'Text and controls adjust for contrast. Choose a palette on the Page tab to reset these colors.',
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: bg == null || ink == null
              ? null
              : () => Navigator.pop(context, draft),
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

class _CloudStyle extends StatelessWidget {
  const _CloudStyle(this.sync);
  final StyleSync sync;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: sync,
    builder: (context, _) {
      final theme = Theme.of(context);
      final c = theme.colorScheme;
      final state = sync.status;
      final choices = sync.choices;
      if (!sync.link.enabled && sync.remote.servers.isEmpty) {
        return const SizedBox();
      }
      final name = sync.selected?.name ?? 'online library';
      final detail = switch (state) {
        StyleStatus.off =>
          choices.isEmpty
              ? 'Refresh the library or update its server to enable style sync.'
              : 'Share colors, text and highlights with devices on this library. Timing and navigation stay on this device.',
        StyleStatus.busy => 'Syncing with $name…',
        StyleStatus.current => 'Up to date with $name',
        StyleStatus.pending => 'Waiting to sync with $name',
        StyleStatus.offline =>
          'Could not sync. Your changes are here and will retry automatically.',
        StyleStatus.review =>
          'This device and $name have different reading styles. Choose which set to keep on both.',
        StyleStatus.unavailable => 'The linked library is unavailable. Check the connection and server version.',
      };
      Future<void> act(Future<void> Function() fn) async {
        try {
          await fn();
        } catch (_) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Cannot save sync settings. Check device storage.',
                ),
              ),
            );
          }
        }
      }

      final competing = sync.competing;
      Widget option(String title, ReadingStyles styles, bool local) {
        final pref = sync.controller.value.applyStyle(styles.active);
        return Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _ThemeCard(
                title: title,
                prefs: pref,
                compact: true,
                onTap: () => act(() => sync.resolve(keepLocal: local)),
              ),
              const SizedBox(height: 3),
              Text(
                [
                  '${pref.font.name} ${pref.fontSize.round()} px',
                  pref.highlightRange.name,
                  if (styles.saved.isNotEmpty) styles.saved.keys.join(', '),
                ].join(' · '),
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        );
      }

      return Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(
          color: c.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  state == StyleStatus.current
                      ? Icons.cloud_done_outlined
                      : Icons.cloud_sync_outlined,
                  size: 21,
                  color: c.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Reading style sync',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                if (sync.link.enabled)
                  IconButton(
                    tooltip: 'Turn off style sync',
                    onPressed: () => act(() => sync.select(null)),
                    icon: const Icon(Icons.link_off_rounded),
                  ),
              ],
            ),
            const SizedBox(height: 5),
            Text(detail, style: theme.textTheme.bodySmall),
            if (!sync.link.enabled)
              for (final server in choices)
                TextButton(
                  onPressed: () => act(() => sync.select(server)),
                  child: Text('Sync with ${server.name}'),
                )
            else if (state == StyleStatus.review && competing != null) ...[
              option('Use this device', sync.controller.value.styles, true),
              option('Use online style', competing, false),
            ] else if (state == StyleStatus.offline ||
                state == StyleStatus.pending)
              TextButton(
                onPressed: () => sync.sync(),
                child: const Text('Sync now'),
              ),
          ],
        ),
      );
    },
  );
}
