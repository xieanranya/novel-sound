import 'dart:convert';
import 'dart:typed_data';

/// A comment's source text and the inline artwork returned by its plugin.
class CommentEmoji {
  const CommentEmoji(this.text, this.images);

  final String text;
  final Map<String, Uint8List> images;

  static final tokenPattern = RegExp(r'\[[^\[\]\r\n]{1,32}\]');

  static Map<String, Uint8List> decodeImages(Object? raw) {
    if (raw is! Map) return const {};
    final images = <String, Uint8List>{};
    for (final entry in raw.entries.take(64)) {
      final token = entry.key;
      final encoded = entry.value;
      if (token is! String ||
          tokenPattern.matchAsPrefix(token)?.end != token.length ||
          encoded is! String ||
          encoded.length > 10924) {
        continue;
      }
      try {
        final image = base64Decode(encoded);
        if (_isSmallWebp(image)) images[token] = image;
      } on FormatException {
        // Ignore invalid artwork so the rest of the page remains readable.
      }
    }
    return Map.unmodifiable(images);
  }

  static bool _isSmallWebp(Uint8List image) {
    if (image.length < 30 || image.length > 8192) return false;
    final header = ByteData.sublistView(image);
    if (header.getUint32(0) != 0x52494646 || // RIFF
        header.getUint32(4, Endian.little) + 8 != image.length ||
        header.getUint32(8) != 0x57454250 || // WEBP
        header.getUint32(12) != 0x56503858 || // VP8X
        header.getUint32(16, Endian.little) != 10 ||
        image[20] & 0x02 != 0) {
      return false;
    }
    final width = header.getUint16(24, Endian.little) | (image[26] << 16);
    final height = header.getUint16(27, Endian.little) | (image[29] << 16);
    if (width >= 256 || height >= 256) return false;
    // Validate the bitstream dimensions too, so the canvas header cannot
    // hide a larger frame from the image decoder.
    for (var chunk = 30; chunk + 8 <= image.length;) {
      final type = header.getUint32(chunk);
      final size = header.getUint32(chunk + 4, Endian.little);
      final start = chunk + 8;
      if (size > image.length - start) return false;
      if (type == 0x5650384c && size >= 5 && image[start] == 0x2f) {
        // VP8L
        final bits = header.getUint32(start + 1, Endian.little);
        return (bits & 0x3fff) == width && ((bits >> 14) & 0x3fff) == height;
      }
      if (type == 0x56503820 &&
          size >= 10 && // VP8
          image[start + 3] == 0x9d &&
          image[start + 4] == 0x01 &&
          image[start + 5] == 0x2a) {
        final frameWidth = header.getUint16(start + 6, Endian.little) & 0x3fff;
        final frameHeight = header.getUint16(start + 8, Endian.little) & 0x3fff;
        return frameWidth == width + 1 && frameHeight == height + 1;
      }
      chunk = start + size + (size & 1);
    }
    return false;
  }
}
