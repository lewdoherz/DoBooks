import 'package:flutter/material.dart';

import 'appearance.dart';
import 'reading_plan.dart';

extension ModeLabel on ReaderMode {
  String get label => switch (this) {
    ReaderMode.read => 'Read',
    ReaderMode.combined => 'Read & Listen',
    ReaderMode.listen => 'Listen',
  };
  IconData get icon => switch (this) {
    ReaderMode.read => Icons.menu_book_rounded,
    ReaderMode.combined => Icons.chrome_reader_mode_outlined,
    ReaderMode.listen => Icons.headphones_rounded,
  };
}

typedef ModeChoice = ({ReaderPreferences settings, bool jump});
Future<ModeChoice?> showReaderModes(
  BuildContext context, {
  required ReaderPreferences preferences,
  required bool audio,
  required bool text,
  required TextPlace? place,
  required String audioPlace,
  required String? jumpLabel,
}) {
  var next = preferences;
  return showModalBottomSheet<ModeChoice>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 580),
    builder: (context) => StatefulBuilder(
      builder: (context, setPanel) {
        final theme = Theme.of(context);
        final mode = next.readerMode;
        final layout = next.layoutFor(mode);
        Widget adjust(
          String label,
          int value,
          int min,
          int max,
          ReaderPreferences Function(int) change,
        ) => Row(
          children: [
            Expanded(flex: 4, child: Text(label)),
            Expanded(
              flex: 5,
              child: Slider(
                value: value.toDouble(),
                min: min.toDouble(),
                max: max.toDouble(),
                divisions: (max - min) ~/ 2,
                semanticFormatterCallback: (v) => '$label ${v.round()}',
                onChanged: (v) => setPanel(() => next = change(v.round())),
              ),
            ),
            Text('$value', style: theme.textTheme.labelLarge),
          ],
        );
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Reading mode', style: theme.textTheme.titleLarge),
                const SizedBox(height: 12),
                for (final option in ReaderMode.values)
                  if (switch (option) {
                    ReaderMode.read => text,
                    ReaderMode.listen => audio,
                    ReaderMode.combined => text && audio,
                  })
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        selected: option == mode,
                        selectedTileColor: theme.colorScheme.secondaryContainer,
                        selectedColor: theme.colorScheme.onSecondaryContainer,
                        onTap: () => setPanel(
                          () => next = next.copyWith(readerMode: option),
                        ),
                        leading: Icon(option.icon),
                        title: Text(option.label),
                        subtitle: Text(switch (option) {
                          ReaderMode.read =>
                            place?.label ??
                                'Keep your place separately from audio',
                          ReaderMode.combined =>
                            'Follow the narration · $audioPlace',
                          ReaderMode.listen => 'Audio controls · $audioPlace',
                        }),
                        trailing: option == mode
                            ? const Icon(Icons.check_circle_rounded)
                            : null,
                      ),
                    ),
                if (mode == ReaderMode.read && jumpLabel != null)
                  TextButton.icon(
                    onPressed: () =>
                        Navigator.pop(context, (settings: next, jump: true)),
                    icon: const Icon(Icons.my_location_rounded),
                    label: Text(jumpLabel),
                  ),
                if (mode != ReaderMode.listen) ...[
                  const SizedBox(height: 12),
                  Text('Page layout', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final style in PageLayout.values)
                        ChoiceChip(
                          label: Text(switch (style) {
                            PageLayout.scroll => 'Scroll',
                            PageLayout.pages => 'Pages',
                            PageLayout.spread => 'Two pages',
                          }),
                          selected: layout == style,
                          onSelected: (_) => setPanel(
                            () => next = mode == ReaderMode.read
                                ? next.copyWith(readLayout: style)
                                : next.copyWith(combinedLayout: style),
                          ),
                        ),
                    ],
                  ),
                  if (layout == PageLayout.spread)
                    Text(
                      'Shows one page when space is limited.',
                      style: theme.textTheme.bodySmall,
                    ),
                  adjust(
                    'Margins',
                    next.margin,
                    8,
                    48,
                    (v) => next.copyWith(margin: v),
                  ),
                  adjust(
                    'Paragraph gap',
                    next.paragraphGap,
                    0,
                    32,
                    (v) => next.copyWith(paragraphGap: v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Justify text'),
                    value: next.justify,
                    onChanged: (v) =>
                        setPanel(() => next = next.copyWith(justify: v)),
                  ),
                  if (layout != PageLayout.scroll)
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: const Text('Page turns'),
                      subtitle: Text(
                        next.pageTaps == PageTaps.off
                            ? (next.swipePages
                                  ? 'Swipe or use the arrows'
                                  : 'Arrows and keyboard only')
                            : (next.reverseTaps
                                  ? 'Reversed edge taps'
                                  : 'Tap near the edges'),
                      ),
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            for (final setting in PageTaps.values)
                              ChoiceChip(
                                label: Text(switch (setting) {
                                  PageTaps.off => 'Taps off',
                                  PageTaps.standard => 'Standard edges',
                                  PageTaps.wide => 'Wide edges',
                                }),
                                selected: next.pageTaps == setting,
                                onSelected: (_) => setPanel(
                                  () => next = next.copyWith(pageTaps: setting),
                                ),
                              ),
                          ],
                        ),
                        if (next.pageTaps != PageTaps.off) ...[
                          _TapPreview(next),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Reverse edge taps'),
                            value: next.reverseTaps,
                            onChanged: (v) => setPanel(
                              () => next = next.copyWith(reverseTaps: v),
                            ),
                          ),
                        ],
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Swipe to turn pages'),
                          value: next.swipePages,
                          onChanged: (v) => setPanel(
                            () => next = next.copyWith(swipePages: v),
                          ),
                        ),
                      ],
                    ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Keep fullscreen controls visible'),
                    value: next.pinControls,
                    onChanged: (v) =>
                        setPanel(() => next = next.copyWith(pinControls: v)),
                  ),
                ],
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () =>
                      Navigator.pop(context, (settings: next, jump: false)),
                  child: const Text('Apply'),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class _TapPreview extends StatelessWidget {
  const _TapPreview(this.settings);
  final ReaderPreferences settings;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final size = (settings.pageTaps.fraction * 100).round();
    Widget edge(bool forward) => Expanded(
      flex: size,
      child: ColoredBox(
        color: c.secondaryContainer,
        child: Center(
          child: Icon(
            forward ? Icons.arrow_forward_rounded : Icons.arrow_back_rounded,
            color: c.onSecondaryContainer,
            size: 18,
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Semantics(
        label:
            'Each edge covers $size percent of the page. ${settings.reverseTaps ? 'The leading edge advances.' : 'The trailing edge advances.'}',
        child: ExcludeSemantics(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              height: 54,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  edge(settings.reverseTaps),
                  Expanded(
                    flex: 100 - size * 2,
                    child: ColoredBox(
                      color: c.surfaceContainerHigh,
                      child: Icon(
                        Icons.menu_book_rounded,
                        color: c.onSurfaceVariant,
                      ),
                    ),
                  ),
                  edge(!settings.reverseTaps),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
