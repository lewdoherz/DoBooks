import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'book_details.dart';

/// Strip metadata and keep a bounded thumbnail. Never persist picker paths.
Future<Uint8List> prepareCover(Stream<List<int>> input) async {
  const tooLarge = FormatException(
    'Choose an image under 16 MiB and 32 megapixels.',
  );
  final data = BytesBuilder(copy: false);
  await for (final chunk in input) {
    if (data.length + chunk.length > 16 * 1024 * 1024) throw tooLarge;
    data.add(chunk);
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(data.takeBytes());
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final width = descriptor.width, height = descriptor.height;
      if (width <= 0 ||
          height <= 0 ||
          width * height > 32000000 ||
          width > 16384 ||
          height > 16384) {
        throw tooLarge;
      }
      var scale = math.min(1.0, math.min(480 / width, 720 / height));
      for (var i = 0; i < 5; i++) {
        final codec = await descriptor.instantiateCodec(
          targetWidth: math.max(1, (width * scale).floor()),
          targetHeight: math.max(1, (height * scale).floor()),
        );
        try {
          final image = (await codec.getNextFrame()).image;
          try {
            final raw = await image.toByteData(format: ui.ImageByteFormat.png);
            if (raw != null) {
              final bytes = Uint8List.sublistView(raw);
              if (BookDetails.validCover(bytes)) return bytes;
            }
          } finally {
            image.dispose();
          }
        } finally {
          codec.dispose();
        }
        scale *= .75;
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
  throw const FormatException('Cannot prepare the cover. Try a smaller image.');
}
