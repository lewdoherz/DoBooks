import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'alignment_review.dart';
import 'editions.dart';
import 'import_planner.dart';
import 'linked_preparation.dart';
import 'preparation_runtime.dart';
import 'preparation_pace.dart';
import 'unified_shelf.dart';

enum PreparationState { waiting, running, review, failed, cancelled, imported }

class PreparationInput {
  final String title;
  final List<ImportFile> files;
  final Map<String, dynamic>? linked;
  final String? textId, audioId, group;
  final bool fromImports;
  PreparationInput(
    this.title,
    this.files, {
    this.linked,
    this.textId,
    this.audioId,
    this.group,
    this.fromImports = false,
  }) {
    if (files.length < 2 ||
        files.any((f) => !p.isAbsolute(f.path)) ||
        (linked == null && files.first.ext != '.epub') ||
        (linked != null &&
            (textId == null || audioId == null || group == null))) {
      throw const FormatException('Invalid preparation sources.');
    }
  }
  factory PreparationInput.installed(LinkedPreparation pair) =>
      PreparationInput(
        pair.text.title,
        [ImportFile.stat(pair.ebook), ...pair.recordings.map(ImportFile.stat)],
        linked: pair.request,
        textId: pair.text.id,
        audioId: pair.sound.id,
        group: pair.group,
      );

  List<String> get recordings => files.skip(1).map((f) => f.path).toList();
  String get key => jsonEncode(files.map((f) => f.key).toList());
  bool get current => files.every((f) => f.current);
  Future<LinkedPreparation?> resolve(UnifiedShelf shelf) async {
    if (linked == null) return null;
    ShelfItem? find(String? id) =>
        shelf.items.where((b) => b.id == id && b.local != null).firstOrNull;
    final a = find(textId), b = find(audioId);
    if (a == null || b == null || a.group != group || b.group != group) {
      throw const FormatException(
        'Restore both linked books before importing.',
      );
    }
    final pair = await LinkedPreparation.select(a, b);
    if (pair.textHash != linked!['textHash'] ||
        pair.audioHash != linked!['audioHash']) {
      throw const FormatException(
        'The source editions changed. Prepare this pair again.',
      );
    }
    return pair;
  }

  Map<String, dynamic> toJson() => {
    'title': title,
    'files': files,
    'linked': linked,
    'textId': textId,
    'audioId': audioId,
    'group': group,
    'fromImports': fromImports,
  };
  factory PreparationInput.read(Map j) => PreparationInput(
    j['title'],
    (j['files'] as List).cast<List>().map(ImportFile.fromJson).toList(),
    linked: j['linked'],
    textId: j['textId'],
    audioId: j['audioId'],
    group: j['group'],
    fromImports: j['fromImports'] == true,
  );
}

String _token() => List.generate(
  16,
  (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();
final _random = Random.secure();

class PreparationJob {
  PreparationJob(this.input, this.options) : id = _token();
  final String id;
  final PreparationInput input;
  final Map<String, dynamic> options;
  PreparationState state = PreparationState.waiting;
  double? fraction;
  String message = 'Waiting', summary = '';
  String? digest, bookId;
  final log = <String>[];
  final pace = PreparationPace();
  bool get supportsRecovery =>
      engine == 'Precision' &&
      input.files.length > 2 &&
      options['transcript'] == null &&
      options['model'] is String &&
      p.isAbsolute(options['model']);
  int attempt = 0;
  String get engine => switch (options['engine']) {
    'fast' => 'Fast',
    'hybrid' => 'Hybrid',
    _ => 'Precision',
  };
  bool get active =>
      state == PreparationState.running || state == PreparationState.waiting;
  bool get retryable =>
      state == PreparationState.failed || state == PreparationState.cancelled;
  void update(String text, [double? progress]) {
    message = text;
    pace.update(text, progress);
    if (progress != null) fraction = progress.clamp(0, 1);
    if (text.isNotEmpty && log.lastOrNull != text) log.add(text);
    if (log.length > 40) log.removeAt(0);
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'input': input,
    'options': options,
    'state': state.name,
    'message': message,
    'summary': summary,
    'log': log,
    'attempt': attempt,
    'digest': digest,
    'bookId': bookId,
  };
  PreparationJob.read(Map j)
    : id = j['id'],
      input = PreparationInput.read(j['input']),
      options = j['options'] {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
      throw const FormatException('Invalid job ID.');
    }
    state = PreparationState.values.byName(j['state']);
    attempt = j['attempt'];
    digest = j['digest'];
    bookId = j['bookId'];
    message = j['message'];
    summary = j['summary'];
    log.addAll((j['log'] as List).cast<String>());
    if (state == PreparationState.running) {
      state = PreparationState.failed;
      update(
        supportsRecovery
            ? 'Interrupted when DoBooks closed. Retry to reuse saved tracks.'
            : 'Interrupted when DoBooks closed. Retry to start this book again.',
      );
    }
  }
}

typedef PreparationRunner = Future<void> Function(
  Map<String, dynamic> request,
  void Function(String, double?) progress,
  void Function(void Function()) register,
);

Future<void> runPreparation(
  Map<String, dynamic> request,
  void Function(String, double?) progress,
  void Function(void Function()) register,
) async {
  final invocation = await preparationInvocation();
  final folder = await Directory.systemTemp.createTemp('dobooks-job-');
  Process? child;
  try {
    final config = await File(p.join(folder.path, 'request.json'))
        .writeAsString(jsonEncode(request), flush: true);
    final process = child = await Process.start(
      invocation.$1,
      [...invocation.$2, '--request', config.path],
      environment: {'PYTHONUTF8': '1', 'PYTHONUNBUFFERED': '1'},
    );
    register(() {
      process.kill();
    });
    String? error;
    var done = false;
    final drained = process.stderr.drain<void>();
    await for (final line
        in process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      if (line.trim().isEmpty) continue;
      final event = jsonDecode(line);
      switch (event['type']) {
        case 'progress':
          progress(
            event['message'].toString(),
            (event['progress'] as num?)?.toDouble(),
          );
        case 'error':
          error = event['message'].toString();
        case 'done':
          done =
              event['output'] is String &&
              await FileSystemEntity.identical(
                event['output'],
                request['output'],
              );
      }
    }
    final code = await process.exitCode;
    await drained;
    if (!done || code != 0 || error != null) {
      throw FormatException(error ?? 'The preparation worker exited ($code).');
    }
  } finally {
    child?.kill();
    await folder.delete(recursive: true);
  }
}

class PreparationQueue extends ChangeNotifier {
  PreparationQueue(Directory library, {this.runner = runPreparation})
    : home = Directory(p.join(library.parent.path, 'preparations'));
  final Directory home;
  final PreparationRunner runner;
  final jobs = <PreparationJob>[];
  bool _closed = false, _working = false, paused = false, _cancelled = false;
  bool _unreadable = false;
  bool _holding = false;
  bool get pausing => _holding;
  bool canPause(PreparationJob job) =>
      !_closed &&
      !_holding &&
      !_cancelled &&
      active == job &&
      job.state == PreparationState.running &&
      job.supportsRecovery &&
      job.pace.current != null &&
      _kill != null;
  String? storageError;
  PreparationJob? active;
  void Function()? _kill;
  Future<void>? _loading;
  Future<void> _writing = Future.value();
  File get _state => File(p.join(home.path, 'jobs.json'));
  File output(PreparationJob j) =>
      File(p.join(home.path, '${j.id}-${j.attempt}.abook'));
  int count(PreparationState s) => jobs.where((j) => j.state == s).length;
  bool contains(PreparationInput b) => jobs.any(
    (j) =>
        (j.active || j.state == PreparationState.review) &&
        j.input.key == b.key,
  );
  void _notify() {
    if (!_closed) notifyListeners();
  }

  Future<void> flush() => _writing;
  Future<void> load() => _loading ??= _read();
  Future<void> _read() async {
    try {
      if (!await _state.exists()) return;
      final rows = jsonDecode(await _state.readAsString());
      final loaded = (rows['jobs'] as List)
          .cast<Map>()
          .map(PreparationJob.read)
          .toList();
      if (loaded.map((j) => j.id).toSet().length != loaded.length) {
        throw const FormatException();
      }
      jobs.addAll(loaded);
      paused = rows['paused'] == true || jobs.any((j) => j.active);
      for (final j in jobs.where((j) => j.state == PreparationState.review)) {
        if (!await output(j).exists()) {
          j.state = PreparationState.failed;
          j.update('Prepared file missing. Retry preparation.');
        }
      }
    } catch (_) {
      _unreadable = true;
      storageError =
          'Cannot read the preparation queue. Its saved files are untouched.';
    } finally {
      _notify();
    }
  }

  Future<void> _save() {
    if (_unreadable || _closed) return Future.value();
    final data = jsonEncode({'paused': paused, 'jobs': jobs});
    _writing = _writing.then((_) async {
      try {
        await home.create(recursive: true);
        final temp = File('${_state.path}.new');
        await temp.writeAsString(data, flush: true);
        await temp.rename(_state.path);
        storageError = null;
      } catch (_) {
        paused = true;
        storageError = 'Cannot save the queue. Check storage and resume.';
      }
      _notify();
    });
    return _writing;
  }

  Future<int> add(
    List<PreparationInput> inputs,
    Map<String, dynamic> options,
  ) async {
    await load();
    if (storageError != null || _closed) {
      throw FormatException(storageError ?? 'Queue closed.');
    }
    var count = 0;
    for (final input in inputs) {
      if (contains(input)) continue;
      jobs.add(PreparationJob(input, Map.unmodifiable(options)));
      count++;
    }
    await _save();
    if (storageError != null) throw FormatException(storageError!);
    unawaited(_pump());
    return count;
  }

  /// Stop active transcription while retaining the schedule. The worker
  /// atomically saves only complete tracks. Resume revalidates every source.
  Future<void> pauseNow(PreparationJob job) async {
    if (!canPause(job)) return;
    _holding = true;
    paused = true;
    // Persist a resumable state even if the window closes before the
    // worker has finished draining its output. active still owns the slot.
    job.state = PreparationState.waiting;
    job.update(
      'Paused. Resume the queue to reuse saved tracks and restart the unfinished recording.',
    );
    _kill!();
    _notify();
    await _save();
  }

  Future<void> setPaused(bool value) async {
    if (_unreadable || _holding || _closed) return;
    paused = value;
    await _save();
    if (!paused) unawaited(_pump());
  }

  Future<void> cancel(PreparationJob j) async {
    if (j == active) {
      if (_holding) return;
      _cancelled = true;
      _kill?.call();
      j.update('Stopping…');
      _notify();
    } else if (j.state == PreparationState.waiting) {
      j.state = PreparationState.cancelled;
      j.update('Cancelled');
      await _save();
    }
  }

  Future<void> retry(PreparationJob j) async {
    if (!j.retryable || j == active || !jobs.contains(j) || contains(j.input)) {
      return;
    }
    j.state = PreparationState.waiting;
    j.update('Waiting');
    j.fraction = null;
    await _save();
    unawaited(_pump());
  }

  Future<void> remove(PreparationJob j) async {
    if (j.active || j == active || !jobs.contains(j)) return;
    final file = output(j);
    if (await file.exists()) await file.delete();
    jobs.remove(j);
    await _save();
  }

  Future<void> _pump() async {
    if (_working || _closed) return;
    _working = true;
    try {
      while (!_closed && !paused && storageError == null) {
        final j = jobs
            .where((j) => j.state == PreparationState.waiting)
            .firstOrNull;
        if (j == null) break;
        active = j;
        _cancelled = false;
        j.state = PreparationState.running;
        j.attempt++;
        j.pace.reset();
        j.fraction = null;
        j.update('Checking sources');
        await _save();
        if (_closed) return;
        if (storageError != null) {
          j.state = PreparationState.waiting;
          active = null;
          break;
        }
        final file = output(j);
        try {
          if (!j.input.current) {
            throw const FormatException(
              'A source changed or moved. Check the files and queue a fresh pair.',
            );
          }
          if (!_cancelled) {
            await runner(
              {
                ...j.options,
                'ebook': j.input.files.first.path,
                'audio': j.input.recordings,
                if (j.input.linked != null) 'linked': j.input.linked,
                'output': file.path,
              },
              (message, value) {
                if (!_cancelled && !_holding && !_closed) {
                  j.update(message, value);
                  _notify();
                }
              },
              (kill) {
                _kill = kill;
                if (_cancelled || _closed) kill();
              },
            );
            _kill = null;
            if (!_cancelled && !_closed) {
              j.update('Checking word timings and package', 1);
              _notify();
              final result = await inspectPrepared(file.path);
              if (!j.input.current) {
                throw const FormatException(
                  'A source changed during preparation. Queue a fresh pair.',
                );
              }
              j.digest = result.digest;
              j.bookId = result.review.book.id;
              j.summary = result.review.summary;
              j.state = PreparationState.review;
              j.update(result.review.metric);
            }
          }
        } catch (e) {
          // A killed process reports a non-zero exit. Keep the resumable
          // state, but a failed inspection of a completed file is an error.
          if (!_holding || _kill == null) {
            j.state = PreparationState.failed;
            j.update(
              e is FormatException ? e.message : 'Could not prepare this book. Check the files, worker and free space.',
            );
          }
        } finally {
          _kill = null;
          _holding = false;
          if (_cancelled) {
            j.state = PreparationState.cancelled;
            j.update('Cancelled');
          }
          if (j.state != PreparationState.review && await file.exists()) {
            try {
              await file.delete();
            } on FileSystemException {
              /* Never reuse this attempt. */
            }
          }
          active = null;
          await _save();
        }
      }
    } finally {
      _working = false;
      _notify();
    }
  }

  Future<AlignmentReview> review(PreparationJob j) async {
    final result = await inspectPrepared(output(j).path);
    if (j.state != PreparationState.review || result.digest != j.digest) {
      throw const FormatException(
        'The output changed. Remove the job and prepare again.',
      );
    }
    return result.review;
  }

  Future<void> verify(PreparationJob j) async {
    if (j.state != PreparationState.review ||
        j.bookId == null ||
        (await sha256.bind(output(j).openRead()).first).toString() !=
            j.digest) {
      throw const FormatException(
        'The reviewed file changed. Prepare this edition again.',
      );
    }
  }

  Future<void> imported(PreparationJob j) async {
    j.state = PreparationState.imported;
    j.update('Added to library');
    await _save();
  }

  @override
  void dispose() {
    _closed = true;
    _kill?.call();
    super.dispose();
  }
}
