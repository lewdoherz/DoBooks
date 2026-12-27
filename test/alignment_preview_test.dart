import 'package:audiosubs_reader/alignment_page.dart';
import 'package:audiosubs_reader/alignment_review.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reader_audio_fixture.dart';
import 'server_fixtures.dart';

void main() {
  setUpReaderAudio();
  testWidgets(
    'review clips seek with a lead-in, stop after 12 seconds and release when leaving',
    (t) async {
      t.view.physicalSize = const Size(1220, 940);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final data = serverManifest();
      data['tracks'][0]['durationMs'] = 60000;
      final book = ReaderBook.fromJson(data, '');
      await t.pumpWidget(
        MaterialApp(
          home: AlignmentPage(
            AlignmentReview(book),
            paths: const ['sample.mp3'],
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Middle'));
      await t.pumpAndSettle();
      expect(events, isNull);
      await t.tap(find.text('Listen to sample'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(find.text('Stop'), findsOneWidget);
      expect(nativePosition, 28500);
      nativePosition = 40550;
      await t.pump(const Duration(milliseconds: 150));
      await t.pumpAndSettle();
      expect(find.text('Listen to sample'), findsOneWidget);
      await t.tap(find.text('Listen to sample'));
      await t.pump(const Duration(milliseconds: 150));
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(seconds: 15));
      expect(t.takeException(), isNull);
    },
  );
}
