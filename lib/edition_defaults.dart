import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'library.dart';

/// A shelf default belongs to this installation and this exact manifest.
/// An absent, replaced or unlinked edition falls back to normal selection.
class EditionDefaults {
  EditionDefaults(BookLibrary library)
    : _file = File(p.join(library.root.parent.path, 'edition-defaults.json'));
  final File _file;
  Map<String, String> _values = {};
  Future<void>? _reading;
  bool _damaged = false;

  Future<void> load() => _reading ??= _load();
  Future<void> _load() async {
    try {
      if (!await _file.exists()) return;
      if (await _file.length() > 2 * 1024 * 1024) throw const FormatException();
      final data = jsonDecode(await _file.readAsString());
      if (data is! Map<String, dynamic> ||
          data.entries.any(
            (e) =>
                !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(e.key) ||
                e.value is! String ||
                !RegExp(r'^[a-f0-9]{64}$').hasMatch(e.value),
          )) {
        throw const FormatException();
      }
      _values = Map<String, String>.from(data);
    } catch (_) {
      _damaged = true;
    }
  }

  bool matches(String? group, String? edition) =>
      group != null && edition != null && _values[group] == edition;

  Future<void> set(String group, String? edition) async {
    await load();
    if (_damaged) {
      throw const FormatException(
        'Cannot read the saved edition defaults. The file was left untouched.',
      );
    }
    final next = Map.of(_values);
    if (edition == null) {
      next.remove(group);
    } else {
      next[group] = edition;
    }
    final data = jsonEncode(next);
    if (data.length > 2 * 1024 * 1024) {
      throw const FormatException('Too many edition defaults.');
    }
    await _file.parent.create(recursive: true);
    final temp = File('${_file.path}.tmp');
    await temp.writeAsString(data, flush: true);
    await temp.rename(_file.path);
    _values = next;
  }
}
