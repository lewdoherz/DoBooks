import 'package:audiosubs_reader/preparation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('segment heartbeats keep the filename and do not flood activity', () {
    final log = PreparationLog();
    for (var i = 1; i <= 117; i++) {
      log.add('Transcribing track $i/117: audio-$i.m4b');
      for (var j = 0; j < 100; j++) {
        log.add('Transcribing track $i/117');
      }
    }
    expect(log.latest, 'Transcribing track 117/117: audio-117.m4b');
    expect(log.history.split('\n'), hasLength(12));
    expect(log.history, contains('audio-116.m4b'));
    log.clear();
    expect(log.isNotEmpty, false);
    log.add('Transcribing track 117/117');
    expect(log.latest, 'Transcribing track 117/117');
  });
}
