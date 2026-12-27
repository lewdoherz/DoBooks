import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/book_details.dart';
import 'package:audiosubs_reader/cover_import.dart';
import 'package:audiosubs_reader/detail_editor.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

class _Books extends BookLibrary {
  _Books(super.root);
  @override
  Future<List<ReaderBook>> books() async => [
    for (final name in ['Amber', 'Birch', 'Cyprus'])
      ReaderBook.fromJson(
        serverManifest(id: name, title: name)..['blocks'].removeLast(),
        root.path,
      ),
  ];
  @override
  Future<String?> mostRecent(List<ReaderBook> books) async => 'Amber';
  @override
  Future<ReadingProgress> progress(ReaderBook book) async =>
      const ReadingProgress(positionMs: 600);
}

void main() {
  testWidgets('Custom art is decoded, resized and saved as a portable PNG', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final canvas = ui.PictureRecorder();
      ui.Canvas(canvas).drawPaint(ui.Paint()..color = const Color(0xffaa5522));
      final pic = canvas.endRecording();
      final image = await pic.toImage(900, 1800);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      pic.dispose();
      final bytes = await prepareCover(Stream.value(png!.buffer.asUint8List()));
      final cover = BookDetails.parse(
        jsonDecode(jsonEncode(BookDetails(cover: bytes))),
      ).cover!;
      final art = await ui.instantiateImageCodec(cover);
      final frame = await art.getNextFrame();
      expect(frame.image.width, 360);
      expect(frame.image.height, 720);
      frame.image.dispose();
      art.dispose();
      await expectLater(
        prepareCover(Stream.value([1, 2, 3])),
        throwsA(anything),
      );
    });
  });

  testWidgets(
    'Edit, favorite, filter, rename and remove a collection on a small phone and desk',
    (tester) async {
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('shelf-edit-'),
      ))!;
      final library = _Books(
        (await tester.runAsync(
          () => Directory('${root.path}/books').create(),
        ))!,
      );
      final look = (await tester.runAsync(() async {
        await File('${library.root.path}/book.json').writeAsString('{}');
        return AppearanceController.load(File('${root.path}/look.json'));
      }))!;
      addTearDown(look.dispose);
      addTearDown(() => root.delete(recursive: true));
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      tester.view.physicalSize = const Size(320, 700);
      await tester.pumpWidget(
        MaterialApp(
          home: LibraryScreen(library: library, appearance: look),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder.first);
        // Let both the horizontal group row and the shelf finish scrolling
        // after the layout switches from Bookshelf to Reading desk.
        await tester.pumpAndSettle();
        expect(finder.first.hitTestable(), findsOneWidget);
        await tester.tap(finder.first);
        await tester.pumpAndSettle();
      }

      Future<void> saved() async {
        // The editor closes before the atomic library write finishes. Wait
        // for the shelf to re-enable editing, including on a busy build host.
        final editable = find.byWidgetPredicate((widget) =>
            widget is IconButton &&
            widget.tooltip == 'Edit book details' &&
            widget.onPressed != null);
        for (var i = 0; i < 200 && editable.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 6)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pumpAndSettle();
        expect(editable, findsWidgets);
      }

      await tap(find.byTooltip('Edit book details'));
      final fields = find.descendant(
        of: find.byType(BookEditor),
        matching: find.byType(TextField),
      );
      Future<void> write(int index, String value) async {
        await tester.ensureVisible(fields.at(index));
        await tester.enterText(fields.at(index), value);
        await tester.pumpAndSettle();
      }

      await write(0, 'Cedar');
      await write(2, 'Jean');
      await write(3, 'Forest');
      await write(4, '-3');
      await tap(find.text('Save changes'));
      expect(find.text('0 to 99999'), findsOneWidget);
      await write(4, '2.5');
      await write(5, 'Night');
      await tap(find.text('Save changes'));
      await saved();
      expect(find.text('Cedar'), findsOneWidget);
      expect(find.text('Read by Jean'), findsOneWidget);
      await tap(find.byTooltip('Add to favorites'));
      await saved();
      await tester.drag(
        find.byType(CustomScrollView).first,
        const Offset(0, 550),
      );
      await tester.pumpAndSettle();
      await tap(find.byTooltip('Favorites'));
      expect(find.text('Birch'), findsNothing);
      await tap(find.text('Series'));
      await tap(find.text('Forest'));
      expect(find.text('Reading order'), findsOneWidget);
      await tap(find.text('Show on shelf'));
      expect(find.text('Forest · #2.5'), findsOneWidget);
      await tap(find.text('Collections'));
      await tap(find.byTooltip('Edit collection'));
      final name = find.descendant(
        of: find.byType(CollectionEditor),
        matching: find.byType(TextField),
      );
      await tester.enterText(name, 'Evening');
      await tap(find.text('Birch'));
      await tap(find.text('Save'));
      await saved();
      tester.view.physicalSize = const Size(1050, 850);
      await tester.pumpAndSettle();
      expect(find.text('Evening'), findsWidgets);
      expect(find.text('Birch'), findsWidgets);
      expect(find.text('Cyprus'), findsNothing);
      await tap(find.text('Collections'));
      await tap(find.byTooltip('Edit collection'));
      await tap(find.byTooltip('Remove collection'));
      await tap(find.text('Remove'));
      await saved();
      expect(find.text('Evening'), findsNothing);
      expect(find.text('Cedar'), findsWidgets);
      expect(find.text('Cyprus'), findsWidgets);
      await tap(find.byTooltip('Edit book details'));
      await write(0, 'Discarded');
      await tap(find.text('Cancel'));
      expect(find.text('Discarded'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
