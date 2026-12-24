import 'dart:io';

import 'package:audiosubs_reader/server/library_server.dart';
import 'package:audiosubs_reader/server_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void _desktopViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1100, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets(
    'server controls default to loopback, explicit start and unchecked LAN consent',
    (tester) async {
      _desktopViewport(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: DesktopServerScreen(
            configurationDirectory: Directory(
              '${Directory.systemTemp.path}/unused-server-screen-config',
            ),
          ),
        ),
      );
      final fields = tester
          .widgetList<TextField>(find.byType(TextField))
          .toList();
      expect(
        fields.any((field) => field.controller?.text == '127.0.0.1'),
        isTrue,
      );
      expect(fields.any((field) => field.controller?.text == '8765'), isTrue);
      expect(
        fields.any((field) => field.controller?.text == 'DoBooks library'),
        isTrue,
      );
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isFalse,
      );
      expect(DesktopServerHost.instance.server, isNull);
      final start = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('Start server'),
          matching: find.byWidgetPredicate((widget) => widget is FilledButton),
        ),
      );
      final stop = tester.widget<OutlinedButton>(
        find.ancestor(
          of: find.text('Stop server'),
          matching: find.byWidgetPredicate(
            (widget) => widget is OutlinedButton,
          ),
        ),
      );
      expect(start.onPressed, isNotNull);
      expect(stop.onPressed, isNull);
      await tester.ensureVisible(find.text('Use TLS (HTTPS)'));
      await tester.tap(find.text('Use TLS (HTTPS)'));
      await tester.pump();
      expect(find.text('Certificate chain PEM file'), findsOneWidget);
      expect(find.text('Private key PEM file'), findsOneWidget);
      expect(find.byType(CheckboxListTile), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'leaving server screen preserves active clients; explicit host Stop releases listener',
    (tester) async {
      final host = DesktopServerHost.instance;
      _desktopViewport(tester);
      final temporary = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('server-host-test-'),
      ))!;
      final source = (await tester.runAsync(
        () => Directory('${temporary.path}/books').create(),
      ))!;
      final configuration = Directory('${temporary.path}/config');
      final client = (await tester.runAsync(() async => serverTestClient()))!;
      try {
        await tester.runAsync(() => serverPackage(source));
        await tester.runAsync(
          () => host.start(
            LibraryServerOptions(
              libraryDirectory: source,
              configurationDirectory: configuration,
              port: 0,
            ),
          ),
        );
        final server = host.server!;
        final pair = (await tester.runAsync(
          () => wire(
            client,
            server.port,
            '/v1/pair',
            method: 'POST',
            body: {
              'code': server.generatePairingCode().code,
              'deviceName': 'Persistent screen client',
            },
          ),
        ))!;
        final token = pair.json['token'] as String;
        await tester.pumpWidget(
          MaterialApp(
            home: DesktopServerScreen(configurationDirectory: configuration),
          ),
        );
        expect(
          find.textContaining('Running: http://127.0.0.1:'),
          findsOneWidget,
        );
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: Text('Reading a book'))),
        );
        final catalog = (await tester.runAsync(
          () => wire(client, server.port, '/v1/books', token: token),
        ))!;
        expect(catalog.status, 200);
        expect(catalog.json['books'], hasLength(1));
        expect(identical(host.server, server), isTrue);
        await tester.pumpWidget(
          MaterialApp(
            home: DesktopServerScreen(configurationDirectory: configuration),
          ),
        );
        expect(find.textContaining('Paired clients: 1.'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(host.stop);
        expect(host.server, isNull);
        expect(server.isRunning, isFalse);
      } finally {
        await tester.pumpWidget(const SizedBox());
        client.close(force: true);
        await tester.runAsync(host.stop);
        await tester.runAsync(() => temporary.delete(recursive: true));
      }
    },
  );
}
