import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 大体积 assets 通过原生流式复制，避免 Dart 堆 OOM 闪退。
class AssetFileCopier {
  AssetFileCopier._();

  static const _channel = MethodChannel('com.eastseer.teleprompter/asset_copy');
  static const int largeFileThreshold = 4 * 1024 * 1024;

  static Future<bool> copyToFile({
    required String assetPath,
    required String destPath,
    required int minSizeBytes,
  }) async {
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final ok = await _channel.invokeMethod<bool>('copyAsset', {
          'assetPath': assetPath,
          'destPath': destPath,
        });
        if (ok != true) return false;

        final file = File(destPath);
        if (!await file.exists()) return false;
        return await file.length() >= minSizeBytes;
      } on PlatformException catch (e) {
        debugPrint('原生复制 asset 失败: $e');
        return false;
      }
    }

    return _copyWithRootBundle(
      assetPath: assetPath,
      destPath: destPath,
      minSizeBytes: minSizeBytes,
    );
  }

  static Future<bool> assetExists(String assetPath) async {
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final exists = await _channel.invokeMethod<bool>('assetExists', {
          'assetPath': assetPath,
        });
        return exists == true;
      } on PlatformException {
        return false;
      }
    }

    try {
      await rootBundle.load(assetPath);
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _copyWithRootBundle({
    required String assetPath,
    required String destPath,
    required int minSizeBytes,
  }) async {
    try {
      final data = await rootBundle.load(assetPath);
      if (data.lengthInBytes < minSizeBytes) return false;

      final file = File(destPath);
      if (await file.exists()) {
        await file.delete();
      }

      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      await file.writeAsBytes(bytes, flush: true);
      return await file.length() >= minSizeBytes;
    } catch (e) {
      debugPrint('Dart 复制 asset 失败: $e');
      return false;
    }
  }
}
