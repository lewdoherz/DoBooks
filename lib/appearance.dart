import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'reading_style.dart';

enum ReaderMode { read, combined, listen }

enum PageLayout { scroll, pages, spread }

enum ReadingPalette { classic, sepia, ocean, midnight, monochrome, oled }

enum ReaderFont { system, serif, sans, mono }

enum LineSpacing {
  compact(1.4),
  standard(1.62),
  relaxed(1.88);

  const LineSpacing(this.height);
  final double height;
}

enum ReadingWidth {
  standard(BoxConstraints(maxWidth: 820)),
  wide(BoxConstraints(maxWidth: 1200)),
  full(BoxConstraints());

  const ReadingWidth(this.constraints);
  final BoxConstraints constraints;
}

enum HighlightStyle { background, underline, text, none }

enum HighlightRangeMode { word, phrase, sentence, dual }

enum FollowBand {
  upper(.27),
  middle(.46),
  lower(.62);

  const FollowBand(this.anchor);
  final double anchor;
}

enum FollowMotion {
  still(0),
  quick(190),
  gentle(360);

  const FollowMotion(this.milliseconds);
  final int milliseconds;
}

/// Latency in wall-clock milliseconds. Never sent with progress or book files.
@immutable
class DisplayTiming {
  const DisplayTiming({this.deviceMs = 0, this.books = const {}});
  final int deviceMs;
  final Map<String, int> books;
  static const limit = 1000;
  static int _bound(int value) => value.clamp(-limit, limit);
  int forBook(String? id) => books[id] ?? deviceMs;
  int visualPosition(int position, double speed, String id) =>
      position - (forBook(id) * speed).round();

  DisplayTiming adjust(int value, {String? book}) {
    if (book == null) {
      return DisplayTiming(deviceMs: _bound(value), books: books);
    }
    return DisplayTiming(
      deviceMs: deviceMs,
      books: Map.unmodifiable({...books, book: _bound(value)}),
    );
  }

  DisplayTiming inherit(String id) => DisplayTiming(
    deviceMs: deviceMs,
    books: Map.unmodifiable({...books}..remove(id)),
  );

  Map<String, dynamic> toJson() => {
    'deviceMs': _bound(deviceMs),
    'books': books,
  };
  factory DisplayTiming.fromJson(dynamic data) {
    if (data is! Map) return const DisplayTiming();
    final books = data['books'];
    return DisplayTiming(
      deviceMs: data['deviceMs'] is int ? _bound(data['deviceMs']) : 0,
      books: Map.unmodifiable(<String, int>{
        if (books is Map)
          for (final e in books.entries)
            if (e.key is String && e.value is int)
              e.key as String: _bound(e.value),
      }),
    );
  }
}

enum WordSpacing {
  normal(0),
  open(.08),
  wide(.16);

  const WordSpacing(this.em);
  final double em;
}

enum LetterSpacing {
  normal(0),
  open(.035),
  wide(.07);

  final double em;
  const LetterSpacing(this.em);
}

enum PageTaps {
  off(0),
  standard(.18),
  wide(.3);

  const PageTaps(this.fraction);
  final double fraction;
  int step(
    double x,
    double width, {
    required bool rtl,
    required bool reversed,
  }) {
    if (width <= 0 || this == PageTaps.off || x < 0 || x > width) return 0;
    if (x >= width * fraction && x <= width * (1 - fraction)) return 0;
    return ((x > width / 2) != rtl) != reversed ? 1 : -1;
  }
}

enum TimelineMode { book, chapter, file }

@immutable
class ReaderPreferences {
  final ThemeMode themeMode;
  final ReaderMode readerMode;
  final PageLayout readLayout, combinedLayout;
  final int margin, paragraphGap;
  final bool justify;
  final PageTaps pageTaps;
  final bool swipePages, reverseTaps, pinControls;
  PageLayout layoutFor(ReaderMode mode) =>
      mode == ReaderMode.read ? readLayout : combinedLayout;
  final ReadingPalette palette;
  final ReaderFont font;
  final double fontSize;
  final LineSpacing lineSpacing;
  final LetterSpacing letterSpacing;
  final WordSpacing wordSpacing;
  final bool strongText;
  final int paperArgb, accentArgb;
  final SavedStyles savedStyles;
  final StyleLink styleLink;
  final ReadingWidth readingWidth;
  final HighlightStyle highlightStyle;
  final bool boldHighlight;
  final int highlightArgb;
  final HighlightRangeMode highlightRange;
  final FollowBand followBand;
  final FollowMotion motion;
  final bool holdPassage, focusParagraph;
  final DisplayTiming timing;
  bool get dual => highlightRange == HighlightRangeMode.dual;
  final bool smartResume,
      autoplayNext,
      coverGrid,
      downloadNext,
      compactCovers,
      coverTints;
  final TimelineMode timelineMode;

  const ReaderPreferences({
    this.themeMode = ThemeMode.system,
    this.readerMode = ReaderMode.combined,
    this.readLayout = PageLayout.pages,
    this.combinedLayout = PageLayout.scroll,
    this.margin = 20,
    this.paragraphGap = 14,
    this.justify = false,
    this.pageTaps = PageTaps.standard,
    this.swipePages = true,
    this.reverseTaps = false,
    this.pinControls = false,
    this.palette = ReadingPalette.classic,
    this.font = ReaderFont.serif,
    this.fontSize = 19,
    this.letterSpacing = LetterSpacing.normal,
    this.wordSpacing = WordSpacing.normal,
    this.strongText = false,
    this.paperArgb = 0,
    this.accentArgb = 0,
    this.savedStyles = const {},
    this.styleLink = const StyleLink(),
    this.lineSpacing = LineSpacing.standard,
    this.readingWidth = ReadingWidth.standard,
    this.highlightStyle = HighlightStyle.background,
    this.boldHighlight = false,
    this.highlightArgb = 0xffffda87,
    this.highlightRange = HighlightRangeMode.word,
    this.followBand = FollowBand.middle,
    this.motion = FollowMotion.gentle,
    this.holdPassage = false,
    this.focusParagraph = false,
    this.timing = const DisplayTiming(),
    this.autoplayNext = false,
    this.coverGrid = true,
    this.compactCovers = false,
    this.coverTints = false,
    this.downloadNext = false,
    this.smartResume = true,
    this.timelineMode = TimelineMode.book,
  });

  ReaderPreferences copyWith({
    ThemeMode? themeMode,
    ReaderMode? readerMode,
    PageLayout? readLayout,
    PageLayout? combinedLayout,
    int? margin,
    int? paragraphGap,
    bool? justify,
    PageTaps? pageTaps,
    bool? swipePages,
    bool? reverseTaps,
    bool? pinControls,
    ReadingPalette? palette,
    ReaderFont? font,
    double? fontSize,
    LineSpacing? lineSpacing,
    LetterSpacing? letterSpacing,
    WordSpacing? wordSpacing,
    bool? strongText,
    int? paperArgb,
    int? accentArgb,
    SavedStyles? savedStyles,
    StyleLink? styleLink,
    ReadingWidth? readingWidth,
    HighlightStyle? highlightStyle,
    bool? boldHighlight,
    int? highlightArgb,
    HighlightRangeMode? highlightRange,
    FollowBand? followBand,
    FollowMotion? motion,
    bool? holdPassage,
    bool? focusParagraph,
    DisplayTiming? timing,
    bool? autoplayNext,
    bool? coverGrid,
    bool? compactCovers,
    bool? coverTints,
    bool? downloadNext,
    bool? smartResume,
    TimelineMode? timelineMode,
  }) => ReaderPreferences(
    themeMode: themeMode ?? this.themeMode,
    readerMode: readerMode ?? this.readerMode,
    readLayout: readLayout ?? this.readLayout,
    combinedLayout: combinedLayout ?? this.combinedLayout,
    margin: (margin ?? this.margin).clamp(8, 48),
    paragraphGap: (paragraphGap ?? this.paragraphGap).clamp(0, 32),
    justify: justify ?? this.justify,
    pageTaps: pageTaps ?? this.pageTaps,
    swipePages: swipePages ?? this.swipePages,
    reverseTaps: reverseTaps ?? this.reverseTaps,
    pinControls: pinControls ?? this.pinControls,
    palette: palette ?? this.palette,
    font: font ?? this.font,
    fontSize: _safeFontSize(fontSize ?? this.fontSize),
    letterSpacing: letterSpacing ?? this.letterSpacing,
    wordSpacing: wordSpacing ?? this.wordSpacing,
    strongText: strongText ?? this.strongText,
    paperArgb: _customColor(paperArgb ?? this.paperArgb),
    accentArgb: _customColor(accentArgb ?? this.accentArgb),
    savedStyles: savedStyles == null
        ? this.savedStyles
        : readSavedStyles(savedStyles),
    styleLink: styleLink ?? this.styleLink,
    lineSpacing: lineSpacing ?? this.lineSpacing,
    readingWidth: readingWidth ?? this.readingWidth,
    highlightStyle: highlightStyle ?? this.highlightStyle,
    boldHighlight: boldHighlight ?? this.boldHighlight,
    highlightArgb: _opaque(highlightArgb ?? this.highlightArgb),
    highlightRange: highlightRange ?? this.highlightRange,
    followBand: followBand ?? this.followBand,
    motion: motion ?? this.motion,
    holdPassage: holdPassage ?? this.holdPassage,
    focusParagraph: focusParagraph ?? this.focusParagraph,
    timing: timing ?? this.timing,
    autoplayNext: autoplayNext ?? this.autoplayNext,
    coverGrid: coverGrid ?? this.coverGrid,
    compactCovers: compactCovers ?? this.compactCovers,
    coverTints: coverTints ?? this.coverTints,
    downloadNext: downloadNext ?? this.downloadNext,
    smartResume: smartResume ?? this.smartResume,
    timelineMode: timelineMode ?? this.timelineMode,
  );

  factory ReaderPreferences.fromJson(Map<String, dynamic> json) {
    if (json['schemaVersion'] != 1) return const ReaderPreferences();
    final legacyBold = json['highlightStyle'] == 'bold';
    return ReaderPreferences(
      readerMode: _enumValue(
        ReaderMode.values,
        json['readerMode'],
        ReaderMode.combined,
      ),
      readLayout: _enumValue(
        PageLayout.values,
        json['readLayout'],
        PageLayout.pages,
      ),
      combinedLayout: _enumValue(
        PageLayout.values,
        json['combinedLayout'],
        PageLayout.scroll,
      ),
      margin: json['margin'] is int ? (json['margin'] as int).clamp(8, 48) : 20,
      paragraphGap: json['paragraphGap'] is int
          ? (json['paragraphGap'] as int).clamp(0, 32)
          : 14,
      justify: json['justify'] == true,
      pageTaps: _enumValue(
        PageTaps.values,
        json['pageTaps'],
        PageTaps.standard,
      ),
      swipePages: json['swipePages'] != false,
      reverseTaps: json['reverseTaps'] == true,
      pinControls: json['pinControls'] == true,
      themeMode: _enumValue(
        ThemeMode.values,
        json['themeMode'],
        ThemeMode.system,
      ),
      palette: _enumValue(
        ReadingPalette.values,
        json['palette'],
        ReadingPalette.classic,
      ),
      font: _enumValue(ReaderFont.values, json['font'], ReaderFont.system),
      fontSize: _safeFontSize(json['fontSize']),
      wordSpacing: _enumValue(
        WordSpacing.values,
        json['wordSpacing'],
        WordSpacing.normal,
      ),
      strongText: json['strongText'] == true,
      paperArgb: _customColor(json['paperArgb']),
      accentArgb: _customColor(json['accentArgb']),
      savedStyles: readSavedStyles(json['savedStyles'] ?? const {}),
      styleLink: StyleLink.load(json['styleLink']),
      letterSpacing: _enumValue(
        LetterSpacing.values,
        json['letterSpacing'],
        LetterSpacing.normal,
      ),
      lineSpacing: _enumValue(
        LineSpacing.values,
        json['lineSpacing'],
        LineSpacing.standard,
      ),
      readingWidth: _enumValue(
        ReadingWidth.values,
        json['readingWidth'],
        ReadingWidth.standard,
      ),
      highlightStyle: legacyBold
          ? HighlightStyle.none
          : _enumValue(
              HighlightStyle.values,
              json['highlightStyle'],
              HighlightStyle.background,
            ),
      boldHighlight: json['boldHighlight'] is bool
          ? json['boldHighlight'] as bool
          : legacyBold,
      highlightArgb: _opaque(json['highlightArgb']),
      highlightRange: _enumValue(
        HighlightRangeMode.values,
        json['highlightRange'],
        HighlightRangeMode.word,
      ),
      followBand: _enumValue(
        FollowBand.values,
        json['followBand'],
        FollowBand.middle,
      ),
      motion: _enumValue(
        FollowMotion.values,
        json['motion'],
        FollowMotion.gentle,
      ),
      holdPassage: json['holdPassage'] == true,
      focusParagraph: json['focusParagraph'] == true,
      timing: DisplayTiming.fromJson(json['displayTiming']),
      autoplayNext: json['autoplayNext'] == true,
      coverGrid: json['coverGrid'] != false,
      compactCovers: json['compactCovers'] == true,
      coverTints: json['coverTints'] == true,
      downloadNext: json['downloadNext'] == true,
      smartResume: json['smartResume'] != false,
      timelineMode: _enumValue(
        TimelineMode.values,
        json['timelineMode'],
        TimelineMode.book,
      ),
    );
  }

  Map<String, dynamic> toJson() => {
    'schemaVersion': 1,
    'themeMode': themeMode.name,
    'readerMode': readerMode.name,
    'readLayout': readLayout.name,
    'combinedLayout': combinedLayout.name,
    'margin': margin,
    'paragraphGap': paragraphGap,
    'justify': justify,
    'pageTaps': pageTaps.name,
    'swipePages': swipePages,
    'reverseTaps': reverseTaps,
    'pinControls': pinControls,
    'palette': palette.name,
    'font': font.name,
    'fontSize': _safeFontSize(fontSize),
    'letterSpacing': letterSpacing.name,
    'wordSpacing': wordSpacing.name,
    'strongText': strongText,
    'paperArgb': _customColor(paperArgb),
    'accentArgb': _customColor(accentArgb),
    'savedStyles': savedStyles,
    'styleLink': styleLink.toJson(),
    'lineSpacing': lineSpacing.name,
    'readingWidth': readingWidth.name,
    'highlightStyle': highlightStyle.name,
    'boldHighlight': boldHighlight,
    'highlightArgb': _opaque(highlightArgb),
    'highlightRange': highlightRange.name,
    'followBand': followBand.name,
    'motion': motion.name,
    'holdPassage': holdPassage,
    'focusParagraph': focusParagraph,
    'displayTiming': timing.toJson(),
    'autoplayNext': autoplayNext,
    'coverGrid': coverGrid,
    'compactCovers': compactCovers,
    'coverTints': coverTints,
    'downloadNext': downloadNext,
    'smartResume': smartResume,
    'timelineMode': timelineMode.name,
  };

  static int _customColor(Object? value) =>
      value is int && value >= 0xff000000 && value <= 0xffffffff ? value : 0;

  StyleMap get style => readStyle(toJson(), extract: true);
  ReadingStyles get styles => ReadingStyles(style, savedStyles);
  ReaderPreferences applyStyle(StyleMap value) =>
      ReaderPreferences.fromJson({...toJson(), ...readStyle(value)});
  ReaderPreferences applyStyles(ReadingStyles shared, StyleLink link) =>
      applyStyle(shared.active)
          .copyWith(savedStyles: shared.saved, styleLink: link);

  String? get fontFamily => switch (font) {
    ReaderFont.system => null,
    ReaderFont.serif => 'ReaderSerif',
    ReaderFont.sans => 'ReaderSans',
    ReaderFont.mono => 'ReaderMono',
  };

  // Keep the chosen pigment in settings. On a night page, use a deeper
  // shade behind light type so the letters don't invert as narration moves.
  Color markerColor(ColorScheme colors) {
    final selected = Color(_opaque(highlightArgb));
    if (colors.brightness == Brightness.light) return selected;
    final tint = Color.lerp(colors.surface, selected, .36)!;
    // Even a very dark swatch should remain distinct from the page, and a
    // very pale one should still leave room for white lettering.
    final visible = _readableColor(tint, colors.surface, minimum: 2);
    return _readableColor(visible, Colors.white, minimum: 7);
  }

  Color passageColor(ColorScheme colors) {
    final tint = markerColor(colors);
    var strength = colors.brightness == Brightness.dark ? .80 : .52;
    var wash = Color.lerp(colors.surface, tint, strength)!;
    while (strength > .1 && _contrast(colors.onSurface, wash) < 4.5) {
      strength -= .06;
      wash = Color.lerp(colors.surface, tint, strength)!;
    }
    return wash;
  }

  Color accentColor(ColorScheme colors) => _readableColor(
    Color(_opaque(highlightArgb)),
    passageColor(colors),
    minimum: 3.5,
  );

  TextStyle dualAccent(TextStyle base, ColorScheme colors) => base.copyWith(
    decoration: TextDecoration.combine([
      if (base.decoration != null) base.decoration!,
      TextDecoration.underline,
    ]),
    decorationColor: accentColor(colors),
    decorationThickness: boldHighlight ? 3 : 2,
  );

  TextStyle applyHighlight(
    TextStyle base,
    ColorScheme colors, {
    bool paintBackground = true,
  }) {
    final weight = base.fontWeight ?? FontWeight.normal;
    final highlightedWeight =
        boldHighlight && weight.value < FontWeight.bold.value
        ? FontWeight.bold
        : base.fontWeight;
    final dark = colors.brightness == Brightness.dark;
    final emphasize =
        dark &&
        boldHighlight &&
        base.foreground == null &&
        (base.color == null || base.color == colors.onSurface);
    if (highlightStyle == HighlightStyle.none) {
      return highlightedWeight == base.fontWeight && !emphasize
          ? base
          : base.copyWith(
              fontWeight: highlightedWeight,
              color: emphasize ? Colors.white : null,
            );
    }
    final selected = Color(_opaque(highlightArgb));
    final background = highlightStyle == HighlightStyle.background
        ? markerColor(colors)
        : colors.surface;
    final ink = switch (highlightStyle) {
      HighlightStyle.background => _contrastingInk(background),
      HighlightStyle.text => _readableColor(
        selected,
        background,
        minimum: dark ? 7 : 4.5,
      ),
      HighlightStyle.underline when emphasize => Colors.white,
      _ => _readableColor(
        base.foreground?.color ?? base.color ?? colors.onSurface,
        background,
      ),
    };
    final decoration = highlightStyle == HighlightStyle.underline
        ? TextDecoration.combine([
            if (base.decoration != null) base.decoration!,
            TextDecoration.underline,
          ])
        : base.decoration;
    return base.copyWith(
      fontWeight: highlightedWeight,
      color: base.foreground == null ? ink : null,
      foreground: base.foreground == null ? null : (Paint()..color = ink),
      backgroundColor:
          paintBackground &&
              highlightStyle == HighlightStyle.background &&
              base.background == null
          ? background
          : null,
      background:
          paintBackground &&
              highlightStyle == HighlightStyle.background &&
              base.background != null
          ? (Paint()..color = background)
          : null,
      decoration: decoration,
      decorationColor: highlightStyle == HighlightStyle.underline
          ? _readableColor(selected, colors.surface)
          : ink,
      decorationThickness: highlightStyle == HighlightStyle.underline
          ? 2
          : base.decorationThickness,
    );
  }

  // These are app colors only; reader typography is applied by the book view.
  ThemeData theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    var colors = ColorScheme.fromSeed(
      seedColor: dark ? const Color(0xffd5ae7c) : const Color(0xff185d50),
      brightness: brightness,
      primary: dark ? const Color(0xffe7c69a) : const Color(0xff145b4e),
      onPrimary: dark ? const Color(0xff2c2116) : Colors.white,
      primaryContainer: dark
          ? const Color(0xff4b3b2c)
          : const Color(0xffdeeee5),
      onPrimaryContainer: dark
          ? const Color(0xffffe2bd)
          : const Color(0xff124f43),
      surface: dark ? const Color(0xff151516) : const Color(0xfffffbf3),
      surfaceContainerLowest: dark ? const Color(0xff101011) : null,
      surfaceContainerLow: dark
          ? const Color(0xff1e1e20)
          : const Color(0xfff8f4eb),
      surfaceContainer: dark
          ? const Color(0xff252527)
          : const Color(0xfff1ede3),
      surfaceContainerHigh: dark ? const Color(0xff2a2a2d) : null,
      surfaceContainerHighest: dark ? const Color(0xff363639) : null,
      onSurface: dark ? const Color(0xffeceae7) : const Color(0xff222d29),
      onSurfaceVariant: dark
          ? const Color(0xffbdbbc0)
          : const Color(0xff58645e),
      outline: dark ? const Color(0xff939196) : null,
      outlineVariant: dark ? const Color(0xff414144) : const Color(0xffdeded2),
    );
    if (palette == ReadingPalette.sepia || palette == ReadingPalette.ocean) {
      final warm = palette == ReadingPalette.sepia;
      Color tone(int paper, int coffee, int mist, int ocean) =>
          Color(warm ? (dark ? coffee : paper) : (dark ? ocean : mist));
      colors = colors.copyWith(
        primary: tone(0xff834721, 0xfff0ba82, 0xff275c86, 0xff97cefe),
        onPrimary: tone(0xffffffff, 0xff381c0b, 0xffffffff, 0xff0b2943),
        primaryContainer: tone(0xffefd5af, 0xff553724, 0xffd9eafa, 0xff1d3e59),
        secondaryContainer: tone(
          0xffefd5af,
          0xff553724,
          0xffd9eafa,
          0xff1d3e59,
        ),
        onSecondaryContainer: tone(
          0xff5a3019,
          0xffffe2c3,
          0xff143d5b,
          0xffd8edff,
        ),
        onPrimaryContainer: tone(
          0xff5a3019,
          0xffffe2c3,
          0xff143d5b,
          0xffd8edff,
        ),
        surface: tone(0xfffaf0d9, 0xff1e1814, 0xfff5f9fc, 0xff0e1722),
        surfaceContainerLowest: tone(
          0xfffff7e4,
          0xff17120e,
          0xffffffff,
          0xff0b121a,
        ),
        surfaceContainerLow: tone(
          0xfff3e7cb,
          0xff2a211c,
          0xffeaf1f7,
          0xff152434,
        ),
        surfaceContainer: tone(0xffece0c3, 0xff342922, 0xffe4edf6, 0xff1b2c3d),
        surfaceContainerHigh: tone(
          0xffebdaba,
          0xff3e3027,
          0xffdee9f2,
          0xff233649,
        ),
        surfaceContainerHighest: tone(
          0xffe5d4b4,
          0xff47372c,
          0xffd8e4ee,
          0xff2b4053,
        ),
        onSurface: tone(0xff38281a, 0xfff6e6ce, 0xff1d2d3b, 0xffe3edf8),
        onSurfaceVariant: tone(0xff68533c, 0xffcdbda9, 0xff485d71, 0xffaec4d7),
        outline: tone(0xff8a7157, 0xffa58d79, 0xff708290, 0xff819aaf),
        outlineVariant: tone(0xffd8c5a3, 0xff544235, 0xffcbdbe6, 0xff32485e),
      );
    }
    if (palette == ReadingPalette.midnight) {
      colors = ColorScheme.fromSeed(
        seedColor: const Color(0xffb08b52),
        brightness: brightness,
        primary: dark ? const Color(0xffefd39c) : const Color(0xff734d17),
        onPrimary: dark ? const Color(0xff352203) : Colors.white,
        primaryContainer: dark
            ? const Color(0xff403a30)
            : const Color(0xffffe9bf),
        onPrimaryContainer: dark
            ? const Color(0xffffe5b6)
            : const Color(0xff422906),
        surface: dark ? const Color(0xff0c1423) : const Color(0xfff6f8fe),
        surfaceContainerLowest: dark ? const Color(0xff080f1e) : Colors.white,
        surfaceContainerLow: dark
            ? const Color(0xff131f34)
            : const Color(0xffeaf0fa),
        surfaceContainer: dark
            ? const Color(0xff1b2a43)
            : const Color(0xffe1e9f4),
        surfaceContainerHigh: dark
            ? const Color(0xff22334e)
            : const Color(0xffd9e4f3),
        surfaceContainerHighest: dark
            ? const Color(0xff2b3d57)
            : const Color(0xffcfdcec),
        onSurface: dark ? const Color(0xfff4efe3) : const Color(0xff141e33),
        onSurfaceVariant: dark
            ? const Color(0xffbdc9df)
            : const Color(0xff364461),
        outlineVariant: dark
            ? const Color(0xff35435c)
            : const Color(0xffc7d1e2),
      );
    }
    if (palette == ReadingPalette.monochrome) {
      colors = ColorScheme.fromSeed(
        seedColor: Colors.grey,
        brightness: brightness,
        dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
      );
    }
    if (palette == ReadingPalette.oled && dark) {
      colors = colors.copyWith(
        surface: Colors.black,
        surfaceContainerLowest: Colors.black,
        surfaceContainerLow: const Color(0xff0c0e0e),
        surfaceContainer: const Color(0xff101415),
        surfaceContainerHigh: const Color(0xff151b1c),
        surfaceContainerHighest: const Color(0xff202829),
        primary: const Color(0xff8ee4c3),
        onPrimary: const Color(0xff003829),
        primaryContainer: const Color(0xff13352a),
        onPrimaryContainer: const Color(0xffb7f6da),
        onSurface: const Color(0xffeff6f3),
        onSurfaceVariant: const Color(0xffbecbc6),
      );
    }
    if (accentArgb != 0 || paperArgb != 0) {
      final accent = accentArgb == 0 ? colors.primary : Color(accentArgb);
      final custom = ColorScheme.fromSeed(
        seedColor: accent,
        brightness: brightness,
      );
      final requested = Color(paperArgb);
      // The opposite system brightness uses a tonal companion.
      final page =
          paperArgb != 0 &&
              ThemeData.estimateBrightnessForColor(requested) == brightness
          ? requested
          : custom.surface;
      final ink = _contrastingInk(page);
      final brand = _readableColor(accent, page);
      Color lift(double amount) => Color.lerp(page, brand, amount)!;
      colors = custom.copyWith(
        surface: page,
        onSurface: _readableColor(custom.onSurface, page),
        primary: brand,
        onPrimary: _contrastingInk(brand),
        onSurfaceVariant: _readableColor(custom.onSurfaceVariant, page),
        surfaceContainerLowest: page,
        surfaceContainerLow: lift(.04),
        surfaceContainer: lift(.07),
        surfaceContainerHigh: lift(.10),
        surfaceContainerHighest: lift(.13),
        outlineVariant: Color.lerp(page, ink, .2),
        outline: Color.lerp(page, ink, .56),
      );
    }
    return ThemeData(
      colorScheme: colors,
      useMaterial3: true,
      scaffoldBackgroundColor: colors.surface,
      appBarTheme: AppBarTheme(
        centerTitle: false,
        backgroundColor: colors.surface,
        scrolledUnderElevation: 0,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: colors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colors.surface,
        dragHandleColor: colors.outlineVariant,
      ),
      chipTheme: ChipThemeData(
        showCheckmark: false,
        selectedColor: colors.primaryContainer,
        shape: const StadiumBorder(),
        side: BorderSide(color: colors.outlineVariant),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(minimumSize: const Size(64, 48)),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(minimumSize: const Size(64, 48)),
      ),
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
      ),
    );
  }
}

T _enumValue<T extends Enum>(List<T> values, Object? stored, T fallback) {
  for (final value in values) {
    if (value.name == stored) return value;
  }
  return fallback;
}

double _safeFontSize(Object? value) =>
    value is num && value.isFinite ? value.toDouble().clamp(14.0, 40.0) : 19;

int _opaque(Object? value) => value is int && value >= 0 && value <= 0xffffffff
    ? 0xff000000 | (value & 0x00ffffff)
    : 0xff80cbc4;

double _contrast(Color first, Color second) {
  final a = first.computeLuminance();
  final b = second.computeLuminance();
  return a >= b ? (a + 0.05) / (b + 0.05) : (b + 0.05) / (a + 0.05);
}

Color _contrastingInk(Color background) =>
    _contrast(Colors.black, background) >= _contrast(Colors.white, background)
    ? Colors.black
    : Colors.white;

Color _readableColor(Color selected, Color background, {double minimum = 4.5}) {
  final opaque = Color.alphaBlend(selected, background);
  if (_contrast(opaque, background) >= minimum) return opaque;
  final target = _contrastingInk(background);
  var low = 0.0;
  var high = 1.0;
  for (var i = 0; i < 16; i++) {
    final middle = (low + high) / 2;
    if (_contrast(Color.lerp(opaque, target, middle)!, background) >= minimum) {
      high = middle;
    } else {
      low = middle;
    }
  }
  return Color.lerp(opaque, target, high)!;
}

class AppearanceController extends ChangeNotifier {
  final File _file;
  ReaderPreferences _value;
  ReaderPreferences get value => _value;
  final List<({int revision, Completer<void> completion})> _waiters = [];
  int _revision = 0;
  int _handledRevision = 0;
  Future<void>? _saving;
  Object? _saveError;
  StackTrace? _saveStack;

  AppearanceController._(this._file, this._value);

  static Future<AppearanceController> load(File file) async {
    if (!await file.exists()) {
      return AppearanceController._(file, const ReaderPreferences());
    }
    final json = jsonDecode(await file.readAsString());
    if (json is! Map<String, dynamic>) {
      throw const FormatException('Appearance settings must be a JSON object.');
    }
    return AppearanceController._(file, ReaderPreferences.fromJson(json));
  }

  Future<void> update(ReaderPreferences preferences) {
    _value = preferences.copyWith();
    final completion = Completer<void>();
    _waiters.add((revision: ++_revision, completion: completion));
    // Debounce the first snapshot; edits during a write share the next snapshot.
    _saving ??= Future<void>.delayed(
      const Duration(milliseconds: 120),
      _writePending,
    );
    notifyListeners();
    return completion.future;
  }

  Future<void> _writePending() async {
    while (_handledRevision < _revision) {
      final revision = _revision;
      final preferences = _value;
      Object? error;
      StackTrace? stack;
      try {
        await _file.parent.create(recursive: true);
        final temporary = File('${_file.path}.tmp');
        await temporary.writeAsString(
          jsonEncode(preferences.toJson()),
          flush: true,
        );
        await temporary.rename(_file.path);
      } catch (failure, trace) {
        error = failure;
        stack = trace;
      }
      _saveError = error;
      _saveStack = stack;
      _handledRevision = revision;
      var completed = 0;
      while (completed < _waiters.length &&
          _waiters[completed].revision <= revision) {
        completed++;
      }
      for (var i = 0; i < completed; i++) {
        final waiter = _waiters[i].completion;
        if (error == null) {
          waiter.complete();
        } else {
          waiter.completeError(error, stack);
        }
      }
      _waiters.removeRange(0, completed);
    }
    _saving = null;
  }

  Future<void> flush() async {
    while (_saving != null) {
      await _saving;
    }
    final error = _saveError;
    if (error != null) Error.throwWithStackTrace(error, _saveStack!);
  }
}

bool _fontLicensesRegistered = false;

void registerReaderFontLicenses() {
  if (_fontLicensesRegistered) return;
  _fontLicensesRegistered = true;
  LicenseRegistry.addLicense(() async* {
    for (final font in const [
      ('PT Serif', 'assets/fonts/PT_Serif-Web-OFL.txt'),
      ('PT Sans', 'assets/fonts/PT_Sans-Web-OFL.txt'),
      ('IBM Plex Mono', 'assets/fonts/IBMPlexMono-OFL.txt'),
    ]) {
      yield LicenseEntryWithLineBreaks([
        font.$1,
      ], await rootBundle.loadString(font.$2));
    }
  });
}
