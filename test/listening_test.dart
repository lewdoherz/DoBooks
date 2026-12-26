import 'dart:io';

import 'package:audiosubs_reader/listening.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('listening measures time, independent of speed, and excludes pauses and seeks', () {
    final meter = ListeningMeter();
    int tick(int time, int position, [double speed = 2, bool play = true]) =>
        meter.sample(
          clockMs: time,
          positionMs: position,
          rate: speed,
          playing: play,
        );
    expect(tick(0, 0), 0);
    expect(tick(500, 1000), 500);
    expect(tick(1000, 2000), 500);
    expect(tick(1500, 2000), 0);
    expect(tick(19500, 2000), 0);
    expect(tick(20000, 3000), 500);
    expect(tick(20500, 18000), 0);
    expect(tick(21000, 3000), 0);
    expect(tick(21500, 4000), 500);
    expect(tick(22000, 4250, 0.5), 0);
    expect(tick(22500, 4500, 0.5), 500);
    expect(tick(23000, 4750, 0.5, false), 0);
    expect(tick(60000, 4750, 0.5), 0);
    meter.reset();
    expect(tick(60100, 5000, 0.5), 0);
    expect(tick(60200, 5100, 0.5), 100);
    expect(tick(60300, 5100, 0.5), 0);
  });

  test('local history splits midnight, merges prior sessions and stores only hashed IDs', () async {
    final root = await Directory.systemTemp.createTemp('listening-');
    addTearDown(() => root.delete(recursive: true));
    final library = Directory('${root.path}/books');
    final first = listeningKey('private/title');
    final second = listeningKey('other');
    final today = DateTime(2026, 1, 1, 0, 0, 1);
    final log = ListeningLog(library);
    log.add(first, 5100, today);
    final writing = log.flush();
    log.add(second, 1000, today);
    await Future.wait([writing, log.flush()]);
    expect(await log.file.readAsString(), isNot(contains('private/title')));
    final later = ListeningLog(library)..add(second, 250, today);
    await later.flush();
    final stored = ListeningLog(library);
    await stored.load();
    expect(stored.failed, isFalse);
    expect(stored.day(DateTime(2025, 12, 31)), 4100);
    expect(stored.day(today, key: first), 1000);
    expect(stored.day(today), 2250);
    expect(stored.streak(today), 2);
    expect(stored.streak(DateTime(2026, 1, 2)), 2);
    expect(stored.streak(DateTime(2026, 1, 3)), 0);
    expect(stored.totals(), {first: 5100, second: 1250});
    expect(listeningDuration(3659999), '1 hr 0 min');
    expect(listeningDuration(5100), '5 sec');
  });

  test('invalid history is preserved when saving a new session', () async {
    final root = await Directory.systemTemp.createTemp('listening-corrupt-');
    addTearDown(() => root.delete(recursive: true));
    final log = ListeningLog(Directory('${root.path}/books'));
    await log.file.writeAsString('truncated');
    await log.load();
    log.add(listeningKey('id'), 3000, DateTime.now());
    await log.flush();
    expect(log.failed, isTrue);
    expect(await log.file.readAsString(), 'truncated');
  });
}
