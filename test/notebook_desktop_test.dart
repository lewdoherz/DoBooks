import 'dart:io';

import 'package:audiosubs_reader/annotations.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/notebook.dart';
import 'package:audiosubs_reader/notebook_page.dart';
import 'package:audiosubs_reader/passage_store.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chapter_fixtures.dart';

void main() {
  testWidgets(
    'Desktop filters, export selection, undo and shortcuts after switching tabs',
    (t) async {
      final dir = (await t.runAsync(
        () => Directory.systemTemp.createTemp('ebook-'),
      ))!;
      final book = chaptersFixture(directory: dir.path);
      final lib = BookLibrary(Directory('${dir.path}/books'));
      final store = (await t.runAsync(() async {
        await File('${dir.path}/book.json').writeAsString('{}');
        final store = await PassageStore.open(lib, book, null);
        await store.save(store.page(3, 7)!.withNote('#river'), ebook: true);
        await store.save(
          const Passage(track: 0, ms: 800, note: 'Voices #listen'),
        );
        return store;
      }))!;
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1230, 900);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      Future<void> drain() async {
        for (int i = 0; i < 25; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 8)),
          );
          await t.pump(const Duration(milliseconds: 40));
        }
      }

      Future<void> tap(Finder f) async {
        await t.tap(f.first);
        await drain();
      }

      try {
        final item = ShelfItem(local: book);
        final idx = LibraryIndex(lib, [item], active: item, borrowed: store);
        await t.pumpWidget(
          MaterialApp(
            home: NotebookPage(index: idx, saved: true, activity: () {}),
          ),
        );
        await drain();
        expect(find.text('#river'), findsOneWidget);

        expect(find.text('Voices #listen'), findsOneWidget);
        await tap(find.byTooltip('Filter by Date'));
        await tap(find.widgetWithText(CheckedPopupMenuItem<int>, 'Today'));
        expect(find.byTooltip('Passage actions'), findsNWidgets(2));
        await tap(find.byTooltip('Filter by Tag'));
        await tap(find.widgetWithText(CheckedPopupMenuItem<int>, '#listen'));
        expect(find.byTooltip('Passage actions'), findsOneWidget);
        expect(find.text('#river'), findsNothing);
        await tap(find.byTooltip('Passage actions'));
        await tap(find.text('Select for export'));
        expect(find.text('1 selected'), findsOneWidget);
        await tap(find.byTooltip('Export notebook'));
        expect(find.text('Export 1 selected'), findsOneWidget);
        expect(find.text('Markdown'), findsOneWidget);
        expect(find.text('Plain text'), findsOneWidget);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await drain();
        await tap(find.byTooltip('Clear selection'));
        await tap(find.byTooltip('Passage actions'));
        await tap(find.text('Remove'));
        expect(store.entries.length, 1);
        await tap(find.text('Undo'));
        expect(store.entries.length, 2);
        expect(find.text('Voices #listen'), findsOneWidget);
        await tap(find.text('Clear filters'));
        expect(find.byTooltip('Passage actions'), findsNWidgets(2));
        await tap(find.text('Voices #listen'));
        expect(find.byTooltip('Filter by Date'), findsOneWidget);
        expect(find.byTooltip('Close preview'), findsOneWidget);
        await tap(find.byTooltip('Pin passage'));
        await tap(find.byTooltip('Favorite passage'));
        expect(find.byTooltip('Unpin passage'), findsOneWidget);
        await tap(find.byTooltip('Close preview'));
        await tap(find.text('Pinned'));
        expect(find.byTooltip('Passage actions'), findsOneWidget);
        await tap(find.text('Favorites'));
        expect(find.byTooltip('Passage actions'), findsOneWidget);
        await tap(find.text('All'));
        await tap(find.text('Discover'));
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.keyN);
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await drain();
        expect(find.text('Voices #listen'), findsOneWidget);
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.keyF);
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await drain();
        expect(
          t.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
          isTrue,
        );
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox.shrink());
        await drain();
        await t.runAsync(() async {
          await store.close();
          await dir.delete(recursive: true);
        });
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
