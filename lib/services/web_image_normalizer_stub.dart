import 'dart:typed_data';

/// 非Web環境では使われない(呼び出し側がkIsWebで分岐している)が、
/// 条件付きインポートのためにスタブを用意する。
Future<Uint8List?> normalizeImageForWeb(
  Uint8List bytes, {
  required int maxDimension,
  int targetBytes = 220 * 1024,
}) async {
  return null;
}
