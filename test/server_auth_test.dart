import 'dart:io';

import 'package:audiosubs_reader/server/auth.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temporary;
  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('server-auth-test-');
  });
  tearDown(() async {
    await temporary.delete(recursive: true);
  });

  test(
    'identity and hashed clients persist; revocation survives restart',
    () async {
      var auth = await ServerAuth.open(temporary);
      addTearDown(() => auth.close());
      final identity = auth.serverId;
      final code = auth.generatePairingCode();
      final token = (await auth.pair(code.code, 'Reading device'))!;
      expect(auth.accepts('Bearer $token'), isTrue);
      expect(auth.accepts(token), isFalse);
      expect(auth.accepts('Bearer wrong'), isFalse);
      final stored = await File('${auth.privateDirectory.path}/identity.json')
          .readAsString();
      expect(stored, isNot(contains(token)));
      expect(stored, isNot(contains(code.code)));
      expect(await auth.pair(code.code, 'Second device'), isNull);
      await auth.close();
      auth = await ServerAuth.open(temporary);
      expect(auth.serverId, identity);
      expect(auth.accepts('Bearer $token'), isTrue);
      await auth.revokeAll();
      expect(auth.accepts('Bearer $token'), isFalse);
      await auth.close();
      auth = await ServerAuth.open(temporary);
      expect(auth.serverId, identity);
      expect(auth.clientCount, 0);
      expect(auth.accepts('Bearer $token'), isFalse);
      await auth.close();
    },
  );

  test(
    'pairing is owner-triggered, bounded, expiring and single-use',
    () async {
      var now = DateTime.utc(2026, 1, 1);
      final auth = await ServerAuth.open(temporary, now: () => now);
      addTearDown(auth.close);
      expect(await auth.pair('123456', 'Uninvited'), isNull);
      final first = auth.generatePairingCode();
      final incorrect = first.code == '000000' ? '111111' : '000000';
      for (var i = 0; i < 5; i++) {
        expect(await auth.pair(incorrect, 'Wrong'), isNull);
      }
      expect(await auth.pair(first.code, 'Too late'), isNull);
      final second = auth.generatePairingCode();
      now = second.expiresAt;
      expect(await auth.pair(second.code, 'Expired at boundary'), isNull);
      final third = auth.generatePairingCode();
      final results = await Future.wait([
        auth.pair(third.code, 'One'),
        auth.pair(third.code, 'Two'),
      ]);
      expect(results.whereType<String>(), hasLength(1));
      expect(auth.clientCount, 1);
    },
  );

  test(
    'pairing output is only a new simple file in the private directory',
    () async {
      final auth = await ServerAuth.open(temporary);
      addTearDown(auth.close);
      final code = auth.generatePairingCode();
      final file = await auth.writePairingFile('owner-pair.json', code);
      expect(file.parent.path, auth.privateDirectory.path);
      expect(await file.readAsString(), contains(code.code));
      await expectLater(
        auth.writePairingFile('../escape.json', code),
        throwsFormatException,
      );
      await expectLater(
        auth.writePairingFile('owner-pair.json', code),
        throwsA(isA<FileSystemException>()),
      );
      if (!Platform.isWindows) {
        final stat = await file.stat();
        expect(stat.mode & 0x1ff, 0x180); // 0600
        final directoryStat = await auth.privateDirectory.stat();
        expect(directoryStat.mode & 0x1ff, 0x1c0); // 0700
      }
    },
  );

  test(
    'one configuration has one owner even within the same process',
    () async {
      final auth = await ServerAuth.open(temporary);
      addTearDown(auth.close);
      await expectLater(ServerAuth.open(temporary), throwsStateError);
      final code = auth.generatePairingCode();
      expect(await auth.pair(code.code, 'Still owned'), isNotNull);
    },
  );
}
