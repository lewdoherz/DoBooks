import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/branding.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the Windows storage key and Android update IDs stay compatible', () {
    final resources = File('windows/runner/Runner.rc').readAsStringSync();
    // path_provider_windows builds the profile path from these two fields.
    expect(resources, contains('"CompanyName", "com.audiosubs"'));
    expect(resources, contains('"ProductName", "AudioSubs Reader"'));
    expect(resources, contains('"FileDescription", "$appName"'));
    final android = File('android/app/build.gradle.kts').readAsStringSync();
    expect(
      android,
      contains('applicationId = "com.audiosubs.audiosubs_reader"'),
    );
    expect(android, contains('applicationIdSuffix = ".preview"'));
    expect(android, contains('"$appName Preview" else "$appName"'));
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('version: $appVersion+'),
    );
  });

  testWidgets('a fresh shelf and the app title show DoBooks', (tester) async {
    final root = Directory.systemTemp.createTempSync('dobooks-shelf-');
    addTearDown(() => root.deleteSync(recursive: true));
    final appearance = await tester.runAsync(
      () => AppearanceController.load(File('${root.path}/appearance.json')),
    );
    final books = Directory('${root.path}/books')..createSync();
    await tester.pumpWidget(
      ReaderApp(library: BookLibrary(books), appearance: appearance!),
    );
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).title,
      'DoBooks',
    );
    expect(find.text('DoBooks'), findsOneWidget);
  });
}
