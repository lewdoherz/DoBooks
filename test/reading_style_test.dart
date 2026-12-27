import 'dart:convert';
import 'dart:io';

import 'package:audiosubs_reader/appearance.dart';
import 'package:audiosubs_reader/reading_style.dart';
import 'package:audiosubs_reader/style_sync.dart';
import 'package:audiosubs_reader/themes_panel.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/server/library_server.dart';
import 'package:audiosubs_reader/server/style_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

void main() {
  test('themes round-trip and exclude private device settings', () {
    const original = ReaderPreferences(
      readerMode: ReaderMode.listen,
      timing: DisplayTiming(deviceMs: 163),
      pageTaps: PageTaps.off,
    );
    final dusk = readerPresets['Dusk']!;
    final value = original
        .applyStyle(dusk.style)
        .copyWith(
          savedStyles: {'Cafe': dusk.style},
          wordSpacing: WordSpacing.wide,
          strongText: true,
        );
    final loaded = ReaderPreferences.fromJson(
      jsonDecode(jsonEncode(value.toJson())),
    );
    expect(value.styles.same(loaded.styles), true);
    expect(loaded.wordSpacing, WordSpacing.wide);
    expect(loaded.strongText, true);
    expect(loaded.pageTaps, PageTaps.off);
    expect(loaded.readerMode, ReaderMode.listen);
    expect(loaded.timing.deviceMs, 163);
    expect(loaded.style.containsKey('displayTiming'), false);
    expect(loaded.style.containsKey('readerMode'), false);
    expect(
      loaded.theme(Brightness.dark).colorScheme.surface.toARGB32(),
      dusk.paperArgb,
    );
    expect(
      ReaderPreferences.fromJson({}).styles
          .same(const ReaderPreferences().styles),
      true,
    );
    expect(
      () => readSavedStyles({'Book': dusk.style, 'BOOK': dusk.style}),
      throwsFormatException,
    );
    expect(
      () => readSavedStyles({'Bad\nName': dusk.style}),
      throwsFormatException,
    );
    expect(
      () => readSavedStyles({
        for (int i = 0; i <= maxStyles; i++) 'Theme $i': dusk.style,
      }),
      throwsFormatException,
    );
  });
  test(
    'server refuses extra settings, stale writes and revoked clients',
    () async {
      final root = await Directory.systemTemp.createTemp('style-store-');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/appearance-v1.json');
      final dusk = readerPresets['Dusk']!.styles;
      final body = {'revision': 0, 'styles': dusk.toJson()};
      expect(await exchangeStyles(file, body, () => false), isNull);
      expect(await file.exists(), false);
      for (final invalid in [
        {'fontSize': 100},
        {'accentArgb': 1},
        {'displayTiming': {}},
        {'accessToken': 'extra'},
      ]) {
        await expectLater(
          exchangeStyles(file, {
            'revision': 0,
            'styles': {
              'active': {...dusk.active, ...invalid},
              'saved': {},
            },
          }, () => true),
          throwsFormatException,
        );
      }
      final one = await exchangeStyles(file, body, () => true);
      expect(one!['revision'], 1);
      final stale = await exchangeStyles(file, {
        'revision': 0,
        'styles': readerPresets['Paper']!.styles.toJson(),
      }, () => true);
      expect(stale, one);
      expect(jsonDecode(await file.readAsString()), one);
    },
  );
  test(
    'two devices reconnect, merge offline edits and review conflicts',
    () async {
      final root = await Directory.systemTemp.createTemp('styles-test-');
      addTearDown(() => root.delete(recursive: true));
      final books = await Directory('${root.path}/source').create();
      await serverPackage(books);
      final config = Directory('${root.path}/config');
      Future<LibraryServer> start(int port) async {
        final server = await LibraryServer.start(
          LibraryServerOptions(
            libraryDirectory: books,
            configurationDirectory: config,
            port: port,
            syncProgress: true,
          ),
        );
        addTearDown(server.stop);
        return server;
      }

      final server = await start(0);
      final port = server.port;
      Future<RemoteLibrary> pair(String id) async {
        final lib = BookLibrary(
          await Directory('${root.path}/$id/books').create(recursive: true),
          freeSpaceProvider: () async => 1 << 30,
        );
        final r = await RemoteLibrary.open(lib);
        addTearDown(r.close);
        await r.pair(
          name: id,
          baseUrl: 'http://127.0.0.1:$port',
          code: server.generatePairingCode().code,
          allowHttp: true,
        );

        await r.refresh(r.servers.single);
        expect(r.canSyncStyles(r.servers.single), true);
        return r;
      }

      final pc = await pair('pc'), tablet = await pair('tablet');
      final pcFile = File('${root.path}/pc/prefs.json'),
          tabletFile = File('${root.path}/tablet/prefs.json');
      final left = await AppearanceController.load(pcFile),
          right = await AppearanceController.load(tabletFile);
      final x = StyleSync(left, pc);
      addTearDown(x.dispose);
      final y = StyleSync(right, tablet);
      await left.update(readerPresets['Dusk']!);
      await right.update(
        right.value.copyWith(
          timing: const DisplayTiming(deviceMs: 195),
          pageTaps: PageTaps.wide,
        ),
      );
      await x.sync();
      expect(x.status, StyleStatus.off);
      await x.select(x.choices.single);
      expect(x.status, StyleStatus.current);
      await y.select(y.choices.single);
      expect(y.status, StyleStatus.review);
      await y.resolve(keepLocal: false);
      expect(y.status, StyleStatus.current);
      expect(right.value.styles.same(left.value.styles), true);
      expect(right.value.timing.deviceMs, 195);
      await server.stop();
      await right.update(
        right.value.copyWith(
          wordSpacing: WordSpacing.wide,
          savedStyles: {'Train': right.value.style},
        ),
      );
      await y.sync();
      expect(y.status, StyleStatus.offline);
      y.dispose();
      await start(port);
      await left.update(
        left.value.copyWith(
          strongText: true,
          savedStyles: {'Night': left.value.style},
        ),
      );
      await x.sync();
      final restored = await AppearanceController.load(tabletFile);
      final z = StyleSync(restored, tablet);
      addTearDown(z.dispose);
      await z.sync();
      await x.sync();
      expect(z.status, StyleStatus.current);
      expect(left.value.styles.same(restored.value.styles), true);
      expect(left.value.strongText, true);
      expect(left.value.wordSpacing, WordSpacing.wide);
      expect(left.value.savedStyles.keys, unorderedEquals(['Night', 'Train']));
      await left.update(left.value.copyWith(fontSize: 22));
      await x.sync();
      await restored.update(restored.value.copyWith(fontSize: 26));
      await z.sync();
      expect(z.status, StyleStatus.review);
      expect(z.competing!.active['fontSize'], 22);
      expect(restored.value.fontSize, 26);
      await z.resolve(keepLocal: true);
      await x.sync();
      expect(left.value.fontSize, 26);
      expect(restored.value.timing.deviceMs, 195);
      expect(restored.value.pageTaps, PageTaps.wide);
      await z.select(null);
      await restored.update(restored.value.copyWith(fontSize: 20));
      await z.sync();
      await x.sync();
      expect(left.value.fontSize, 26);
      expect(
        (await AppearanceController.load(tabletFile)).value.styleLink.enabled,
        false,
      );
    },
  );
}
