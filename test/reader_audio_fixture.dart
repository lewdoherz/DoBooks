import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// AudioPlayers holds a global platform stream, so each file exercises a
// reader session in a fresh test isolate.
final binding = TestWidgetsFlutterBinding.ensureInitialized();
final messenger = binding.defaultBinaryMessenger;
const codec = StandardMethodCodec();
const playerChannel = MethodChannel('xyz.luan/audioplayers');
String? events;
var nativePosition = 3000;
Future<void> emit(String event, dynamic value) async {
  final completed = Completer<void>();
  messenger.handlePlatformMessage(
    events!,
    codec.encodeSuccessEnvelope({'event': event, 'value': value}),
    (_) => completed.complete(),
  );
  await completed.future;
}

void setUpReaderAudio() {
  setUp(() {
    events = null;
    nativePosition = 3000;
    for (final channel in [
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers.global/events',
      'audiosubs_reader/display',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(channel),
        (_) async => null,
      );
    }
    messenger.setMockMethodCallHandler(
      const MethodChannel('audiosubs_reader/audio'),
      (call) async => call.method == 'requestFocus' ? true : null,
    );
    messenger.setMockMethodCallHandler(playerChannel, (call) async {
      if (call.method == 'create') {
        events =
            'xyz.luan/audioplayers/events/${(call.arguments as Map)['playerId']}';
        messenger.setMockMethodCallHandler(
          MethodChannel(events!),
          (_) async => null,
        );
      } else if (call.method == 'setSourceUrl') {
        await emit('audio.onPrepared', true);
      } else if (call.method == 'seek') {
        nativePosition = (call.arguments as Map)['position'] as int;
        await emit('audio.onSeekComplete', true);
      } else if (call.method == 'getDuration') {
        return 10000;
      } else if (call.method == 'getCurrentPosition') {
        return nativePosition;
      }
      return null;
    });
  });
  tearDown(() {
    for (final channel in [
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers.global/events',
      'xyz.luan/audioplayers',
      'audiosubs_reader/display',
      'audiosubs_reader/audio',
      ?events,
    ]) {
      messenger.setMockMethodCallHandler(MethodChannel(channel), null);
    }
  });
}
