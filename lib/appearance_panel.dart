import 'package:flutter/material.dart';

import 'appearance.dart';
import 'reading_text.dart';

Future<void> showAppearancePanel(
  BuildContext context,
  AppearanceController controller,
) async {
  if (MediaQuery.sizeOf(context).width < 600) {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.9,
          ),
          child: _AppearancePanel(controller: controller),
        ),
      ),
    );
  } else {
    await showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 560,
            maxHeight: MediaQuery.sizeOf(context).height * 0.9,
          ),
          child: _AppearancePanel(controller: controller),
        ),
      ),
    );
  }
  // Dismissing via back/barrier must also report an outstanding write failure.
  try {
    await controller.flush();
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Cannot save appearance: $error')));
    }
  }
}

class _AppearancePanel extends StatefulWidget {
  final AppearanceController controller;
  const _AppearancePanel({required this.controller});

  @override
  State<_AppearancePanel> createState() => _AppearancePanelState();
}

class _AppearancePanelState extends State<_AppearancePanel> {
  late final TextEditingController _hex;
  late int _lastArgb;
  String? _colorError;
  String? _saveError;
  bool _saving = false;
  bool _showHighlight = false;
  int _saveSerial = 0;

  @override
  void initState() {
    super.initState();
    _lastArgb = widget.controller.value.highlightArgb;
    _hex = TextEditingController(text: _colorHex(_lastArgb));
    widget.controller.addListener(_preferencesChanged);
  }

  void _preferencesChanged() {
    final argb = widget.controller.value.highlightArgb;
    if (argb != _lastArgb) {
      _lastArgb = argb;
      _hex.text = _colorHex(argb);
      _colorError = null;
    }
    setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_preferencesChanged);
    _hex.dispose();
    super.dispose();
  }

  String _colorHex(int argb) =>
      '#${(argb & 0x00ffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';

  Future<void> _change(ReaderPreferences preferences) async {
    final serial = ++_saveSerial;
    setState(() {
      _saveError = null;
      _saving = true;
    });
    try {
      await widget.controller.update(preferences);
    } catch (error) {
      if (mounted && serial == _saveSerial) {
        setState(() => _saveError = 'Cannot save appearance: $error');
      }
    } finally {
      if (mounted && serial == _saveSerial) {
        setState(() => _saving = false);
      }
    }
  }

  void _applyCustomColor() {
    final text = _hex.text.trim();
    if (!RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(text)) {
      setState(() => _colorError = 'Enter a color as #RRGGBB.');
      return;
    }
    setState(() => _colorError = null);
    _change(
      widget.controller.value.copyWith(
        highlightArgb: 0xff000000 | int.parse(text.substring(1), radix: 16),
      ),
    );
  }

  Future<void> _close() async {
    try {
      await widget.controller.flush();
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        setState(() => _saveError = 'Cannot save appearance: $error');
      }
    }
  }

  Widget _choices<T>(
    String label,
    T selected,
    Map<T, String> choices,
    ValueChanged<T> onSelected,
  ) => Padding(
    padding: const EdgeInsets.only(bottom: 18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final choice in choices.entries)
              ChoiceChip(
                label: Text(
                  choice.value,
                  style: TextStyle(
                    fontFamily: choice.key is ReaderFont
                        ? widget.controller.value
                              .copyWith(font: choice.key as ReaderFont)
                              .fontFamily
                        : null,
                    fontWeight: selected == choice.key
                        ? FontWeight.w600
                        : FontWeight.normal,
                  ),
                ),
                selected: selected == choice.key,
                onSelected: (_) => onSelected(choice.key),
              ),
          ],
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final preferences = widget.controller.value;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final preview = TextStyle(
      fontFamily: preferences.fontFamily,
      fontSize: preferences.fontSize,
      height: preferences.lineSpacing.height,
      letterSpacing: preferences.letterSpacing.em * preferences.fontSize,
      color: colors.onSurface,
    );
    final (before, word, after) = switch (preferences.highlightRange) {
      HighlightRangeMode.word => ('The ', 'river', ' flowed, quiet and deep.'),
      HighlightRangeMode.phrase => (
        '',
        'The river flowed,',
        ' quiet and deep.',
      ),
      HighlightRangeMode.sentence => (
        '',
        'The river flowed, quiet and deep.',
        '',
      ),
    };
    final sample = Container(
      margin: const EdgeInsets.only(bottom: 18),
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
      ),
      child: ReadingMarker(
        range: preferences.highlightStyle == HighlightStyle.background
            ? TextRange(start: before.length, end: before.length + word.length)
            : TextRange.empty,
        color: preferences.markerColor(colors),
        child: Text.rich(
          TextSpan(
            style: preview,
            children: [
              TextSpan(text: before),
              TextSpan(
                text: word,
                style: preferences.applyHighlight(
                  preview,
                  colors,
                  paintBackground: false,
                ),
              ),
              TextSpan(text: after),
            ],
          ),
          textAlign: TextAlign.center,
        ),
      ),
    );
    final media = MediaQuery.of(context);
    final pinSample =
        media.size.height - media.viewInsets.bottom > 600 &&
        media.textScaler.scale(preferences.fontSize) <= 32;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Appearance',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontFamily: 'ReaderSerif',
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Close appearance',
                onPressed: _close,
                icon: const Icon(Icons.close),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: false, label: Text('Page')),
              ButtonSegment(value: true, label: Text('Highlight')),
            ],
            selected: {_showHighlight},
            onSelectionChanged: (value) =>
                setState(() => _showHighlight = value.first),
          ),
        ),
        if (pinSample)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: sample,
          ),
        Flexible(
          child: SingleChildScrollView(
            key: ValueKey(_showHighlight),
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!pinSample) sample,
                if (!_showHighlight) ...[
                  _choices(
                    'Theme',
                    preferences.themeMode,
                    const {
                      ThemeMode.system: 'System',
                      ThemeMode.light: 'Light',
                      ThemeMode.dark: 'Dark',
                    },
                    (value) => _change(preferences.copyWith(themeMode: value)),
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Cover colours on the shelf'),
                    subtitle: const Text(
                      'Tint the featured book using its artwork',
                    ),
                    value: preferences.coverTints,
                    onChanged: (value) =>
                        _change(preferences.copyWith(coverTints: value)),
                  ),
                  Text('Palette', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      for (final option in ReadingPalette.values)
                        Builder(
                          builder: (context) {
                            final selected = preferences.palette == option;
                            final night =
                                option == ReadingPalette.midnight ||
                                option == ReadingPalette.oled;
                            final swatch = preferences
                                .copyWith(palette: option)
                                .theme(
                                  night ? Brightness.dark : theme.brightness,
                                )
                                .colorScheme;
                            final label = switch (option) {
                              ReadingPalette.classic => 'Parchment',
                              ReadingPalette.midnight => 'Midnight',
                              ReadingPalette.monochrome => 'Monochrome',
                              ReadingPalette.oled => 'OLED',
                              ReadingPalette.sepia => 'Sepia',
                              ReadingPalette.ocean => 'Ocean',
                            };
                            return Semantics(
                              selected: selected,
                              button: true,
                              child: Material(
                                clipBehavior: Clip.antiAlias,
                                color: swatch.surface,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  side: BorderSide(
                                    width: selected ? 2 : 1,
                                    color: selected
                                        ? swatch.primary
                                        : swatch.outlineVariant,
                                  ),
                                ),
                                child: InkWell(
                                  onTap: () => _change(
                                    preferences.copyWith(
                                      palette: option,
                                      themeMode: night
                                          ? ThemeMode.dark
                                          : preferences.themeMode,
                                    ),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 10,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          'Aa',
                                          style: TextStyle(
                                            fontSize: 21,
                                            fontFamily: preferences.fontFamily,
                                            color: swatch.primary,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        Text(
                                          label,
                                          style: theme.textTheme.labelMedium
                                              ?.copyWith(
                                                color: swatch.onSurface,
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
                    ],
                  ),
                  const SizedBox(height: 16),
                  _choices('Book font', preferences.font, const {
                    ReaderFont.system: 'System',
                    ReaderFont.serif: 'Serif',
                    ReaderFont.sans: 'Sans',
                    ReaderFont.mono: 'Mono',
                  }, (value) => _change(preferences.copyWith(font: value))),
                  Text(
                    'Text size · ${preferences.fontSize.round()} px',
                    style: theme.textTheme.titleSmall,
                  ),
                  Slider(
                    value: preferences.fontSize,
                    min: 14,
                    max: 40,
                    divisions: 26,
                    label: '${preferences.fontSize.round()} px',
                    onChanged: (value) =>
                        _change(preferences.copyWith(fontSize: value)),
                  ),
                  _choices(
                    'Letter spacing',
                    preferences.letterSpacing,
                    const {
                      LetterSpacing.normal: 'Normal',
                      LetterSpacing.open: 'Open',
                      LetterSpacing.wide: 'Wide',
                    },
                    (value) =>
                        _change(preferences.copyWith(letterSpacing: value)),
                  ),
                  _choices(
                    'Line spacing',
                    preferences.lineSpacing,
                    const {
                      LineSpacing.compact: 'Compact',
                      LineSpacing.standard: 'Regular',
                      LineSpacing.relaxed: 'Relaxed',
                    },
                    (value) =>
                        _change(preferences.copyWith(lineSpacing: value)),
                  ),
                  _choices(
                    'Reading width',
                    preferences.readingWidth,
                    const {
                      ReadingWidth.standard: 'Standard',
                      ReadingWidth.wide: 'Wide',
                      ReadingWidth.full: 'Full width',
                    },
                    (value) =>
                        _change(preferences.copyWith(readingWidth: value)),
                  ),
                  _choices(
                    'Audio timeline',
                    preferences.timelineMode,
                    const {
                      TimelineMode.book: 'Whole book',
                      TimelineMode.chapter: 'Chapter',
                      TimelineMode.file: 'Current file',
                    },
                    (value) =>
                        _change(preferences.copyWith(timelineMode: value)),
                  ),
                ] else ...[
                  _choices(
                    'Highlight range',
                    preferences.highlightRange,
                    const {
                      HighlightRangeMode.word: 'Word',
                      HighlightRangeMode.phrase: 'Phrase',
                      HighlightRangeMode.sentence: 'Sentence',
                    },
                    (value) =>
                        _change(preferences.copyWith(highlightRange: value)),
                  ),
                  _choices(
                    'Highlight style',
                    preferences.highlightStyle,
                    const {
                      HighlightStyle.background: 'Background',
                      HighlightStyle.underline: 'Underline',
                      HighlightStyle.text: 'Text',
                      HighlightStyle.none: 'No color',
                    },
                    (value) =>
                        _change(preferences.copyWith(highlightStyle: value)),
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Bold spoken text'),
                    value: preferences.boldHighlight,
                    onChanged: (value) =>
                        _change(preferences.copyWith(boldHighlight: value)),
                  ),
                  if (preferences.highlightStyle != HighlightStyle.none) ...[
                    Text('Highlight color', style: theme.textTheme.titleSmall),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 2,
                      runSpacing: 4,
                      children: [
                        for (final entry in const {
                          0xffffda87: 'Honey',
                          0xff80cbc4: 'Teal',
                          0xffffd54f: 'Gold',
                          0xff90caf9: 'Blue',
                          0xffce93d8: 'Purple',
                          0xffef9a9a: 'Rose',
                          0xffa5d6a7: 'Green',
                        }.entries)
                          Semantics(
                            label: '${entry.value} highlight',
                            selected: preferences.highlightArgb == entry.key,
                            button: true,
                            child: Tooltip(
                              message: entry.value,
                              child: InkWell(
                                onTap: () => _change(
                                  preferences.copyWith(
                                    highlightArgb: entry.key,
                                  ),
                                ),
                                borderRadius: BorderRadius.circular(24),
                                child: Container(
                                  width: 42,
                                  height: 42,
                                  margin: const EdgeInsets.all(3),
                                  decoration: BoxDecoration(
                                    color: Color(entry.key),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color:
                                          preferences.highlightArgb == entry.key
                                          ? colors.primary
                                          : colors.outlineVariant,
                                      width:
                                          preferences.highlightArgb == entry.key
                                          ? 2
                                          : 1,
                                    ),
                                  ),
                                  child: preferences.highlightArgb == entry.key
                                      ? const Icon(
                                          Icons.check,
                                          color: Colors.black,
                                        )
                                      : null,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _hex,
                      autocorrect: false,
                      enableSuggestions: false,
                      textCapitalization: TextCapitalization.characters,
                      maxLength: 7,
                      decoration: InputDecoration(
                        labelText: 'Custom #RRGGBB',
                        errorText: _colorError,
                        counterText: '',
                        suffixIcon: IconButton(
                          tooltip: 'Apply custom color',
                          onPressed: _applyCustomColor,
                          icon: const Icon(Icons.check),
                        ),
                      ),
                      onSubmitted: (_) => _applyCustomColor(),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      colors.brightness == Brightness.dark &&
                              preferences.highlightStyle ==
                                  HighlightStyle.background
                          ? 'Dark mode shades the highlight to keep the text bright.'
                          : 'Text and underline colors adjust for readable contrast.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 18),
                ],
                if (_saveError != null)
                  Semantics(
                    liveRegion: true,
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      color: colors.errorContainer,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _saveError!,
                            style: TextStyle(color: colors.onErrorContainer),
                          ),
                          TextButton(
                            onPressed: () => _change(widget.controller.value),
                            child: const Text('Retry save'),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  Text(
                    _saving
                        ? 'Saving…'
                        : 'Changes apply live and save automatically.',
                    style: theme.textTheme.bodySmall,
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
