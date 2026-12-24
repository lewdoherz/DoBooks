import 'dart:io';

import 'package:audiosubs_reader/preparation_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late PreparationModels models;

  setUp(() {
    root = Directory.systemTemp.createTempSync('audio-models-');
    models = PreparationModels(
      p.join(root.path, 'user'),
      p.join(root.path, 'portable folder', 'models'),
    );
  });
  tearDown(() => root.deleteSync(recursive: true));

  String speech(String parent) {
    final directory = p.join(parent, 'small.en');
    for (final file in ['config.json', 'model.bin']) {
      File(p.join(directory, file)).createSync(recursive: true);
    }
    return directory;
  }

  String timing(String parent) {
    final path = p.join(parent, 'wav2vec2-base-960h', 'model.onnx');
    File(path).createSync(recursive: true);
    return path;
  }

  test('portable English models work with an empty per-user directory', () {
    final whisper = speech(models.portable);
    final companion = timing(models.portable);
    expect(models.speech(PreparationModels.english), whisper);
    expect(models.timingFor(whisper), companion);
    expect(Directory(models.downloads).existsSync(), isFalse);
  });

  test('a downloaded speech model can reuse a portable timing model', () {
    speech(models.portable);
    final portable = timing(models.portable);
    final local = speech(models.downloads);
    expect(models.speech('small.en'), local);
    expect(models.timingFor(local), portable);
    final downloaded = timing(models.downloads);
    expect(models.timingFor(local), downloaded);
  });

  test('other speech models and manual paths remain selectable', () {
    final manual = speech(p.join(root.path, 'manual'));
    expect(models.timingFor(manual), isNull);
    final sibling = timing(p.dirname(manual));
    timing(models.portable);
    expect(models.timingFor(manual), sibling);
    expect(models.speech('medium'), p.join(models.downloads, 'medium'));
  });

  test('choose GPU defaults from the first GPU with a known driver', () {
    expect(supportsCudaDefaults('8.6, 546.30\r\n'), isTrue);
    expect(supportsCudaDefaults('12.0, 580.00'), isTrue);
    expect(supportsCudaDefaults('6.1, 550.0\n8.6, 550.0'), isFalse);
    expect(supportsCudaDefaults('8.6, 470.0'), isFalse);
    expect(supportsCudaDefaults('N/A'), isFalse);
    expect(supportsCudaDefaults(''), isFalse);
  });
}
