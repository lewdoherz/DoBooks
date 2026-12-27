import 'dart:convert';
import 'dart:io';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/timing_draft.dart';
import 'package:audiosubs_reader/timing_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';
import 'reader_audio_fixture.dart';

ReaderBook fixture() {
  final b = serverManifest();
  b['blocks'] = [
    for (final (i, ch) in ['Intro', 'Sea', 'Sea', 'Intro'].indexed)
      {
        'id': 'b$i',
        'chapter': ch,
        'kind': 'p',
        'runs': [
          {'text': 'Hello world.'},
        ],
      },
  ];
  b['tracks'] = [
    for (final i in [0, 1, 2])
      {'title': 'Track $i', 'durationMs': 5000, 'path': 'part$i.wav'},
  ];
  b['cues'] = [
    for (final (block, t, ms) in [
      (0, 0, 400),
      (1, 1, 1000),
      (2, 2, 200),
      (3, 2, 3200),
    ])
      for (final i in [0, 1])
        {
          'blockId': 'b$block',
          'track': t,
          'startMs': ms + i * 800,
          'endMs': ms + i * 800 + 300,
          'start': i * 6,
          'end': i * 6 + 5,
        },
  ];
  return ReaderBook.fromJson(b, '/books/lan-book');
}

void main() {
  setUpReaderAudio();
  test('word, paragraph, chapter offsets, history and intact source', () {
    final d = TimingDraft(fixture());
    expect(d.original.map((v) => v.length), [2, 4, 2]);
    d.shift(1, 1, TimingScope.word, 100);
    d.shift(1, 1, TimingScope.paragraph, 40);
    d.shift(1, 1, TimingScope.chapter, -20);
    expect(d.cues(1).map((c) => c.startMs), [1020, 1920, 180, 980]);
    expect(d.original[1].map((c) => c.startMs), [1000, 1800, 200, 1000]);
    expect(d.count, 1);
    d.reset(1);
    expect(d.count, 0);
    d.undo();
    expect(d.merged[2].startMs, 1020);
    d.redo();
    expect(d.merged, d.book.cues);
    d.undo();
    d.shift(1, 0, TimingScope.word, -20);
    expect(d.canRedo, isFalse);
    expect(ChapterDiff(d.original[1], d.cues(1)).moved, 3);
  });

  test('adjust word boundaries independently without erasing a word', () {
    final d = TimingDraft(fixture());
    d.shift(0, 0, TimingScope.word, 50, edge: WordEdge.start);
    expect(d.cues(0).first.endMs, 700);
    d.shift(0, 0, TimingScope.word, -50, edge: WordEdge.end);
    expect(d.cues(0).first.startMs, 450);
    expect(d.cues(0).first.endMs, 650);
    expect(
      () => d.shift(0, 0, TimingScope.word, -200, edge: WordEdge.end),
      throwsFormatException,
    );
  });

  test('rejects overlap, crossing, negative times and overrun atomically', () {
    final d = TimingDraft(fixture());
    expect(() => d.shift(0, 0, TimingScope.word, 510), throwsFormatException);
    expect(
      () => d.shift(1, 0, TimingScope.chapter, -201),
      throwsFormatException,
    );
    expect(() => d.shift(2, 1, TimingScope.word, 800), throwsFormatException);
    expect(
      () => d.shift(1, 0, TimingScope.chapter, 2100),
      throwsFormatException,
    );
    expect(() => d.accept(1, [d.original[0].first]), throwsFormatException);
    expect(
      () => d.accept(1, d.original[1].reversed.toList()),
      throwsFormatException,
    );
    expect(d.canUndo, isFalse);
    expect(d.merged, d.book.cues);
  });

  test(
    'isolates chapter blocks and remaps worker times and track indexes',
    () async {
      final d = TimingDraft(fixture());
      expect(d.ranges(0), [(track: 0, start: 0, end: 5000)]);
      expect(d.ranges(2), [(track: 2, start: 1300, end: 5000)]);
      final proposal = await d.reprocess(
        1,
        {},
        (_, _) {},
        (_) {},
        runner: (m, _, _) async {
          expect(m['ranges'], [
            [0, 5000],
            [0, 3200],
          ]);
          expect((m['blocks'] as List).map((b) => b['id']), ['b1', 'b2']);
          expect((m['audio'] as List).length, 2);
          await File(m['output']).writeAsString(
            jsonEncode({
              'cues': [
                d.original[1][0].shift(100, recording: 0).encode(),
                d.original[1][3].shift(200, recording: 1).encode(),
              ],
            }),
          );
        },
      );
      expect(d.count, 0);
      expect(proposal.map((c) => c.track), [1, 2]);
      final diff = ChapterDiff(d.cues(1), proposal);
      expect(diff.removed, 2);
      expect(diff.moved, 2);
      d.accept(1, proposal);
      expect(d.merged, [...d.original.first, ...proposal, ...d.original.last]);
      final next = await d.reprocess(
        2,
        {},
        (_, _) {},
        (_) {},
        runner: (m, _, _) async {
          await File(m['output']).writeAsString(
            jsonEncode({
              'cues': [d.original[2][0].shift(-3000, recording: 0).encode()],
            }),
          );
        },
      );
      expect(next.single.startMs, 1500);
      expect(next.single.track, 2);
      expect(d.count, 1);
    },
  );

  test('failed or out-of-range worker leaves earlier edits alone', () async {
    final d = TimingDraft(fixture())..shift(0, 0, TimingScope.word, 50);
    for (final bad in [
      <BookCue>[],
      [d.original[1][0].shift(6000, recording: 0)],
      [d.original[0].first],
    ]) {
      await expectLater(
        d.reprocess(
          1,
          {},
          (_, _) {},
          (_) {},
          runner: (m, _, _) async {
            await File(m['output']).writeAsString(
              jsonEncode({'cues': bad.map((c) => c.encode()).toList()}),
            );
          },
        ),
        throwsFormatException,
      );
    }
    expect(d.count, 1);
    expect(d.cues(0).first.startMs, 450);
  });

  test('draft reload, content binding and a distinct installed copy without progress', () async {
    final temp = await Directory.systemTemp.createTemp('timing-test');
    addTearDown(() => temp.delete(recursive: true));
    final lib = BookLibrary(
      await Directory('${temp.path}/books').create(),
      freeSpaceProvider: () async => 1 << 32,
    );
    final original = await lib.importPackage((await serverPackage(temp)).path);
    final file = File(original.resolve('book.json'));
    final bytes = await file.readAsBytes();
    await lib.savePosition(original.id, const ReadingProgress(positionMs: 600));
    final draft = TimingDraft(original);
    await draft.open(lib);
    draft.shift(0, 0, TimingScope.word, 125);
    await draft.persist();
    final reopened = TimingDraft(original);
    await reopened.open(lib);
    expect(reopened.cues(0).first.startMs, 125);
    final newBook = await reopened.install(lib);
    expect(newBook.cues.first.startMs, 125);
    expect(newBook.id, isNot(original.id));
    expect(newBook.alignment['parent'], original.id);
    expect(newBook.alignment.containsKey('coverage'), isFalse);
    expect(await file.readAsBytes(), bytes);
    expect((await lib.savedPosition(original.id)).positionMs, 600);
    expect((await lib.savedPosition(newBook.id)).positionMs, 0);
    await file.writeAsBytes([...bytes, 32]);
    await expectLater(reopened.install(lib), throwsFormatException);
    final other = TimingDraft(await ReaderBook.load(original.directory));
    await other.open(lib);
    expect(other.count, 0);
    await file.writeAsBytes(bytes);
    await reopened.clearSaved();
    final cleared = TimingDraft(original);
    await cleared.open(lib);
    expect(cleared.count, 0);
  });
  for (final width in [320.0, 1200.0]) {
    testWidgets('compare, edit, listen and undo at $width', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(width, 850);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final d = TimingDraft(fixture());
      await t.pumpWidget(
        MaterialApp(
          home: TimingEditor(
            draft: d,
            shareWith: 'Home library',
            install: (_) async {},
            canRun: () => true,
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Correct timing'), findsOneWidget);
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await tap(find.text('Earlier'));
      expect(d.cues(0).first.startMs, 300);
      expect(find.text('1 shifted  ·  0 added  ·  0 removed'), findsOneWidget);
      await tap(find.byTooltip('Undo'));
      expect(d.count, 0);
      await tap(find.byTooltip('Redo'));
      expect(d.count, 1);
      await tap(find.byTooltip('Next chapter'));
      await tap(find.byTooltip('Next word'));
      await tap(find.text('Later'));
      expect(d.cues(1)[1].startMs, 1900);
      final button = find.text('Listen & compare');
      await t.ensureVisible(button);
      await t.pumpAndSettle();
      await t.tap(button);
      await t.pump(const Duration(milliseconds: 240));
      expect(find.text('Stop'), findsOneWidget);
      await t.tap(find.text('Stop'));
      await t.pumpAndSettle();
      await tap(find.text('Save copy'));
      final option = find.widgetWithText(
        CheckboxListTile,
        'Upload to Home library',
      );
      expect(t.widget<CheckboxListTile>(option).value, false);
      await tap(find.text('Upload to Home library'));
      expect(t.widget<CheckboxListTile>(option).value, true);
      await tap(find.text('Cancel'));
      expect(d.count, greaterThan(0));
      expect(t.takeException(), isNull);
    });
  }
}
