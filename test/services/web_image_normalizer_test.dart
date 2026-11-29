@TestOn('chrome')
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:zaiki_app/services/web_image_normalizer.dart';

Uint8List _encodeTestPng(int width, int height) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(200, 120, 40));
  return Uint8List.fromList(img.encodePng(image));
}

void main() {
  test('normalizeImageForWeb produces a decodable JPEG, resized to fit', () async {
    final source = _encodeTestPng(2000, 1000);

    final normalized = await normalizeImageForWeb(
      source,
      maxDimension: 800,
      targetBytes: 220 * 1024,
    );

    expect(normalized, isNotNull);
    final decoded = img.decodeImage(normalized!);
    expect(decoded, isNotNull);
    expect(decoded!.width, lessThanOrEqualTo(800));
    expect(decoded.height, lessThanOrEqualTo(800));
  });

  test('normalizeImageForWeb returns null for unreadable bytes', () async {
    final result = await normalizeImageForWeb(
      Uint8List.fromList([1, 2, 3, 4, 5]),
      maxDimension: 800,
    );
    expect(result, isNull);
  });
}
