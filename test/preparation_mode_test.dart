import 'dart:io';

import 'package:audiosubs_reader/preparation.dart';
import 'package:audiosubs_reader/preparation_queue.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _CaptureQueue extends PreparationQueue {
  _CaptureQueue(super.library);
  PreparationInput? captured;
  @override
  Future<int> add(
    List<PreparationInput> inputs,
    Map<String, dynamic> options,
  ) async {
    captured = inputs.single;
    return 1;
  }
}

void main() {
  testWidgets(
    'send a file pair to the background queue and return to the shelf',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1280, 1600);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final root = (await t.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('pair-test-');
        for (final name in ['sample.epub', 'two.mp3', 'one.mp3']) {
          await File('${dir.path}/$name').writeAsString('test');
        }
        return dir;
      }))!;
      addTearDown(() => root.delete(recursive: true));
      final queue = _CaptureQueue(root);
      addTearDown(queue.dispose);
      Object? result;
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await Navigator.push<Object>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => PreparationScreen(
                      backgroundQueue: queue,
                      ebook: '${root.path}/sample.epub',
                      recordings: [
                        '${root.path}/two.mp3',
                        '${root.path}/one.mp3',
                      ],
                    ),
                  ),
                );
              },
              child: const Text('Start pair'),
            ),
          ),
        ),
      );
      await t.tap(find.text('Start pair'));
      await t.pumpAndSettle();
      await t.tap(find.text('Fast'));
      await t.pumpAndSettle();
      await t.tap(find.text('Prepare in background'));
      await t.pumpAndSettle();
      expect(result, 1);
      expect(find.text('Start pair'), findsOneWidget);
      expect(queue.captured!.recordings.first, endsWith('two.mp3'));
      expect(queue.captured!.recordings.last, endsWith('one.mp3'));
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('long recording lists collapse and preserve order on edits', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 1600);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final queue = PreparationQueue(Directory.systemTemp);
    addTearDown(queue.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: PreparationScreen(
          ebook: 'example.epub',
          recordings: List.generate(117, (i) => 'Part ${i + 1}.m4b'),
          backgroundQueue: queue,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('117 recordings in playback order'), findsOneWidget);
    expect(find.byTooltip('Move earlier'), findsNothing);
    expect(find.text('Prepare in background'), findsOneWidget);
    expect(find.text('Create reading book'), findsOneWidget);
    await tester.tap(find.text('117 recordings in playback order'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Move earlier').evaluate().length, lessThan(20));
    await tester.tap(find.byTooltip('Move earlier').at(1));
    await tester.pumpAndSettle();
    expect(find.textContaining('Part 2.m4b → Part 117.m4b'), findsOneWidget);
    await tester.tap(find.byTooltip('Remove audio').first);
    await tester.pumpAndSettle();
    expect(find.text('116 recordings in playback order'), findsOneWidget);
    expect(find.textContaining('Part 1.m4b → Part 117.m4b'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('Precision stays the default and Hybrid keeps model controls', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: PreparationScreen()));
    await tester.pumpAndSettle();
    final modes = find.byType(SegmentedButton<String>);
    Set<String> selected() =>
        tester.widget<SegmentedButton<String>>(modes).selected;

    expect(selected(), {'precision'});
    expect(find.textContaining('Speech model'), findsOneWidget);
    await tester.tap(find.text('Fast'));
    await tester.pumpAndSettle();
    expect(selected(), {'fast'});
    expect(find.textContaining('Speech model'), findsNothing);
    await tester.tap(find.text('Hybrid'));
    await tester.pumpAndSettle();
    expect(selected(), {'hybrid'});
    expect(find.textContaining('Existing timings stay fixed'), findsOneWidget);
    expect(find.textContaining('Speech model'), findsOneWidget);
    await tester.tap(find.text('Precision'));
    await tester.pumpAndSettle();
    expect(selected(), {'precision'});
    expect(find.textContaining('Existing timings stay fixed'), findsNothing);
  });
}
