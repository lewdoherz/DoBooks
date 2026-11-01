import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:audiosubs_reader/package_bounds.dart';
import 'package:flutter_test/flutter_test.dart';

class _Local {
  final String name;
  final Uint8List data, extra;
  _Local(this.name, List<int> data, [List<int> extra = const []])
    : data = Uint8List.fromList(data),
      extra = Uint8List.fromList(extra);
}

Uint8List _localBytes(_Local entry) {
  final name = utf8.encode(entry.name);
  final bytes = Uint8List(
    30 + name.length + entry.extra.length + entry.data.length,
  );
  final fields = ByteData.sublistView(bytes);
  fields.setUint32(0, 0x04034b50, Endian.little);
  fields.setUint16(4, 20, Endian.little);
  fields.setUint32(14, getCrc32(entry.data), Endian.little);
  fields.setUint32(18, entry.data.length, Endian.little);
  fields.setUint32(22, entry.data.length, Endian.little);
  fields.setUint16(26, name.length, Endian.little);
  fields.setUint16(28, entry.extra.length, Endian.little);
  bytes.setAll(30, name);
  bytes.setAll(30 + name.length, entry.extra);
  bytes.setAll(30 + name.length + entry.extra.length, entry.data);
  return bytes;
}

Uint8List _centralBytes(_Local entry, int localOffset) {
  final name = utf8.encode(entry.name);
  final bytes = Uint8List(46 + name.length);
  final fields = ByteData.sublistView(bytes);
  fields.setUint32(0, 0x02014b50, Endian.little);
  fields.setUint16(4, 20, Endian.little);
  fields.setUint16(6, 20, Endian.little);
  fields.setUint32(16, getCrc32(entry.data), Endian.little);
  fields.setUint32(20, entry.data.length, Endian.little);
  fields.setUint32(24, entry.data.length, Endian.little);
  fields.setUint16(28, name.length, Endian.little);
  fields.setUint32(38, 0x1a4 << 16, Endian.little);
  fields.setUint32(42, localOffset, Endian.little);
  bytes.setAll(46, name);
  return bytes;
}

Uint8List _archive(
  List<_Local> entries, {
  List<int>? offsets,
  Uint8List? localBytes,
  bool zip64 = false,
  bool sentinels = false,
  int? zip64Size,
  int? count,
  List<int> comment = const [],
}) {
  final output = BytesBuilder(copy: false);
  final positions = <int>[];
  if (localBytes == null) {
    for (final entry in entries) {
      positions.add(output.length);
      output.add(_localBytes(entry));
    }
  } else {
    output.add(localBytes);
  }
  final directoryOffset = output.length;
  for (var index = 0; index < entries.length; index++) {
    output.add(
      _centralBytes(entries[index], offsets?[index] ?? positions[index]),
    );
  }
  final directorySize = output.length - directoryOffset;
  if (zip64) {
    final zip64Offset = output.length;
    final record = ByteData(56);
    record.setUint32(0, 0x06064b50, Endian.little);
    record.setUint64(4, 44, Endian.little);
    record.setUint16(12, 45, Endian.little);
    record.setUint16(14, 45, Endian.little);
    record.setUint64(24, entries.length, Endian.little);
    record.setUint64(32, entries.length, Endian.little);
    record.setUint64(40, zip64Size ?? directorySize, Endian.little);
    record.setUint64(48, directoryOffset, Endian.little);
    output.add(record.buffer.asUint8List());
    final locator = ByteData(20);
    locator.setUint32(0, 0x07064b50, Endian.little);
    locator.setUint64(8, zip64Offset, Endian.little);
    locator.setUint32(16, 1, Endian.little);
    output.add(locator.buffer.asUint8List());
  }
  final eocd = ByteData(22);
  eocd.setUint32(0, 0x06054b50, Endian.little);
  eocd.setUint16(
    8,
    sentinels ? 0xffff : count ?? entries.length,
    Endian.little,
  );
  eocd.setUint16(
    10,
    sentinels ? 0xffff : count ?? entries.length,
    Endian.little,
  );
  eocd.setUint32(12, sentinels ? 0xffffffff : directorySize, Endian.little);
  eocd.setUint32(16, sentinels ? 0xffffffff : directoryOffset, Endian.little);
  eocd.setUint16(20, comment.length, Endian.little);
  output.add(eocd.buffer.asUint8List());
  output.add(comment);
  return output.takeBytes();
}

void main() {
  late Directory temporary;
  late File file;
  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('zip-bounds-');
    file = File('${temporary.path}/fixture.zip');
  });
  tearDown(() => temporary.delete(recursive: true));

  Future<void> reject(Uint8List bytes) async {
    // All adversarial examples are small structural records, not exhaustion payloads.
    expect(bytes.length, lessThan(4096));
    await file.writeAsBytes(bytes);
    await expectLater(boundPackageDirectory(file), throwsFormatException);
  }

  test('ordinary ZIP, comments and both ZIP64 EOCD encodings agree with the parser', () async {
    final entries = [
      _Local('a', [1, 2, 3]),
      _Local('b', [4]),
    ];
    for (final bytes in [
      _archive(entries),
      _archive(entries, comment: utf8.encode('ordinary desktop comment')),
      _archive(entries, zip64: true),
      _archive(entries, zip64: true, sentinels: true),
    ]) {
      await file.writeAsBytes(bytes);
      await boundPackageDirectory(file);
      final input = InputFileStream(file.path);
      try {
        final directory = ZipDirectory()..read(input);
        expect(directory.totalCentralDirectoryEntries, 2);
        expect(directory.fileHeaders.map((header) => header.filename), [
          'a',
          'b',
        ]);
      } finally {
        input.closeSync();
      }
    }
  });

  test(
    'ZIP64 locator overrides a non-sentinel classic EOCD before allocation',
    () async {
      await reject(
        _archive(
          [
            _Local('a', [1]),
          ],
          zip64: true,
          zip64Size: 17 * 1024 * 1024,
        ),
      );
    },
  );

  test(
    'EOCD signature inside a comment cannot select an unexamined directory',
    () async {
      final fake = ByteData(26)..setUint32(0, 0x06054b50, Endian.little);
      // Its own comment length is zero, so only the outer EOCD ends at EOF.
      // archive's raw-signature search nevertheless selects this inner record.
      await reject(
        _archive([_Local('a', [])], comment: fake.buffer.asUint8List()),
      );
    },
  );

  test('two EOF-compatible EOCD interpretations are rejected', () async {
    final fake = ByteData(22)..setUint32(0, 0x06054b50, Endian.little);
    await reject(
      _archive([_Local('a', [])], comment: fake.buffer.asUint8List()),
    );
  });

  test(
    'a short trailing comment signature cannot confuse pinned TV search',
    () async {
      final fake = ByteData(10)..setUint32(0, 0x06054b50, Endian.little);
      await reject(
        _archive([_Local('a', [])], comment: fake.buffer.asUint8List()),
      );
    },
  );

  test('repeated local offsets are rejected before repeated extra-field allocation', () async {
    final extra = ByteData(132)
      ..setUint16(0, 0x1234, Endian.little)
      ..setUint16(2, 128, Endian.little);
    final entry = _Local('a', [1], extra.buffer.asUint8List());
    await reject(
      _archive(
        [entry, entry, entry],
        offsets: [0, 0, 0],
        localBytes: _localBytes(entry),
      ),
    );
  });

  test(
    'distinct local records may not overlap another entry payload',
    () async {
      final inner = _Local('b', []);
      final outer = _Local('a', _localBytes(inner));
      await reject(
        _archive(
          [outer, inner],
          offsets: [0, 31],
          localBytes: _localBytes(outer),
        ),
      );
    },
  );

  test(
    'central size cannot hide extra records behind a smaller advertised count',
    () async {
      await reject(_archive([_Local('a', []), _Local('b', [])], count: 1));
    },
  );

  test(
    'local variable lengths cannot reach into the central directory',
    () async {
      final bytes = _archive([_Local('a', [])]);
      ByteData.sublistView(bytes).setUint16(28, 65535, Endian.little);
      await reject(bytes);
    },
  );
}
