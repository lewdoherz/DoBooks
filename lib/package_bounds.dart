import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

const _metadataLimit = 16 * 1024 * 1024;
const _recordLimit = 100000;
const _eocdSignature = 0x06054b50;

Never _invalid() =>
    throw const FormatException('Invalid or unbounded ZIP records.');

int _end(int offset, int size, int limit) {
  if (offset < 0 || size < 0 || offset > limit || size > limit - offset) {
    _invalid();
  }
  return offset + size;
}

Future<Uint8List> _readAt(
  RandomAccessFile file,
  int offset,
  int size,
  int limit,
) async {
  _end(offset, size, limit);
  // Only fixed records, the bounded EOCD search window, or one name/extra pair.
  if (size > 131070) _invalid();
  await file.setPosition(offset);
  final bytes = await file.read(size);
  if (bytes.length != size) _invalid();
  return bytes;
}

class _ZipFields {
  int uncompressed, compressed, offset, disk;
  bool zip64 = false;
  _ZipFields(this.uncompressed, this.compressed, this.offset, this.disk);
}

_ZipFields _extra(Uint8List bytes, _ZipFields fields) {
  final data = ByteData.sublistView(bytes);
  var position = 0;
  while (position < bytes.length) {
    if (bytes.length - position < 4) _invalid();
    final id = data.getUint16(position, Endian.little);
    final size = data.getUint16(position + 2, Endian.little);
    position += 4;
    final end = _end(position, size, bytes.length);
    if (id == 1) {
      if (fields.zip64) _invalid();
      fields.zip64 = true;
      var at = position;
      int read64() {
        _end(at, 8, end);
        final value = data.getUint64(at, Endian.little);
        at += 8;
        if (value < 0) _invalid();
        return value;
      }

      if (fields.uncompressed == 0xffffffff) fields.uncompressed = read64();
      if (fields.compressed == 0xffffffff) fields.compressed = read64();
      if (fields.offset == 0xffffffff) fields.offset = read64();
      if (fields.disk == 0xffff) {
        _end(at, 4, end);
        fields.disk = data.getUint32(at, Endian.little);
      }
    }
    position = end;
  }
  if (!fields.zip64 &&
      (fields.uncompressed == 0xffffffff ||
          fields.compressed == 0xffffffff ||
          fields.offset == 0xffffffff ||
          fields.disk == 0xffff)) {
    _invalid();
  }
  return fields;
}

class _Span {
  final int start, end;
  const _Span(this.start, this.end);
}

/// Validates every allocation-driving ZIP record before archive's parser runs.
///
/// Both pinned archive versions search backwards for a raw EOCD signature and
/// honor a preceding ZIP64 locator even without classic EOCD sentinel values.
/// An EOCD-like signature inside its comment is therefore rejected, rather than
/// allowing the preflight and either parser to select different directories.
/// Returns the data offset of each stored entry keyed by local header offset.
/// Only fully checked, non-overlapping spans can be used for byte serving.
Future<Map<int, int>> boundPackageDirectory(File source) async {
  final file = await source.open();
  try {
    final length = await file.length();
    if (length < 22) _invalid();
    final window = min(length, 65557);
    final tail = await _readAt(file, length - window, window, length);
    final tailData = ByteData.sublistView(tail);
    var selected = -1;
    var lastSignature = -1;
    for (var index = 0; index + 4 <= tail.length; index++) {
      if (tailData.getUint32(index, Endian.little) != _eocdSignature) continue;
      lastSignature = index;
      if (index + 22 <= tail.length &&
          index + 22 + tailData.getUint16(index + 20, Endian.little) ==
              tail.length) {
        if (selected != -1) _invalid();
        selected = index;
      }
    }
    if (selected < 0 || lastSignature != selected) _invalid();
    final eocdOffset = length - window + selected;
    // archive 4.0.x skips three bytes between reverse-search chunks. Require
    // the chosen EOCD to be visible to that parser as well as archive 4.5.x.
    final searchLength = length - 4;
    final chunkSize = min(searchLength, 1024);
    var chunkStart = searchLength - chunkSize;
    while (chunkStart > eocdOffset) {
      chunkStart = chunkStart > 0 && chunkStart < chunkSize
          ? 0
          : chunkStart - chunkSize;
    }
    if (chunkStart < 0 || eocdOffset > chunkStart + chunkSize - 4) _invalid();

    final eocd = ByteData.sublistView(tail, selected, selected + 22);
    var disk = eocd.getUint16(4, Endian.little);
    var startDisk = eocd.getUint16(6, Endian.little);
    var onDisk = eocd.getUint16(8, Endian.little);
    var count = eocd.getUint16(10, Endian.little);
    var directorySize = eocd.getUint32(12, Endian.little);
    var directoryOffset = eocd.getUint32(16, Endian.little);
    var directoryLimit = eocdOffset;
    var metadata = eocd.getUint16(20, Endian.little);
    var hasZip64 = false;
    if (eocdOffset >= 20) {
      final locator = ByteData.sublistView(
        await _readAt(file, eocdOffset - 20, 20, length),
      );
      if (locator.getUint32(0, Endian.little) == 0x07064b50) {
        hasZip64 = true;
        if (locator.getUint32(4, Endian.little) != 0 ||
            locator.getUint32(16, Endian.little) != 1) {
          _invalid();
        }
        final recordOffset = locator.getUint64(8, Endian.little);
        final record = ByteData.sublistView(
          await _readAt(file, recordOffset, 56, eocdOffset - 20),
        );
        if (record.getUint32(0, Endian.little) != 0x06064b50) _invalid();
        final recordSize = record.getUint64(4, Endian.little);
        if (recordSize < 44 ||
            recordSize > _metadataLimit ||
            _end(recordOffset, recordSize + 12, eocdOffset - 20) !=
                eocdOffset - 20) {
          _invalid();
        }
        metadata += recordSize + 12 + 20;
        disk = record.getUint32(16, Endian.little);
        startDisk = record.getUint32(20, Endian.little);
        onDisk = record.getUint64(24, Endian.little);
        count = record.getUint64(32, Endian.little);
        directorySize = record.getUint64(40, Endian.little);
        directoryOffset = record.getUint64(48, Endian.little);
        directoryLimit = recordOffset;
      }
    }
    if (!hasZip64 &&
        (count == 0xffff ||
            onDisk == 0xffff ||
            directorySize == 0xffffffff ||
            directoryOffset == 0xffffffff)) {
      _invalid();
    }
    if (disk != 0 ||
        startDisk != 0 ||
        count <= 0 ||
        count > _recordLimit ||
        onDisk != count ||
        directorySize <= 0 ||
        directorySize > _metadataLimit) {
      _invalid();
    }
    final directoryEnd = _end(directoryOffset, directorySize, directoryLimit);
    metadata += directorySize;
    if (metadata > _metadataLimit) _invalid();

    var position = directoryOffset;
    final offsets = <int>{};
    final spans = <_Span>[];
    final storedOffsets = <int, int>{};
    for (var index = 0; index < count; index++) {
      final central = ByteData.sublistView(
        await _readAt(file, position, 46, directoryEnd),
      );
      if (central.getUint32(0, Endian.little) != 0x02014b50) _invalid();
      final flags = central.getUint16(8, Endian.little);
      final method = central.getUint16(10, Endian.little);
      if ((flags & 1) != 0 || (method != 0 && method != 8 && method != 12)) {
        _invalid();
      }
      final nameLength = central.getUint16(28, Endian.little);
      final extraLength = central.getUint16(30, Endian.little);
      final commentLength = central.getUint16(32, Endian.little);
      final next = _end(
        position,
        46 + nameLength + extraLength + commentLength,
        directoryEnd,
      );
      final centralVariable = await _readAt(
        file,
        position + 46,
        nameLength + extraLength,
        directoryEnd,
      );
      final fields = _extra(
        Uint8List.sublistView(centralVariable, nameLength),
        _ZipFields(
          central.getUint32(24, Endian.little),
          central.getUint32(20, Endian.little),
          central.getUint32(42, Endian.little),
          central.getUint16(34, Endian.little),
        ),
      );
      if (fields.disk != 0 || !offsets.add(fields.offset)) _invalid();
      final local = ByteData.sublistView(
        await _readAt(file, fields.offset, 30, directoryOffset),
      );
      if (local.getUint32(0, Endian.little) != 0x04034b50 ||
          local.getUint16(6, Endian.little) != flags ||
          local.getUint16(8, Endian.little) != method) {
        _invalid();
      }
      final localNameLength = local.getUint16(26, Endian.little);
      final localExtraLength = local.getUint16(28, Endian.little);
      metadata += 30 + localNameLength + localExtraLength;
      if (metadata > _metadataLimit ||
          nameLength == 0 ||
          localNameLength != nameLength) {
        _invalid();
      }
      final dataOffset = _end(
        fields.offset,
        30 + localNameLength + localExtraLength,
        directoryOffset,
      );
      final localVariable = await _readAt(
        file,
        fields.offset + 30,
        localNameLength + localExtraLength,
        directoryOffset,
      );
      for (var byte = 0; byte < nameLength; byte++) {
        if (centralVariable[byte] != localVariable[byte]) _invalid();
      }
      final localFields = _extra(
        Uint8List.sublistView(localVariable, localNameLength),
        _ZipFields(
          local.getUint32(22, Endian.little),
          local.getUint32(18, Endian.little),
          0,
          0,
        ),
      );
      var end = _end(dataOffset, fields.compressed, directoryOffset);
      if (method == 0) {
        if (fields.compressed != fields.uncompressed) _invalid();
        storedOffsets[fields.offset] = dataOffset;
      }
      final crc = central.getUint32(16, Endian.little);
      if ((flags & 8) != 0) {
        final first = ByteData.sublistView(
          await _readAt(file, end, 4, directoryOffset),
        );
        final signed = first.getUint32(0, Endian.little) == 0x08074b50;
        final wide = localFields.zip64;
        final descriptorSize = (signed ? 4 : 0) + 4 + (wide ? 16 : 8);
        final descriptor = ByteData.sublistView(
          await _readAt(file, end, descriptorSize, directoryOffset),
        );
        final at = signed ? 4 : 0;
        final compressed = wide
            ? descriptor.getUint64(at + 4, Endian.little)
            : descriptor.getUint32(at + 4, Endian.little);
        final uncompressed = wide
            ? descriptor.getUint64(at + 12, Endian.little)
            : descriptor.getUint32(at + 8, Endian.little);
        if (descriptor.getUint32(at, Endian.little) != crc ||
            compressed != fields.compressed ||
            uncompressed != fields.uncompressed) {
          _invalid();
        }
        end += descriptorSize;
      } else if (local.getUint32(14, Endian.little) != crc ||
          localFields.compressed != fields.compressed ||
          localFields.uncompressed != fields.uncompressed) {
        _invalid();
      }
      spans.add(_Span(fields.offset, end));
      position = next;
    }
    // The dependency walks by size, not the advertised count; no unexamined
    // central records may remain after the count-controlled preflight.
    if (position != directoryEnd) _invalid();
    spans.sort((a, b) => a.start.compareTo(b.start));
    for (var index = 1; index < spans.length; index++) {
      if (spans[index].start < spans[index - 1].end) _invalid();
    }
    return storedOffsets;
  } finally {
    await file.close();
  }
}
