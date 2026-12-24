import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/remote_input.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/remote_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _RealHttp extends HttpOverrides {}

class _Harness {
  _Harness(this.directory, this.library, this.appearance, this.server);
  final Directory directory;
  final BookLibrary library;
  final AppearanceController appearance;
  final HttpServer server;
  bool failCatalog = false, failDownload = false;
  int catalogRequests = 0, packageRequests = 0, pairs = 0;
  final packageStarted = Completer<void>();
  final releasePackage = Completer<void>();
  String? pairedCode;
  final opened = <ReaderBook>[];

  String get origin => 'http://127.0.0.1:${server.port}';
  RemoteServerConfig get config => RemoteServerConfig(
    id: 'connection',
    name: 'Study',
    baseUrl: origin,
    token: '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
    serverId: 'ui-server',
    allowHttp: true,
  );
  Map<String, Object> get entry => {
    'id': 'ui-book',
    'title': 'Remote book',
    'author': 'Public domain',
    'revision': List.filled(64, 'a').join(),
    'sha256': List.filled(64, 'a').join(),
    'packageBytes': 65536,
    'expandedBytes': 65536,
  };

  Future<void> serve(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (path == '/v1/info') {
        request.response.write(
          jsonEncode({'protocol': 1, 'serverId': 'ui-server', 'name': 'Study'}),
        );
      } else if (path == '/v1/pair') {
        final body = jsonDecode(
          await utf8.decoder.bind(request).join(),
        ) as Map<String, dynamic>;
        pairedCode = body['code'] as String;
        pairs++;
        request.response.write(
          jsonEncode({'token': config.token, 'serverId': config.serverId}),
        );
      } else if (path == '/v1/books') {
        catalogRequests++;
        if (failCatalog) {
          request.response.statusCode = HttpStatus.serviceUnavailable;
        } else {
          request.response.write(
            jsonEncode({
              'books': [entry],
              'warnings': <String>[],
            }),
          );
        }
      } else if (path.endsWith('/package')) {
        packageRequests++;
        if (failDownload) {
          request.response.statusCode = HttpStatus.serviceUnavailable;
        } else {
          request.response.contentLength = 65536;
          request.response.headers.set(
            HttpHeaders.etagHeader,
            '"${entry['revision']}"',
          );
          request.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          if (request.method != 'HEAD') {
            request.response.add(List.filled(1024, 1));
            await request.response.flush();
            if (!packageStarted.isCompleted) packageStarted.complete();
            await releasePackage.future;
          }
        }
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    } catch (_) {
      // A cancellation deliberately disconnects a partially sent response.
    }
  }

  Future<void> seed() async {
    final remote = await RemoteLibrary.open(library);
    try {
      await remote.saveServer(config);
      await remote.refresh(config);
    } finally {
      await remote.close();
    }
  }

  Future<ReaderBook> localCopy() async {
    final book = await Directory('${library.root.path}/ui-book').create();
    await Directory('${book.path}/audio').create();
    await File('${book.path}/audio/one.wav').writeAsBytes([1, 2, 3]);
    await File('${book.path}/book.json').writeAsString(
      jsonEncode({
        'schemaVersion': 1,
        'id': 'ui-book',
        'title': 'Local book',
        'author': 'Public domain',
        'blocks': [
          {
            'id': 'p1',
            'chapter': 'One',
            'kind': 'p',
            'runs': [
              {'text': 'Hello.'},
            ],
          },
        ],
        'tracks': [
          {'path': 'audio/one.wav', 'title': 'One', 'durationMs': 1000},
        ],
        'cues': [
          {
            'track': 0,
            'startMs': 0,
            'endMs': 500,
            'blockId': 'p1',
            'start': 0,
            'end': 5,
          },
        ],
        'alignment': <String, Object>{},
      }),
    );
    return ReaderBook.load(book.path);
  }

  Future<void> show(WidgetTester tester, {bool direct = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: appearance.value.theme(Brightness.dark),
        home: RemoteLibrariesScreen(
          openSavedLibrary: direct,
          library: library,
          appearance: appearance,
          onRead: (book) async => opened.add(book),
        ),
      ),
    );
    if (direct) {
      return _until(
        tester,
        () => find
            .byKey(const ValueKey('remote-book-ui-book'))
            .evaluate()
            .isNotEmpty,
      );
    }
    await _until(
      tester,
      () =>
          find.text('Manual setup').evaluate().isNotEmpty &&
          tester
                  .widget<OutlinedButton>(
                    find
                        .ancestor(
                          of: find.text('Manual setup'),
                          matching: find.byWidgetPredicate(
                            (widget) => widget is OutlinedButton,
                          ),
                        )
                        .first,
                  )
                  .onPressed !=
              null,
    );
  }
}

Future<void> _withHarness(
  WidgetTester tester,
  Future<void> Function(_Harness) body,
) async {
  await HttpOverrides.runWithHttpOverrides(() async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    final harness = (await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('remote-screen-');
      final root = await Directory('${directory.path}/books').create();
      final library = BookLibrary(
        root,
        freeSpaceProvider: () async => 1024 * 1024 * 1024,
      );
      final appearance = await AppearanceController.load(
        File('${directory.path}/appearance.json'),
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final result = _Harness(directory, library, appearance, server);
      server.listen((request) {
        unawaited(result.serve(request));
      });
      return result;
    }))!;
    try {
      await body(harness);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.runAsync(() async {
        if (!harness.releasePackage.isCompleted) {
          harness.releasePackage.complete();
        }
        await harness.server.close(force: true);
        await harness.appearance.flush();
        harness.appearance.dispose();
        // Give the screen's owned async close a chance to remove staging files.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await harness.directory.delete(recursive: true);
      });
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    }
  }, _RealHttp());
}

Future<void> _until(WidgetTester tester, bool Function() predicate) async {
  for (var i = 0; i < 100; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (predicate()) return;
  }
  fail('The remote UI did not reach the expected state.');
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  for (var i = 0; i < 3; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _bookDialog(WidgetTester tester) async {
  await _tap(tester, find.byKey(const ValueKey('book-options-ui-book')));
  await _until(tester, () => find.byType(AlertDialog).evaluate().isNotEmpty);
}

bool _hasFocus(Finder finder) {
  final target = finder.evaluate().single;
  if (identical(FocusManager.instance.primaryFocus?.context, target)) {
    return true;
  }
  var found = false;
  FocusManager.instance.primaryFocus?.context?.visitAncestorElements((element) {
    if (element == target) found = true;
    return !found;
  });
  return found;
}

// Walk real directional focus, not requestFocus/taps or a synthetic text input.
Future<void> _dpadTo(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 35 && !_hasFocus(finder); i++) {
    final focusContext = FocusManager.instance.primaryFocus!.context!;
    final render = focusContext.findRenderObject()! as RenderBox;
    final current = render.localToGlobal(render.size.center(Offset.zero));
    final delta = tester.getCenter(finder) - current;
    final horizontal = delta.dx.abs() > delta.dy.abs();
    final key = horizontal
        ? (delta.dx > 0
              ? LogicalKeyboardKey.arrowRight
              : LogicalKeyboardKey.arrowLeft)
        : (delta.dy > 0
              ? LogicalKeyboardKey.arrowDown
              : LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }
  expect(
    _hasFocus(finder),
    isTrue,
    reason: 'D-pad must reach this visible action',
  );
}

Future<void> _select(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.select);
  await tester.pumpAndSettle();
}

void main() {
  test('Invite accepts a single origin and a six digit code', () {
    final invite = LibraryInvite.parse(' books.example.com:8443 001234 ');
    expect(invite.origin.toString(), 'https://books.example.com:8443');
    expect(invite.code, '001234');
    for (final address in [
      'http://host',
      'host?key=12',
      'host/path',
      'host#value',
      'user@host',
      'host%20',
      'host..name',
    ]) {
      expect(
        () => LibraryInvite.parse('$address 123456'),
        throwsA(isA<RemoteLibraryException>()),
      );
    }
    expect(
      () => LibraryInvite.parse('host 1234'),
      throwsA(isA<RemoteLibraryException>()),
    );
  });
  testWidgets(
    'One saved library opens its cached shelf and reads a local copy on tap',
    (tester) async {
      await _withHarness(tester, (harness) async {
        await tester.runAsync(() async {
          await harness.seed();
          await harness.localCopy();
        });
        harness.failCatalog = true;
        await harness.show(tester, direct: true);
        await _until(tester, () => find.text('Retry').evaluate().isNotEmpty);
        expect(find.text('Manual setup'), findsNothing);
        await _tap(tester, find.byKey(const ValueKey('remote-book-ui-book')));
        await _until(tester, () => harness.opened.isNotEmpty);
        expect(harness.opened.single.id, 'ui-book');
        expect(harness.pairs, 0);
        expect(harness.packageRequests, 0);
        expect(find.byType(AlertDialog), findsNothing);
      });
    },
  );
  testWidgets(
    'D-pad address and six-digit editors work without any IME input',
    (tester) async {
      await _withHarness(tester, (harness) async {
        String? address, code;
        await tester.pumpWidget(
          MaterialApp(
            shortcuts: {
              ...WidgetsApp.defaultShortcuts,
              const SingleActivator(LogicalKeyboardKey.select):
                  const ActivateIntent(),
            },
            home: Scaffold(
              body: Builder(
                builder: (context) => FilledButton(
                  autofocus: true,
                  onPressed: () async {
                    address = await showRemoteInput(
                      context,
                      label: 'Address',
                      value: 'https://',
                    );
                    if (context.mounted) {
                      code = await showRemoteInput(
                        context,
                        label: 'Code',
                        value: '',
                        numeric: true,
                      );
                    }
                  },
                  child: const Text('Edit'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _select(tester);
        await _select(tester); // a
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await _select(tester); // b
        await _dpadTo(tester, find.byKey(const ValueKey('remote-input-done')));
        await _select(tester);
        expect(address, 'https://ab');
        for (var i = 0; i < 5; i++) {
          await _select(tester);
          if (i < 4) await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); // 0 below 5
        await _select(tester);
        await _dpadTo(tester, find.byKey(const ValueKey('remote-input-done')));
        await _select(tester);
        expect(code, '123450');
        expect(tester.testTextInput.isVisible, isFalse);
        expect(tester.takeException(), isNull);
      });
    },
  );

  testWidgets(
    'HTTP pairing requires explicit consent and persists a usable connection',
    (tester) async {
      await _withHarness(tester, (harness) async {
        await harness.show(tester);
        await _tap(tester, find.text('Manual setup'));
        await tester.enterText(
          find
              .descendant(
                of: find.byType(AlertDialog),
                matching: find.byType(TextField),
              )
              .at(0),
          harness.origin,
        );
        await tester.enterText(
          find
              .descendant(
                of: find.byType(AlertDialog),
                matching: find.byType(TextField),
              )
              .at(2),
          '123456',
        );
        await _tap(tester, find.text('Pair and save'));
        expect(harness.pairs, 0);
        await _tap(tester, find.byType(CheckboxListTile));
        await _tap(tester, find.text('Pair and save'));
        await _until(
          tester,
          () => find
              .byKey(const ValueKey('remote-book-ui-book'))
              .evaluate()
              .isNotEmpty,
        );
        expect(harness.pairs, 1);
        expect(harness.pairedCode, '123456');
        final stored = (await tester.runAsync(() async {
          final remote = await RemoteLibrary.open(harness.library);
          try {
            return remote.servers.single;
          } finally {
            await remote.close();
          }
        }))!;
        expect(stored.baseUrl, harness.origin);
        expect(stored.allowHttp, isTrue);
        expect(tester.takeException(), isNull);
      });
    },
  );

  testWidgets(
    'failed refresh retains cached catalog, retry reconnects, Back returns to servers',
    (tester) async {
      await _withHarness(tester, (harness) async {
        await tester.runAsync(harness.seed);
        harness.failCatalog = true;
        await harness.show(tester);
        await _tap(tester, find.text('Study'));
        await _tap(tester, find.text('Refresh'));
        await _until(tester, () => find.text('Retry').evaluate().isNotEmpty);
        expect(
          find.byKey(const ValueKey('remote-book-ui-book')),
          findsOneWidget,
        );
        final failedCount = harness.catalogRequests;
        harness.failCatalog = false;
        await _tap(tester, find.text('Retry'));
        await _until(
          tester,
          () => find.text('Catalog updated.').evaluate().isNotEmpty,
        );
        expect(harness.catalogRequests, greaterThan(failedCount));
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Manual setup'), findsOneWidget);
        expect(find.text('Study'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    },
  );

  testWidgets(
    'download errors can retry and active transfers can cancel without a local copy',
    (tester) async {
      await _withHarness(tester, (harness) async {
        await tester.runAsync(harness.seed);
        harness.failDownload = true;
        await harness.show(tester);
        await _tap(tester, find.text('Study'));
        await _tap(tester, find.text('Refresh'));
        await _until(
          tester,
          () => find.text('Catalog updated.').evaluate().isNotEmpty,
        );
        await _bookDialog(tester);
        await _tap(tester, find.text('Download for offline use'));
        await _until(tester, () => find.text('Retry').evaluate().isNotEmpty);
        expect(harness.packageRequests, greaterThan(0));
        harness.failDownload = false;
        await _tap(tester, find.text('Retry'));
        await _until(
          tester,
          () =>
              harness.packageStarted.isCompleted &&
              find.text('Cancel download').evaluate().isNotEmpty,
        );
        await _tap(tester, find.text('Cancel download'));
        await _until(
          tester,
          () =>
              find.text('Cancel download').evaluate().isEmpty &&
              find.text('Cancelling…').evaluate().isEmpty,
        );
        expect((await tester.runAsync(harness.library.books))!, isEmpty);
        expect(tester.takeException(), isNull);
      });
    },
  );

  testWidgets(
    'cached book opens local copy offline; removing server keeps local book and progress',
    (tester) async {
      await _withHarness(tester, (harness) async {
        await tester.runAsync(() async {
          await harness.seed();
          final local = await harness.localCopy();
          await harness.library.saveProgress(
            local,
            const ReadingProgress(positionMs: 321),
          );
        });
        harness.failCatalog = true;
        await harness.show(tester);
        await _tap(tester, find.text('Study'));
        await _tap(tester, find.text('Refresh'));
        await _until(tester, () => find.text('Retry').evaluate().isNotEmpty);
        await _bookDialog(tester);
        await _tap(tester, find.text('Read local copy'));
        await _until(
          tester,
          () =>
              harness.opened.isNotEmpty &&
              find.byType(LinearProgressIndicator).evaluate().isEmpty,
        );
        expect(harness.opened.single.isRemote, isFalse);
        expect(harness.packageRequests, 0);
        await _tap(tester, find.text('Remove server'));
        await _tap(tester, find.text('Remove server').last);
        await _until(
          tester,
          () => find.text('Manual setup').evaluate().isNotEmpty,
        );
        await tester.runAsync(() async {
          final local = (await harness.library.books()).single;
          expect(local.id, 'ui-book');
          expect((await harness.library.progress(local)).positionMs, 321);
          final reopened = await RemoteLibrary.open(harness.library);
          try {
            expect(reopened.servers, isEmpty);
          } finally {
            await reopened.close();
          }
        });
        expect(tester.takeException(), isNull);
      });
    },
  );

  testWidgets(
    'removing a local copy keeps the catalog and independent reading progress',
    (tester) async {
      await _withHarness(tester, (harness) async {
        late ReaderBook local;
        await tester.runAsync(() async {
          await harness.seed();
          local = await harness.localCopy();
          await harness.library.saveProgress(
            local,
            const ReadingProgress(positionMs: 456),
          );
        });
        await harness.show(tester);
        await _tap(tester, find.text('Study'));
        await _tap(tester, find.text('Refresh'));
        await _until(
          tester,
          () => find.text('Catalog updated.').evaluate().isNotEmpty,
        );
        await _bookDialog(tester);
        await _tap(tester, find.text('Remove local copy'));
        await _tap(tester, find.text('Remove local copy').last);
        await _until(
          tester,
          () => find
              .text('Local copy removed. Reading position kept.')
              .evaluate()
              .isNotEmpty,
        );
        expect(
          find.byKey(const ValueKey('remote-book-ui-book')),
          findsOneWidget,
        );
        await tester.runAsync(() async {
          expect(await harness.library.books(), isEmpty);
        });
        ReadingProgress? retained;
        unawaited(
          harness.library.progress(local).then((value) => retained = value),
        );
        await _until(tester, () => retained != null);
        expect(retained!.positionMs, 456);
        await _bookDialog(tester);
        expect(find.text('Stream / read'), findsOneWidget);
        expect(find.text('Download for offline use'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    },
  );
}
