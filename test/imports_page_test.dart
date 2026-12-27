import 'dart:io';

import 'package:audiosubs_reader/import_planner.dart';
import 'package:audiosubs_reader/import_queue.dart';
import 'package:audiosubs_reader/imports_page.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Exercise layout and grouping without a file system or background timer.
class _Fixture extends ImportQueue {
  _Fixture() : super(BookLibrary(Directory.systemTemp));
  void refresh() => notifyListeners();
}

void main() {
  for (final width in [320.0, 760.0, 1240.0]) {
    testWidgets('review, split and combine on a $width wide screen', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 850);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final q = _Fixture();
      addTearDown(q.dispose);
      const f = [
        ImportFile('story.epub', 1, 1),
        ImportFile('Track 02.mp3', 1, 1),
        ImportFile('Track 11.mp3', 1, 1),
      ];
      q.jobs.add(
        ImportJob(
          const ImportGroup(f, 'One story', review: 'Check the proposed pair.'),
          ImportStatus.review,
        ),
      );
      await tester.pumpWidget(MaterialApp(home: ImportsPage(q)));
      await tester.pumpAndSettle();
      Future<void> tap(Finder finder) async {
        if (finder.evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            finder,
            220,
            scrollable: find.byType(Scrollable).first,
          );
        }
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Keep separate'));
      q.refresh();
      await tester.pumpAndSettle();
      expect(q.jobs, hasLength(2));
      await tap(find.text('Split'));
      q.refresh();
      await tester.pumpAndSettle();
      expect(q.jobs, hasLength(3));
      await tap(find.text('Select').first);
      await tap(find.text('Select').last);
      await tap(find.text('Combine (2)'));
      await tap(find.text('Combine tracks'));
      expect(q.jobs, hasLength(2));
      expect(tester.takeException(), isNull);
    });
  }
}
