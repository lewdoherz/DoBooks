import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audiosubs_reader/alignment_page.dart';
import 'package:audiosubs_reader/alignment_review.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/import_planner.dart';
import 'package:audiosubs_reader/import_queue.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/preparation_queue.dart';
import 'package:audiosubs_reader/synchronization_workspace.dart';
import 'package:audiosubs_reader/unified_shelf.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'server_fixtures.dart';

void main() {
  late Directory root;
  late BookLibrary library;
  late PreparationInput a, b;
  const options = {'engine': 'precision', 'language': 'en'};
  setUp(() async {
    root = await Directory.systemTemp.createTemp('jobs-');
    library = BookLibrary(
      await Directory(p.join(root.path, 'books')).create(),
      freeSpaceProvider: () async => 1 << 34,
    );
    Future<PreparationInput> input(String name) async {
      final files = <ImportFile>[];
      for (final ext in ['epub', 'mp3']) {
        final f = await File(p.join(root.path, '$name.$ext'))
            .writeAsString('fixture');
        files.add(ImportFile.stat(f.path));
      }
      return PreparationInput(name, files);
    }

    a = await input('Apple');
    b = await input('Pear');
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });
  Future<void> complete(Map<String, dynamic> request) async {
    final f = File(request['output']);
    await serverPackage(
      f.parent,
      filename: p.basename(f.path),
      title: p.basename(request['ebook']),
    );
  }

  Future<void> settle(PreparationQueue q) async {
    for (var i = 0; i < 500; i++) {
      if (q.active == null && (q.paused || q.jobs.every((j) => !j.active))) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await q.flush();
    expect(q.active, isNull);
  }

  test('serial batch de-duplicates, pauses after current and persists review without importing', () async {
    final started = Completer<void>(), finish = Completer<void>();
    final q = PreparationQueue(
      library.root,
      runner: (request, progress, register) async {
        progress('Matching words', .26);
        started.complete();
        await finish.future;
        await complete(request);
      },
    );
    expect(await q.add([a, a, b], options), 2);
    await started.future;
    expect(q.active!.fraction, .26);
    await q.setPaused(true);
    finish.complete();
    await settle(q);
    expect(q.jobs.first.state, PreparationState.review);
    expect(q.jobs.last.state, PreparationState.waiting);
    expect(await library.books(), isEmpty);
    q.dispose();
    final next = PreparationQueue(
      library.root,
      runner: (request, _, _) => complete(request),
    );
    addTearDown(next.dispose);
    await next.load();
    expect(next.paused, isTrue);
    expect((await next.review(next.jobs.first)).book.title, 'Apple.epub');
    await next.setPaused(false);
    await settle(next);
    expect(next.count(PreparationState.review), 2);
    final job = next.jobs.first;
    await next.verify(job);
    final file = next.output(job);
    await file.writeAsString('changed');
    await expectLater(next.verify(job), throwsFormatException);
    await next.remove(job);
    expect(await file.exists(), isFalse);
    expect(a.current, isTrue);
  });

  test(
    'cancelling one process, retrying and rejecting changed files',
    () async {
      final ready = Completer<void>(), fail = Completer<void>();
      var runs = 0;
      final q = PreparationQueue(
        library.root,
        runner: (request, progress, register) async {
          if (++runs == 1) {
            register(fail.complete);
            ready.complete();
            await fail.future;
            throw const FormatException('Killed');
          }
          await complete(request);
        },
      );
      addTearDown(q.dispose);
      await q.add([a, b], options);
      await ready.future;
      await q.cancel(q.jobs.first);
      await settle(q);
      expect(q.jobs.first.state, PreparationState.cancelled);
      expect(q.jobs.last.state, PreparationState.review);
      await File(a.files.last.path).writeAsString('wrong audio');
      await q.retry(q.jobs.first);
      await settle(q);
      expect(q.jobs.first.message, contains('changed'));
      expect(q.jobs.first.state, PreparationState.failed);
      expect(runs, 2);
    },
  );

  test(
    'failed jobs allow later books to run and retry with a fresh output',
    () async {
      var attempts = 0;
      final q = PreparationQueue(
        library.root,
        runner: (request, _, _) async {
          if (attempts++ == 0) throw const FormatException('Missing model');
          await complete(request);
        },
      );
      addTearDown(q.dispose);
      await q.add([a, b], options);
      await settle(q);
      expect(q.jobs.first.message, 'Missing model');
      expect(q.jobs.last.state, PreparationState.review);
      await q.retry(q.jobs.first);
      await settle(q);
      expect(q.jobs.first.attempt, 2);
      expect(q.count(PreparationState.review), 2);
    },
  );

  test('interrupted jobs require retry, damaged state is preserved', () async {
    final q = PreparationQueue(library.root);
    await q.home.create();
    final file = File(p.join(q.home.path, 'jobs.json'));
    final job = PreparationJob(a, options)..state = PreparationState.running;
    await file.writeAsString(
      jsonEncode({
        'jobs': [job, PreparationJob(b, options)],
      }),
    );
    await q.load();
    expect(q.jobs.first.state, PreparationState.failed);
    expect(q.jobs.first.message, contains('Interrupted'));
    expect(q.paused, isTrue);
    q.dispose();
    await file.writeAsString('corrupt');
    final other = PreparationQueue(library.root);
    addTearDown(other.dispose);
    await other.load();
    expect(other.storageError, isNotNull);
    await expectLater(other.add([b], options), throwsFormatException);
    expect(await file.readAsString(), 'corrupt');
  });

  AlignmentReview report() {
    final data = serverManifest();
    data['tracks'] = [
      {'path': 'audio/1.wav', 'title': 'One', 'durationMs': 60000},
      {'path': 'audio/2.wav', 'title': 'Two', 'durationMs': 22000},
    ];
    final first = (data['cues'] as List).first;
    data['cues'] = [
      {...first, 'startMs': 15000, 'endMs': 21000},
      {...first, 'startMs': 16000, 'endMs': 18000},
      {...first, 'startMs': 30000, 'endMs': 31000},
    ];
    data['alignment'] = {
      'matchedWords': 3,
      'recognizedWords': 4,
      'warnings': ['Check this book'],
    };
    return AlignmentReview(
      ReaderBook.fromJson(jsonDecode(jsonEncode(data)), root.path),
    );
  }

  test(
    'leading, trailing, empty and overlapping cues yield honest evidence',
    () {
      final r = report();
      expect(r.tracks.first.gaps.map((g) => g.length), [29000, 15000]);
      expect(r.tracks.last.gaps.single.length, 22000);
      expect(r.flagged, 2);
      expect(r.tracks.first.near(29999), 1);
      expect(r.tracks.last.near(1000), -1);
      expect(r.metric, '3 of 4 recognized words matched');
      r.book.alignment['mappedAudioFraction'] = .8;
      expect(r.metric, '80.0% of audio mapped');
    },
  );

  test('batch picker includes only valid import pairs', () {
    final imports = ImportQueue(library);
    addTearDown(imports.dispose);
    imports.jobs.addAll([
      ImportJob(ImportGroup(a.files, a.title), ImportStatus.review),
      ImportJob(ImportGroup(b.files, b.title), ImportStatus.done),
      ImportJob(ImportGroup([b.files.last], b.title), ImportStatus.waiting),
    ]);
    expect(
      BatchChoice.collect(UnifiedShelf(library), imports).single.title,
      'Apple',
    );
  });

  for (final w in [320.0, 1150.0]) {
    testWidgets(
      'alignment inspector at $w without playback or progress writes',
      (t) async {
        t.view.physicalSize = Size(w, 900);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        var saved = false;
        await t.pumpWidget(
          MaterialApp(
            home: AlignmentPage(
              report(),
              paths: const ['a', 'b'],
              canPlay: false,
              approve: () async {
                saved = true;
              },
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(find.text('Alignment review'), findsOneWidget);
        await Scrollable.ensureVisible(
          t.element(find.text('Middle')),
          alignment: .45,
        );
        await t.pumpAndSettle();
        await t.tap(find.text('Middle'));
        await t.pumpAndSettle();
        expect(find.text('00:30'), findsOneWidget);
        expect(saved, isFalse);
        expect(t.takeException(), isNull);
      },
    );
    testWidgets('workspace controls and review filter at $w', (t) async {
      t.view.physicalSize = Size(w, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final q = PreparationQueue(library.root);
      final imports = ImportQueue(library);
      addTearDown(q.dispose);
      addTearDown(imports.dispose);
      q.jobs.add(PreparationJob(a, options)..state = PreparationState.review);
      await t.pumpWidget(
        MaterialApp(
          home: SynchronizationWorkspace(
            queue: q,
            shelf: UnifiedShelf(library),
            imports: imports,
            refresh: () async {},
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Choose pairs'), findsOneWidget);
      await t.scrollUntilVisible(
        find.text('To review · 1'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await t.ensureVisible(find.text('To review · 1'));
      await t.tap(find.text('To review · 1'));
      await t.pumpAndSettle();
      await t.scrollUntilVisible(
        find.text('Review alignment'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Review alignment'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
}
