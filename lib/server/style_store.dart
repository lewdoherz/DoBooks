import 'dart:convert';
import 'dart:io';

import '../reading_style.dart';
import 'auth.dart';

/// Serialized with other private library writes. A stale revision reads
/// the current snapshot so a client can merge or review it before retrying.
Future<Map<String, dynamic>?> exchangeStyles(
  File file,
  Object? body,
  bool Function() authorized,
) async {
  if (body is! Map<String, dynamic> ||
      body.keys.any((k) => k != 'revision' && k != 'styles') ||
      body['revision'] is! int ||
      body['revision'] < 0) {
    throw const FormatException();
  }
  final proposed = body.containsKey('styles')
      ? ReadingStyles.parse(body['styles'])
      : null;
  StyleSnapshot current = StyleSnapshot.empty;
  if (await file.exists()) {
    if (await file.length() > styleLimit) throw const FileSystemException();
    current = StyleSnapshot.parse(jsonDecode(await file.readAsString()));
  }
  if (!authorized()) return null;
  if (proposed != null &&
      body['revision'] == current.revision &&
      !proposed.same(current.styles)) {
    current = StyleSnapshot(current.revision + 1, proposed);
    final encoded = jsonEncode(current);
    if (utf8.encode(encoded).length > styleLimit) throw const FormatException();
    await privateAtomicWrite(file, encoded);
  }
  return current.toJson();
}
