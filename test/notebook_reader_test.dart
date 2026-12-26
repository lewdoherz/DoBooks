import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/book_search.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/notebook.dart';
import 'package:audiosubs_reader/notebook_page.dart';
import 'package:audiosubs_reader/passage_store.dart';
import 'package:audiosubs_reader/reader.dart';
import 'package:audiosubs_reader/reading_plan.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chapter_fixtures.dart';
import 'reader_audio_fixture.dart';

void main() {
  setUpReaderAudio();
  testWidgets(
    'Discover previews without opening a book. Read here saves text only and Listen can return.',
    (t) async {
      final dir = (await t.runAsync(
        () => Directory.systemTemp.createTemp('ebook-'),
      ))!;
      final book = chaptersFixture(directory: dir.path);
      final lib = BookLibrary(Directory('${dir.path}/books'));
      final setup = (await t.runAsync(() async {
        await File('${dir.path}/book.json').writeAsString('{}');
        final look = await AppearanceController.load(File('${dir.path}/pref'));
        final store = await PassageStore.open(lib, book, null);
        await store.save(store.page(3, 7)!.withNote('#river'), ebook: true);
        return (look, store);
      }))!;
      final (look, store) = setup;
      final written = <TextPlace>[], audio = <ReadingProgress>[];
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 844);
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
        await tap(find.text('#river'));
        expect(find.text('Read here'), findsOneWidget);
        expect(find.text('Listen'), findsNothing);
        await tap(find.byTooltip('Close preview'));
        await tap(find.text('Discover'));
        await t.enterText(find.byType(TextField), 'page 4');
        await drain();
        expect(find.byTooltip('Listen to match'), findsOneWidget);
        await tap(find.text(book.title));
        expect(find.text('Read here'), findsOneWidget);
        expect(find.text('Listen'), findsOneWidget);
        await tap(find.byTooltip('Close preview'));
        expect(find.text(book.title), findsOneWidget);
        expect(store.entries.length, 1);
        Future<void> open(LibraryJump j) async {
          await t.pumpWidget(
            MaterialApp(
              key: UniqueKey(),
              home: ReaderScreen(
                book: book,
                appearance: look,
                initialMode: j.play ? ReaderMode.combined : ReaderMode.read,
                initialJump: j,
                initialTextPlace: const TextPlace(2, 1),
                passages: store,
                progress: const ReadingProgress(positionMs: 3000),
                onProgress: (p) async {
                  audio.add(p);
                },
                onTextPlace: (p) async {
                  written.add(p);
                },
              ),
            ),
          );
          await drain();
        }

        await open(const LibraryJump(BookHit(3, 7, 3, 10)));
        expect(written.last.block, 3);
        expect(written.last.offset, 7);
        expect(audio, isEmpty);
        await tap(find.byTooltip('Bookmark this page'));
        expect(find.text('Saved passages'), findsOneWidget);
        expect(store.entries.length, 1);
        final before = written.length;
        await open(const LibraryJump(BookHit(4, 0, 4, 6), play: true));
        expect(nativePosition, 1000);
        expect(find.text('Return · 0:03'), findsOneWidget);
        expect(
          audio.every((p) => p.track == 0 && p.positionMs == 3000),
          isTrue,
        );
        await tap(find.text('Return · 0:03'));
        expect(nativePosition, 3000);
        expect(written.length, before);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox.shrink());
        await drain();
        await t.runAsync(() async {
          await store.close();
          await dir.delete(recursive: true);
        });
        look.dispose();
      }
    },
  );
}
