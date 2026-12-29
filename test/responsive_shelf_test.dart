import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/bookshelf.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

class _Shelf extends BookLibrary {
  _Shelf(super.root);
  @override
  Future<List<ReaderBook>> books() async => [
    for (final name in ['Aurora', 'Birch', 'Cliff'])
      ReaderBook.fromJson(
        serverManifest(id: name, title: name, author: 'Author')
          ..['blocks'].removeLast(),
        root.path,
      ),
  ];
  @override
  Future<String?> mostRecent(List<ReaderBook> books) async => 'Birch';
  @override
  Future<ReadingProgress> progress(ReaderBook book) async =>
      ReadingProgress(positionMs: book.id == 'Birch' ? 500 : 0);
}

void main() {
  testWidgets(
    'Recent book is featured on small screens and selectable in the reading desk',
    (tester) async {
      final appearance = (await tester.runAsync(
        () => AppearanceController.load(
          File(
            '${Directory.systemTemp.path}/no-such-pref-${DateTime.now().microsecondsSinceEpoch}',
          ),
        ),
      ))!;
      addTearDown(appearance.dispose);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final library = _Shelf(Directory.systemTemp);
      for (final width in [320, 390, 800, 1250]) {
        tester.view.physicalSize = Size(width.toDouble(), 920);
        await tester.pumpWidget(
          MaterialApp(
            theme: appearance.value.theme(Brightness.light),
            home: LibraryScreen(library: library, appearance: appearance),
          ),
        );
        await tester.pumpAndSettle();
        final desk = width >= 740;
        expect(find.text(desk ? 'Reading desk' : 'Bookshelf'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(ContinueBook),
            matching: find.text('Read & Listen'),
          ),
          findsOneWidget,
        );
        expect(find.text('Listen'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(ContinueBook),
            matching: find.text('Hello world.'),
          ),
          findsOneWidget,
          reason: 'The saved narration has an excerpt at width $width',
        );
        if (desk) expect(find.text('Last heard  ·  One'), findsOneWidget);
        expect(find.byType(DeskRail), desk ? findsOneWidget : findsNothing);
        expect(tester.takeException(), isNull);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        final search = tester.widget<TextField>(find.byType(TextField));
        expect(search.focusNode!.hasFocus, true, reason: 'Ctrl+F at $width');
        await tester.enterText(find.byType(TextField), 'i');
        await tester.pumpAndSettle();
        expect(search.focusNode!.hasFocus, true);
        expect(find.text('2 matches'), findsOneWidget);
        expect(find.text('Search inside books'), findsOneWidget);
        if (!desk) expect(find.byType(ContinueBook), findsNothing);
        await tester.enterText(find.byType(TextField), 'missing');
        await tester.pumpAndSettle();
        expect(find.text('0 matches'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('0 matches'), findsNothing);
        await tester.enterText(find.byType(TextField), '  cLIff ');
        await tester.pumpAndSettle();
        expect(find.text('Birch'), findsNothing);
        expect(find.text('Read only'), findsOneWidget);
        await tester.tap(find.byTooltip('Clear search'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Filter and sort'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(CheckedPopupMenuItem<String>, 'In progress'),
        );
        await tester.pumpAndSettle();
        expect(find.text('Cliff'), findsNothing);
        expect(
          find.descendant(
            of: find.byType(ContinueBook),
            matching: find.text('Read & Listen'),
          ),
          findsOneWidget,
        );
        expect(find.text('Listen'), findsOneWidget);
        final chip = tester.widget<InputChip>(find.byType(InputChip));
        chip.onDeleted!();
        await tester.pumpAndSettle();
        if (Platform.isWindows && width < 440) {
          expect(find.byTooltip('Prepare on this PC'), findsNothing);
          await tester.tap(find.byTooltip('Library tools'));
          await tester.pumpAndSettle();
          expect(find.text('Prepare on this PC'), findsOneWidget);
          await tester.tapAt(const Offset(5, 5));
          await tester.pumpAndSettle();
        }
        if (desk) {
          await tester.tap(find.text('Cliff').first);
          await tester.pumpAndSettle();
          expect(find.text('Read only'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.tap(find.text('Birch').first);
          await tester.pumpAndSettle();
        }
      }
    },
  );
}
