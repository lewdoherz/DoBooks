import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audiosubs_reader/book.dart';
import 'package:audiosubs_reader/library.dart';
import 'package:audiosubs_reader/reading_sync.dart';
import 'package:audiosubs_reader/remote_library.dart';
import 'package:audiosubs_reader/remote_media.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test/remote_test_support.dart';

void main() {
  test(
    'Local HTTPS invite, restart, byte ranges and offline download',
    () async {
      final env = Platform.environment;
      final root = await Directory.systemTemp.createTemp('dobooks-https-');
      addTearDown(() => root.delete(recursive: true));
      final folder = root.path;
      final cert = '$folder/test.pem';
      final key = '$folder/test.key';
      final tls = await Process.run(env['OPENSSL'] ?? 'openssl', [
        'req',
        '-x509',
        '-newkey',
        'rsa:2048',
        '-nodes',
        '-days',
        '1',
        '-subj',
        '/CN=localhost',
        '-addext',
        'subjectAltName=IP:127.0.0.1,DNS:localhost',
        '-keyout',
        key,
        '-out',
        cert,
      ]);
      expect(
        tls.exitCode,
        0,
        reason: 'Local test certificate generation failed',
      );
      SecurityContext.defaultContext.setTrustedCertificates(cert);
      final fixture = RemoteFixture()..setPackage(remoteManifest());
      final books = await Directory('$folder/source').create();
      await File('${books.path}/sample.abook')
          .writeAsBytes(fixture.packageBytes);
      final library = BookLibrary(
        await Directory('$folder/device/books').create(recursive: true),
        freeSpaceProvider: () async => 1 << 30,
      );
      final config = '$folder/state';
      Process? child;
      var port = 0;
      Future<void> start() async {
        final proc = await Process.start(env['DOBOOKS_SERVER']!, [
          '--library',
          books.path,
          '--config',
          config,
          '--port',
          '$port',
          '--tls-cert',
          cert,
          '--tls-key',
          key,
          '--invite-inbox',
          '--sync-progress',
          '--allow-uploads',
          '--name',
          'Smoke',
        ]);
        child = proc;
        unawaited(proc.stderr.drain<void>());
        final ready = Completer<String>();
        proc.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen(
              (line) {
                if (line.startsWith('Listening on ') && !ready.isCompleted) {
                  ready.complete(line);
                }
              },
              onDone: () {
                if (!ready.isCompleted) {
                  ready.completeError(
                    StateError('Server closed before startup'),
                  );
                }
              },
            );
        final url = await ready.future.timeout(const Duration(seconds: 30));
        port = Uri.parse(url.substring('Listening on '.length)).port;
      }

      Future<void> stop() async {
        final proc = child;
        if (proc == null) return;
        try {
          proc.stdin.writeln('stop');
          expect(await proc.exitCode.timeout(const Duration(seconds: 10)), 0);
        } finally {
          proc.kill();
          child = null;
        }
      }

      addTearDown(stop);
      await start();
      final invite = await Process.run(env['PYTHON'] ?? 'python3', [
        'deploy/ubuntu/invite.py',
        '127.0.0.1:$port',
        '--config',
        config,
      ]);
      expect(invite.exitCode, 0, reason: invite.stderr.toString());
      final line = (invite.stdout as String).trim();
      var remote = await RemoteLibrary.open(library);
      addTearDown(() => remote.close());
      final first = await remote.connect(line);
      expect(first.name, 'Smoke');
      expect(first.allowHttp, isFalse);
      await expectLater(
        remote.connect(line),
        throwsA(
          isA<RemoteLibraryException>().having(
            (e) => e.code,
            'code',
            'unauthorized',
          ),
        ),
      );
      await remote.close();
      await stop();
      await start();
      remote = await RemoteLibrary.open(library);
      final saved = remote.servers.single;
      final entry = (await remote.refresh(saved)).single;
      final book = await remote.openBook(saved, entry);
      final sync = (await ReadingSync.find(library, book))!;
      await sync.resolve(await library.progress(book), (_, _) async => false);
      const place = ReadingProgress(positionMs: 1234, speed: 1.4);
      await library.saveProgress(book, place);
      sync.schedule(place);
      await sync.flush();
      expect(sync.status.value, SyncState.synced);
      final other = BookLibrary(
        await Directory('$folder/other/books').create(recursive: true),
      );
      final copy = await RemoteLibrary.open(other);
      addTearDown(copy.close);
      final secondInvite = await Process.run(env['PYTHON'] ?? 'python3', [
        'deploy/ubuntu/invite.py',
        '127.0.0.1:$port',
        '--config',
        config,
      ]);
      final paired = await copy.connect((secondInvite.stdout as String).trim());
      final otherBook = await copy.openBook(
        paired,
        (await copy.refresh(paired)).single,
      );
      final follower = (await ReadingSync.find(other, otherBook))!;
      final received = await follower.resolve(
        await other.progress(otherBook),
        (_, _) async => false,
      );
      expect(received.positionMs, 1234);
      expect(received.speed, 1.0);
      await copy.releasePlayback(otherBook);
      final client = RemoteTransport.client();
      try {
        final request = await client.getUrl(book.mediaUris['audio/track.wav']!);
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=10-19');
        final response = await request.close();
        expect(response.statusCode, 206);
        expect(
          await response.fold<List<int>>([], (a, b) => a..addAll(b)),
          fixture.audio.sublist(10, 20),
        );
      } finally {
        client.close(force: true);
        await remote.releasePlayback(book);
      }
      await remote.downloadBook(saved, entry);
      if (env['DOBOOKS_UPLOAD_SAMPLE'] case final sample?) {
        final file = File(sample);
        expect(await file.length(), greaterThan(4 * 1024 * 1024));
        expect(remote.canUpload(saved), isTrue);
        void pause() {
          final upload = remote.upload;
          if (upload != null && upload.sent > 0 && !upload.cancelled) {
            upload.cancel();
          }
        }

        remote.addListener(pause);
        await expectLater(
          remote.uploadBook(saved, file),
          throwsA(
            isA<RemoteLibraryException>().having(
              (e) => e.code,
              'code',
              'upload-cancelled',
            ),
          ),
        );
        remote.removeListener(pause);
        expect((await copy.refresh(paired)).length, 1);
        expect(await remote.uploadBook(saved, file), isTrue);
        expect(await remote.uploadBook(saved, file), isFalse);
        final uploaded = (await copy.refresh(paired))
            .singleWhere((e) => e.id != entry.id);
        final streamed = await copy.openBook(paired, uploaded);
        expect(streamed.isRemote, isTrue);
        await copy.releasePlayback(streamed);
        await stop();
        await start();
        expect((await copy.refresh(paired)).length, 2);
      }
      await stop();
      expect((await remote.openBook(saved, entry)).isRemote, isFalse);
    },
    timeout: const Timeout(Duration(minutes: 6)),
  );
}
