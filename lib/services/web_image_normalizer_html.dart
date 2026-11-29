// ignore_for_file: deprecated_member_use, avoid_web_libraries_in_flutter
import 'dart:async';
import 'dart:html' as html;
import 'dart:typed_data';

/// スマホ(特にiPhone)からアップロードした写真がHEIC形式のままだと、
/// Flutter WebのCanvasKit描画では表示できず「読み取れない」状態になる。
/// ブラウザのネイティブ<img>タグ(OSのコーデックでHEICも表示できる)で
/// 一度デコードし、canvasに描き直してJPEGとして書き出すことで、
/// どの環境でも表示できる形式に変換する。
Future<Uint8List?> normalizeImageForWeb(
  Uint8List bytes, {
  required int maxDimension,
  int targetBytes = 220 * 1024,
}) async {
  String? objectUrl;
  try {
    final blob = html.Blob([bytes]);
    objectUrl = html.Url.createObjectUrlFromBlob(blob);

    final image = html.ImageElement(src: objectUrl);
    final loadCompleter = Completer<void>();
    final loadSub = image.onLoad.listen((_) {
      if (!loadCompleter.isCompleted) loadCompleter.complete();
    });
    final errorSub = image.onError.listen((_) {
      if (!loadCompleter.isCompleted) {
        loadCompleter.completeError('画像のデコードに失敗しました');
      }
    });
    try {
      await loadCompleter.future.timeout(const Duration(seconds: 20));
    } finally {
      await loadSub.cancel();
      await errorSub.cancel();
    }

    final naturalWidth = image.naturalWidth;
    final naturalHeight = image.naturalHeight;
    if (naturalWidth <= 0 || naturalHeight <= 0) return null;

    var targetWidth = naturalWidth;
    var targetHeight = naturalHeight;
    if (targetWidth > maxDimension || targetHeight > maxDimension) {
      final scale = targetWidth >= targetHeight
          ? maxDimension / targetWidth
          : maxDimension / targetHeight;
      targetWidth = (targetWidth * scale).round();
      targetHeight = (targetHeight * scale).round();
    }

    final canvas = html.CanvasElement(width: targetWidth, height: targetHeight);
    final ctx = canvas.context2D;
    ctx.fillStyle = '#FFFFFF';
    ctx.fillRect(0, 0, targetWidth, targetHeight);
    ctx.drawImageScaled(image, 0, 0, targetWidth, targetHeight);

    var result = await _encodeCanvas(canvas, 0.8);
    if (result != null && result.lengthInBytes > targetBytes) {
      final lower = await _encodeCanvas(canvas, 0.6);
      if (lower != null) result = lower;
    }
    return result;
  } catch (_) {
    return null;
  } finally {
    if (objectUrl != null) html.Url.revokeObjectUrl(objectUrl);
  }
}

Future<Uint8List?> _encodeCanvas(html.CanvasElement canvas, num quality) async {
  try {
    final blob = await canvas.toBlob('image/jpeg', quality);
    final reader = html.FileReader();
    final completer = Completer<Uint8List>();
    reader.onLoadEnd.listen((_) {
      final result = reader.result;
      if (result is ByteBuffer) {
        completer.complete(result.asUint8List());
      } else {
        completer.completeError('画像の書き出しに失敗しました');
      }
    });
    reader.onError.listen((_) {
      if (!completer.isCompleted) {
        completer.completeError('画像の書き出しに失敗しました');
      }
    });
    reader.readAsArrayBuffer(blob);
    return await completer.future.timeout(const Duration(seconds: 20));
  } catch (_) {
    return null;
  }
}
