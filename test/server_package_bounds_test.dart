import 'dart:io';
import 'dart:typed_data';

import 'package:audiosubs_reader/package_bounds.dart';
import 'package:audiosubs_reader/server/library_index.dart';
import 'package:flutter_test/flutter_test.dart';

import 'server_fixtures.dart';

List<int> _centralRecords(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final eocd = bytes.length - 22; // The generated fixture has no ZIP comment.
  expect(data.getUint32(eocd, Endian.little), 0x06054b50);
  final count = data.getUint16(eocd + 10, Endian.little);
  var cursor = data.getUint32(eocd + 16, Endian.little);
  final records = <int>[];
  for (var i = 0; i < count; i++) {
    expect(data.getUint32(cursor, Endian.little), 0x02014b50);
    records.add(cursor);
    cursor +=
        46 +
        data.getUint16(cursor + 28, Endian.little) +
        data.getUint16(cursor + 30, Endian.little) +
        data.getUint16(cursor + 32, Endian.little);
  }
  return records;
}

void main() {
  late Directory temporary, source;
  late LibraryIndex index;
  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('server-package-bounds-');
    source = await Directory('${temporary.path}/books').create();
    index = LibraryIndex(source, Directory('${temporary.path}/cache'));
  });
  tearDown(() async {
    await index.close();
    await temporary.delete(recursive: true);
  });

  Future<void> rejectedBeforeArchiveAllocation(File file) async {
    // Exercise the pre-parser directly, then prove the server's catalog uses it.
    await expectLater(boundPackageDirectory(file), throwsFormatException);
    await index.refresh();
    expect(index.books, isEmpty);
    expect(index.warnings, hasLength(1));
  }

  test(
    'different central records may not repeatedly allocate one local record',
    () async {
      final file = await serverPackage(source);
      final bytes = await file.readAsBytes();
      final records = _centralRecords(bytes);
      final data = ByteData.sublistView(bytes);
      data.setUint32(
        records[1] + 42,
        data.getUint32(records[0] + 42, Endian.little),
        Endian.little,
      );
      await file.writeAsBytes(bytes, flush: true);
      await rejectedBeforeArchiveAllocation(file);
    },
  );

  test('an EOCD signature inside the selected ZIP comment cannot change parser selection', () async {
    final file = await serverPackage(source);
    final original = await file.readAsBytes();
    final eocd = original.length - 22;
    final bytes = Uint8List(original.length + 22)
      ..setRange(0, original.length, original);
    // Both signatures are plausible EOCDs referring to the same valid book.
    // The earlier one treats the later one as its comment. Reject ambiguity
    // rather than letting a dependency choose a different allocation boundary.
    bytes.setRange(original.length, bytes.length, original.sublist(eocd));
    ByteData.sublistView(bytes).setUint16(eocd + 20, 22, Endian.little);
    await file.writeAsBytes(bytes, flush: true);
    await rejectedBeforeArchiveAllocation(file);
  });

  test(
    'ZIP64 overrides are checked even without ordinary EOCD sentinel values',
    () async {
      final file = await serverPackage(source);
      final original = await file.readAsBytes();
      final ordinary = ByteData.sublistView(original);
      final eocd = original.length - 22;
      final bytes = Uint8List(original.length + 76)
        ..setRange(0, eocd, original);
      bytes.setRange(eocd + 76, bytes.length, original.sublist(eocd));
      final data = ByteData.sublistView(bytes);
      data.setUint32(eocd, 0x06064b50, Endian.little);
      data.setUint64(eocd + 4, 44, Endian.little);
      data.setUint16(eocd + 12, 45, Endian.little);
      data.setUint16(eocd + 14, 45, Endian.little);
      final conflictingCount = ordinary.getUint16(eocd + 10, Endian.little) + 1;
      data.setUint64(eocd + 24, conflictingCount, Endian.little);
      data.setUint64(eocd + 32, conflictingCount, Endian.little);
      data.setUint64(
        eocd + 40,
        ordinary.getUint32(eocd + 12, Endian.little),
        Endian.little,
      );
      data.setUint64(
        eocd + 48,
        ordinary.getUint32(eocd + 16, Endian.little),
        Endian.little,
      );
      data.setUint32(eocd + 56, 0x07064b50, Endian.little);
      data.setUint64(eocd + 64, eocd, Endian.little);
      data.setUint32(eocd + 72, 1, Endian.little);
      await file.writeAsBytes(bytes, flush: true);
      await rejectedBeforeArchiveAllocation(file);
    },
  );
}
