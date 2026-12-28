import 'preparation_runtime.dart';
import 'preparation_queue.dart';
import 'preparation_pace.dart';
import 'import_planner.dart';
import 'standalone.dart' show naturalFileOrder;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'preparation_models.dart';
import 'linked_preparation.dart';

/// Keep the current file visible as the worker reports individual segments.
class PreparationLog {
  final _entries = <String>[];
  static final _track = RegExp(r'^(Transcribing track \d+/\d+)(?:: .+)?$');
  String? _currentTrack;
  String get latest => _entries.lastOrNull ?? '';
  bool get isNotEmpty => _entries.isNotEmpty;
  String get history => _entries.reversed.join('\n');

  void add(String message) {
    final track = _track.firstMatch(message);
    if (track != null) {
      if (message != track[1]) _currentTrack = message;
      if (_currentTrack?.startsWith('${track[1]}: ') == true) {
        message = _currentTrack!;
      }
    }
    if (message.isEmpty || latest == message) return;
    if (_entries.length >= 12) _entries.removeAt(0);
    _entries.add(message);
  }

  void clear() {
    _currentTrack = null;
    _entries.clear();
  }
}

class PreparationScreen extends StatefulWidget {
  final String? chapter;
  final PreparationQueue? queue;

  /// Offer the queue alongside the direct portable file workflow.
  final PreparationQueue? backgroundQueue;
  final List<PreparationInput> batch;
  final LinkedPreparation? linked;
  final String? ebook;
  final List<String> recordings;
  const PreparationScreen({
    super.key,
    this.chapter,
    this.linked,
    this.queue,
    this.backgroundQueue,
    this.batch = const [],
    this.ebook,
    this.recordings = const [],
  });
  @override
  State<PreparationScreen> createState() => _PreparationScreenState();
}

class _PreparationScreenState extends State<PreparationScreen> {
  final _model = TextEditingController();
  final _language = TextEditingController(text: 'auto');
  final _logs = PreparationLog();
  final _pace = PreparationPace();
  final _audio = <String>[];
  String? _ebook;
  PreparationModels? _models;
  String _modelName = PreparationModels.english;
  String _device = 'cpu';
  String _compute = 'int8';
  bool _deviceChosen = false;
  String _engine = 'precision';
  bool get _fast => _engine == 'fast';
  bool _busy = false;
  bool _cancelled = false;
  String? _error;
  double? _progress;
  Process? _process;
  String? _completed;

  @override
  void initState() {
    super.initState();
    _ebook = widget.linked?.ebook ?? widget.ebook;
    _audio.addAll(widget.linked?.recordings ?? widget.recordings);
    _initialize();
  }

  Future<void> _initialize() async {
    try {
      final support = await getApplicationSupportDirectory();
      if (!mounted) return;
      final directory = File(Platform.resolvedExecutable).parent.path;
      final models = PreparationModels(
        p.join(support.path, 'models'),
        p.join(directory, 'models'),
      );
      setState(() {
        _models = models;
        if (_model.text.isEmpty) _model.text = models.speech(_modelName);
      });
      final cuda = await hasLocalCuda(directory);
      if (mounted && !_deviceChosen && !_busy && cuda) {
        setState(() {
          _device = 'cuda';
          _compute = 'float16';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _pickEbook() async {
    try {
      final result = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['epub'],
      );
      if (result != null && mounted) {
        setState(() => _ebook = result.path);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _pickAudio() async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['mp3', 'm4b', 'm4a', 'wav', 'flac', 'ogg', 'aac'],
      );
      if (result.isEmpty || !mounted) return;
      final additions =
          result
              .map((file) => file.path)
              .whereType<String>()
              .where((path) => !_audio.contains(path))
              .toList()
            ..sort((a, b) => naturalFileOrder(p.basename(a), p.basename(b)));
      setState(() => _audio.addAll(additions));
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _start({required bool download, bool background = false}) async {
    if (_busy) return;
    String? output;
    final model = _model.text.trim();
    final language = _language.text.trim().toLowerCase();
    final timing = _models?.timingFor(model);
    if (!download) {
      if ((widget.chapter == null &&
              widget.batch.isEmpty &&
              (_ebook == null || _audio.isEmpty)) ||
          (!_fast && model.isEmpty)) {
        setState(
          () => _error = _fast
              ? 'Choose an EPUB and audio files.'
              : 'Choose an EPUB, audio files, and a local model directory.',
        );
        return;
      }
      if (!_fast && p.basename(model) == PreparationModels.english) {
        if (language != 'auto' && language != 'en') {
          setState(
            () => _error =
                'Choose a multilingual speech model for this language.',
          );
          return;
        }
        if (timing == null || !File(p.join(model, 'model.bin')).existsSync()) {
          setState(
            () => _error = 'Download the English model pair or restore the models folder beside the app.',
          );
          return;
        }
      }
      final options = <String, dynamic>{
        'engine': _engine,
        'language': language,
        if (!_fast) ...{
          'device': _device,
          'computeType': _compute,
          'model': model,
          if (timing != null && (language == 'en' || language == 'auto'))
            'englishTimingModel': timing,
        },
      };
      if (widget.chapter != null) {
        Navigator.pop(context, options);
        return;
      }
      final queue = background ? widget.backgroundQueue : widget.queue;
      if (queue != null) {
        try {
          setState(() {
            _busy = true;
            _error = null;
            _cancelled = false;
          });
          final inputs = widget.batch.isNotEmpty
              ? widget.batch
              : [
                  PreparationInput(p.basenameWithoutExtension(_ebook!), [
                    ImportFile.stat(_ebook!),
                    ..._audio.map(ImportFile.stat),
                  ]),
                ];
          final n = await queue.add(inputs, options);
          if (!mounted) return;
          if (n > 0) {
            Navigator.pop(context, n);
            return;
          }
          _error = 'These books are already queued or waiting for review.';
        } catch (e) {
          _error = e is FormatException
              ? e.message
              : 'Check the source files and available storage.';
        } finally {
          if (mounted) setState(() => _busy = false);
        }
        return;
      }
      try {
        final folder = await FilePicker.getDirectoryPath(
          dialogTitle: 'Choose folder for the portable reading book',
        );
        if (folder == null || !mounted) return;
        final stem =
            widget.linked?.filename ?? p.basenameWithoutExtension(_ebook!);
        final name = switch (_engine) {
          'fast' => '$stem (Fast)',
          'hybrid' => '$stem (Hybrid)',
          _ => stem,
        };
        output = p.join(folder, '$name.abook');
        var number = 2;
        while (await File(output!).exists()) {
          output = p.join(folder, '$name-${number++}.abook');
        }
      } catch (error) {
        if (mounted) setState(() => _error = error.toString());
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = true;
      _cancelled = false;
      _error = null;
      _completed = null;
      _progress = null;
      _logs.clear();
      _pace.reset();
    });
    File? request;
    StreamSubscription<String>? diagnostics;
    var stderr = '';
    var done = false;
    try {
      final invocation = await preparationInvocation();
      final arguments = [...invocation.$2];
      if (download) {
        if (_models == null) {
          throw StateError('Model storage is not available.');
        }
        arguments.addAll([
          '--download-model',
          _modelName,
          '--model-directory',
          _models!.downloads,
          if (_modelName == PreparationModels.english) '--with-english-timing',
        ]);
      } else {
        final temp = await getTemporaryDirectory();
        request = File(
          p.join(
            temp.path,
            'prepare-${DateTime.now().microsecondsSinceEpoch}.json',
          ),
        );
        await request.writeAsString(
          jsonEncode({
            'ebook': _ebook,
            'audio': _audio,
            if (widget.linked case final pair?) 'linked': pair.request,
            'output': output,
            'engine': _engine,
            'language': language,
            if (!_fast) ...{
              'model': model,
              if (timing != null && (language == 'auto' || language == 'en'))
                'englishTimingModel': timing,
              'device': _device,
              'computeType': _compute,
            },
          }),
          flush: true,
        );
        arguments.addAll(['--request', request.path]);
      }
      final process = await Process.start(
        invocation.$1,
        arguments,
        environment: {'PYTHONUTF8': '1', 'PYTHONUNBUFFERED': '1'},
      );
      _process = process;
      if (_cancelled) process.kill();
      diagnostics = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen((text) {
            stderr += text;
            if (stderr.length > 8000) {
              stderr = stderr.substring(stderr.length - 8000);
            }
          });
      await for (final line
          in process.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        if (!mounted || line.trim().isEmpty) continue;
        final event = jsonDecode(line) as Map<String, dynamic>;
        setState(() {
          if (event['type'] == 'error') _error = event['message'].toString();
          if (event['type'] == 'done') {
            done = true;
            _completed = download ? null : output;
            if (!download) {
              if (event['englishTiming'] == true) {
                _logs.add('English word timing checked against the audio.');
              }
              final adjusted = event['mp3SeekTablesRemoved'];
              if (adjusted is int && adjusted > 0) {
                _logs.add(
                  'Android seeking corrected for $adjusted MP3 ${adjusted == 1 ? "track" : "tracks"}.',
                );
              }
              if (event['hybridAdded'] case final int added) {
                _logs.add('Hybrid added $added word timings.');
              }
              final fraction = event['mappedAudioFraction'];
              _logs.add(
                fraction is num
                    ? 'Fast mapped ${(fraction * 100).toStringAsFixed(1)}% of the audio and produced ${event['matchedWords']} word cues.'
                    : '${event['matchedWords']} of ${event['recognizedWords']} recognized words anchored to the ebook.',
              );
            }
          }
          final message = event['message'];
          if (event['type'] == 'progress' && message != null) {
            _logs.add(message.toString());
            _pace.update(
              message.toString(),
              (event['progress'] as num?)?.toDouble(),
            );
          }
          final progress = event['progress'];
          if (progress is num) _progress = progress.toDouble().clamp(0, 1);
        });
      }
      final code = await process.exitCode;
      if (_cancelled) {
        if (mounted) {
          setState(
            () => _error =
                'Operation cancelled. No unfinished book was imported.',
          );
        }
      } else if (code != 0 || !done) {
        throw StateError(_error ?? 'Worker exited ($code). $stderr');
      } else if (download && mounted) {
        setState(() {
          _model.text = _models!.speech(_modelName);
          _logs.add('Model ready. You can now prepare books offline.');
        });
      }
    } catch (error) {
      _process?.kill();
      if (mounted) setState(() => _error = error.toString());
    } finally {
      await diagnostics?.cancel();
      if (request != null && await request.exists()) await request.delete();
      _process = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _trackTile(int index) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Text('${index + 1}'),
    title: Text(p.basename(_audio[index])),
    subtitle: Text(_audio[index], maxLines: 1, overflow: TextOverflow.ellipsis),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'Move earlier',
          onPressed: _busy || index == 0
              ? null
              : () => setState(() {
                  final value = _audio.removeAt(index);
                  _audio.insert(index - 1, value);
                }),
          icon: const Icon(Icons.arrow_upward),
        ),
        IconButton(
          tooltip: 'Remove audio',
          onPressed: _busy
              ? null
              : () => setState(() => _audio.removeAt(index)),
          icon: const Icon(Icons.close),
        ),
      ],
    ),
  );

  @override
  void dispose() {
    _process?.kill();
    _model.dispose();
    _language.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      appBar: AppBar(
        title: Text(
          widget.chapter != null
              ? 'Reprocess chapter'
              : widget.queue == null
              ? 'Prepare a reading book'
              : 'Preparation settings',
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              Text(
                'Audio timing. Ebook wording.',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 8),
              if (widget.chapter case final chapter?) ...[
                Text(chapter, style: Theme.of(context).textTheme.titleLarge),
                const Text(
                  'Precision will match only this chapter using the local recordings. You can compare the result before keeping it.',
                ),
              ] else if (widget.batch.isNotEmpty) ...[
                const Text(
                  'These books will run one at a time on this PC. Each finished book waits for your review.',
                ),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text('${widget.batch.length} selected'),
                  children: [
                    for (final b in widget.batch)
                      ListTile(
                        title: Text(b.title),
                        subtitle: Text('${b.files.length - 1} recordings'),
                      ),
                  ],
                ),
              ] else if (widget.linked case final pair?) ...[
                Text(
                  'Make a new synchronized edition. Both originals, notes and positions stay separate. Choose matching, unabridged recordings for the best timing.',
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.menu_book),
                  title: Text(pair.text.title),
                  subtitle: Text(pair.author),
                ),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  leading: const Icon(Icons.headphones),
                  title: Text(pair.sound.title),
                  subtitle: Text(
                    [
                      if (pair.sound.details.narrator.isNotEmpty)
                        pair.sound.details.narrator,
                      '${_audio.length} recordings in playback order',
                    ].join(' · '),
                  ),
                  children: [
                    for (final (index, track)
                        in pair.sound.local!.tracks.indexed)
                      ListTile(
                        leading: Text('${index + 1}'),
                        title: Text(track.title),
                      ),
                  ],
                ),
              ] else ...[
                const Text(
                  'Choose an EPUB and its matching audiobook. All three modes work locally and preserve the original ebook text and formatting.',
                ),
                const SizedBox(height: 24),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _pickEbook,
                      icon: const Icon(Icons.menu_book),
                      label: const Text('Choose EPUB'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _pickAudio,
                      icon: const Icon(Icons.library_music),
                      label: const Text('Add audio files'),
                    ),
                  ],
                ),
                if (_ebook != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(_ebook!),
                  ),
                if (_audio.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  if (_audio.length > 5)
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      leading: const Icon(Icons.queue_music_rounded),
                      title: Text(
                        '${_audio.length} recordings in playback order',
                      ),
                      subtitle: Text(
                        '${p.basename(_audio.first)} → ${p.basename(_audio.last)}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      children: [
                        SizedBox(
                          height: 310,
                          child: ListView.builder(
                            primary: false,
                            itemCount: _audio.length,
                            itemBuilder: (_, index) => _trackTile(index),
                          ),
                        ),
                      ],
                    )
                  else ...[
                    const Text('Audio order — adjust before preparing'),
                    for (var i = 0; i < _audio.length; i++) _trackTile(i),
                  ],
                ],
              ],
              const Divider(height: 40),
              if (widget.chapter == null) ...[
                Text(
                  'Preparation mode',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(
                      value: 'precision',
                      label: Text('Precision'),
                      icon: Icon(Icons.graphic_eq),
                    ),
                    ButtonSegment(
                      value: 'fast',
                      label: Text('Fast'),
                      icon: Icon(Icons.bolt_outlined),
                    ),
                    ButtonSegment(
                      value: 'hybrid',
                      label: Text('Hybrid'),
                      icon: Icon(Icons.auto_fix_high),
                    ),
                  ],
                  selected: {_engine},
                  onSelectionChanged: _busy
                      ? null
                      : (selection) =>
                            setState(() => _engine = selection.single),
                ),
                const SizedBox(height: 12),
              ],
              if (_engine == 'hybrid')
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Text(
                    'Experimental · Runs Precision first, then uses Fast to fill short gaps between matching words. Existing timings stay fixed. Requires a speech model and takes longer than Precision.',
                  ),
                ),
              if (_fast)
                const Text(
                  'Experimental · Matches speech patterns to the ebook offline, with no model download. Best for unabridged books in Latin or Cyrillic scripts. For linked books, set the language below if needed. Use Precision for short recordings or if word timing drifts.',
                )
              else ...[
                const Text(
                  'Speech model — downloaded explicitly; inference stays local',
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 16,
                  runSpacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    DropdownButton<String>(
                      value: _modelName,
                      onChanged: _busy
                          ? null
                          : (value) => setState(() {
                              _modelName = value!;
                              if (_models != null) {
                                _model.text = _models!.speech(_modelName);
                              }
                            }),
                      items:
                          [
                                'tiny',
                                'base',
                                'small',
                                'small.en',
                                'medium',
                                'large-v3',
                              ]
                              .map(
                                (value) => DropdownMenuItem(
                                  value: value,
                                  child: Text(
                                    value == 'small.en'
                                        ? 'small.en + English word timing'
                                        : value,
                                  ),
                                ),
                              )
                              .toList(),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy || _models == null
                          ? null
                          : () => _start(download: true),
                      icon: const Icon(Icons.download),
                      label: const Text('Download selected model'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _model,
                  enabled: !_busy,
                  decoration: const InputDecoration(
                    labelText: 'Local CTranslate2 model directory',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              TextField(
                controller: _language,
                enabled: !_busy,
                decoration: const InputDecoration(
                  labelText: 'Spoken language (auto, en, de, es, …)',
                  border: OutlineInputBorder(),
                ),
              ),
              if (!_fast) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 24,
                  runSpacing: 12,
                  children: [
                    DropdownButton<String>(
                      value: _device,
                      onChanged: _busy
                          ? null
                          : (value) => setState(() {
                              _deviceChosen = true;
                              _device = value!;
                              _compute = _device == 'cuda' ? 'float16' : 'int8';
                            }),
                      items: ['cpu', 'cuda']
                          .map(
                            (value) => DropdownMenuItem(
                              value: value,
                              child: Text('Device: $value'),
                            ),
                          )
                          .toList(),
                    ),
                    DropdownButton<String>(
                      value: _compute,
                      onChanged: _busy
                          ? null
                          : (value) => setState(() {
                              _deviceChosen = true;
                              _compute = value!;
                            }),
                      items: ['int8', 'float16', 'float32']
                          .map(
                            (value) => DropdownMenuItem(
                              value: value,
                              child: Text('Precision: $value'),
                            ),
                          )
                          .toList(),
                    ),
                  ],
                ),
                ValueListenableBuilder(
                  valueListenable: _model,
                  builder: (context, value, _) {
                    final path = value.text.trim();
                    final ready =
                        path.isNotEmpty &&
                        File(p.join(path, 'model.bin')).existsSync();
                    final english =
                        p.basename(path) == PreparationModels.english;
                    final timing = _models?.timingFor(path) != null;
                    return Text(
                      !ready || (english && !timing)
                          ? 'Download the selected model once to prepare books offline.'
                          : english
                          ? 'English word timing is ready offline. Compatible MP3s are corrected automatically for Android seeking.'
                          : 'Speech recognition runs locally. Compatible MP3s are corrected automatically for Android seeking.',
                    );
                  },
                ),
              ],
              const SizedBox(height: 24),
              if (_engine == 'precision' &&
                  widget.chapter == null &&
                  _audio.length > 1) ...[
                const Text(
                  'Interrupted? Retry with the same audio and model settings. Completed tracks are kept encrypted on this PC for up to seven days and cleared after success.',
                ),
                const SizedBox(height: 12),
              ],
              if (_busy) ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _logs.latest,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (_progress case final fraction?) ...[
                      const SizedBox(width: 12),
                      Text(
                        '${(fraction * 100).toStringAsFixed(1)}%',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(value: _progress),
                if (_pace.status case final status?) ...[
                  const SizedBox(height: 8),
                  Text(status, style: Theme.of(context).textTheme.labelLarge),
                ],
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: _cancelled
                      ? null
                      : () {
                          setState(() => _cancelled = true);
                          _process?.kill();
                        },
                  child: const Text('Cancel operation'),
                ),
              ] else if (_completed != null) ...[
                const Text(
                  'Portable book created. Copy this .abook to Android for playback.',
                ),
                SelectableText(_completed!),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: () => Navigator.pop(context, _completed),
                  icon: const Icon(Icons.auto_stories),
                  label: Text(
                    widget.linked == null
                        ? 'Import and read'
                        : 'Import and link',
                  ),
                ),
              ] else
                FilledButton.icon(
                  onPressed: () => _start(download: false),
                  icon: const Icon(Icons.auto_awesome),
                  label: Text(
                    widget.chapter != null
                        ? 'Run Precision'
                        : widget.queue == null
                        ? 'Create reading book'
                        : 'Add to queue',
                  ),
                ),
              if (!_busy &&
                  _completed == null &&
                  widget.backgroundQueue != null) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () => _start(download: false, background: true),
                  icon: const Icon(Icons.playlist_add_rounded),
                  label: const Text('Prepare in background'),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Keep DoBooks open. You can read or listen while the queue runs. Review and import the result in Synchronization.',
                ),
              ],
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: SelectableText(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              if (_logs.isNotEmpty) ...[
                const SizedBox(height: 20),
                if (!_busy && _error == null) Text(_logs.latest),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('Recent activity'),
                  leading: const Icon(Icons.history_rounded),
                  expandedAlignment: Alignment.centerLeft,
                  children: [
                    SelectableText(
                      _logs.history,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 24),
              const Text(
                'DRM-free EPUB only. Semantic headings, paragraphs, emphasis, lists and images are retained; publisher CSS, fixed-layout books and DRM removal are not supported. No translation or secondary subtitles.',
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
