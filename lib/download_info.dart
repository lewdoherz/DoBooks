import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// An install receipt is created only inside a *new* verified download.
/// An existing folder returned by a duplicate import never receives one.
class DownloadInfo {
  static File settings(Directory root) =>
      File(p.join(root.parent.path, 'offline-settings.json'));

  /// Enforce the installed-size limit even on the standalone online-library screen.
  static Future<bool> fits(Directory root, int incoming) async {
    final file = settings(root);
    if (!await file.exists()) return true;
    if (await file.length() > 2097152) return false;
    final raw = jsonDecode(await file.readAsString());
    final mb = raw['limitMB'] as int;
    if (mb == 0) return true;
    var used = incoming;
    await for (final folder in root.list(followLinks: false)) {
      if (folder is Directory && !p.basename(folder.path).startsWith('.')) {
        used += (await inspect(folder)).bytes;
      }
    }
    return used <= mb * 1048576;
  }

  static const marker = '.dobooks-download';
  static String key(String server, String id, String revision) => sha256
      .convert(utf8.encode(jsonEncode([server, id, revision])))
      .toString();

  static Future<({String digest, int bytes})> inspect(Directory dir) async {
    if (await FileSystemEntity.type(dir.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FileSystemException('Expected an installed book.');
    }
    final rows = <String>[];
    var total = 0;
    await for (final item in dir.list(recursive: true, followLinks: false)) {
      final path = p.relative(item.path, from: dir.path);
      if (item is Link) {
        throw const FileSystemException('Linked item in book folder.');
      }
      if (path == marker) continue;
      if (item is Directory) {
        rows.add(jsonEncode([path]));
      } else if (item is File) {
        final stat = await item.stat();
        if (stat.type != FileSystemEntityType.file) {
          throw const FileSystemException('Book changed.');
        }
        total += stat.size;
        rows.add(
          jsonEncode([path, stat.size, stat.modified.microsecondsSinceEpoch]),
        );
      }
    }
    rows.sort();
    return (
      digest: sha256.convert(utf8.encode(jsonEncode(rows))).toString(),
      bytes: total,
    );
  }

  static Future<void> stamp(Directory dir, String key) async {
    final snapshot = await inspect(dir);
    await File(p.join(dir.path, marker)).writeAsString(
      jsonEncode({'edition': key, 'files': snapshot.digest}),
      flush: true,
    );
  }

  static Future<bool> matches(
    Directory dir,
    String key, {
    String? digest,
  }) async {
    try {
      final receipt = File(p.join(dir.path, marker));
      if (await FileSystemEntity.type(receipt.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await receipt.length() > 512) {
        return false;
      }
      final raw = jsonDecode(await receipt.readAsString());
      if (raw is! Map || raw['edition'] != key) return false;
      return raw['files'] == (digest ?? (await inspect(dir)).digest);
    } catch (_) {
      return false;
    }
  }
}
