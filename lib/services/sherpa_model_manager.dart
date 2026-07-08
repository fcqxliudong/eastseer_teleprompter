import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'asset_file_copier.dart';

enum SherpaModelStatus {
  ready,
  missing,
  incomplete,
  preparing,
}

class SherpaModelPaths {
  const SherpaModelPaths({
    required this.encoder,
    required this.decoder,
    required this.joiner,
    required this.tokens,
  });

  final String encoder;
  final String decoder;
  final String joiner;
  final String tokens;
}

class SherpaModelFileSpec {
  const SherpaModelFileSpec({
    required this.name,
    required this.minSizeBytes,
  });

  final String name;
  final int minSizeBytes;

  factory SherpaModelFileSpec.fromJson(Map<String, dynamic> json) {
    return SherpaModelFileSpec(
      name: json['name'] as String,
      minSizeBytes: json['minSizeBytes'] as int? ?? 1,
    );
  }
}

class SherpaModelManifest {
  const SherpaModelManifest({
    required this.version,
    required this.packageUrl,
    required this.encoder,
    required this.decoder,
    required this.joiner,
    required this.tokens,
    required this.files,
  });

  final String version;
  final String packageUrl;
  final String encoder;
  final String decoder;
  final String joiner;
  final String tokens;
  final List<SherpaModelFileSpec> files;

  factory SherpaModelManifest.fromJson(Map<String, dynamic> json) {
    return SherpaModelManifest(
      version: json['version'] as String? ?? 'unknown',
      packageUrl: json['packageUrl'] as String? ?? '',
      encoder: json['encoder'] as String? ?? 'encoder.int8.onnx',
      decoder: json['decoder'] as String? ?? 'decoder.onnx',
      joiner: json['joiner'] as String? ?? 'joiner.int8.onnx',
      tokens: json['tokens'] as String? ?? 'tokens.txt',
      files: (json['files'] as List<dynamic>? ?? const [])
          .map((item) => SherpaModelFileSpec.fromJson(item as Map<String, dynamic>))
          .toList(),
    );
  }
}

typedef SherpaDownloadProgress = void Function(double progress, String message);

class SherpaModelManager {
  SherpaModelManager._();

  static final SherpaModelManager instance = SherpaModelManager._();

  static const _manifestAsset = 'assets/sherpa/model_manifest.json';
  static const _modelFolderName = 'sherpa_model';

  SherpaModelManifest? _manifest;
  String? _modelDir;
  bool _isPreparing = false;

  Future<String> getModelDir() async {
    if (_modelDir != null) return _modelDir!;

    final appDir = await getApplicationDocumentsDirectory();
    _modelDir = '${appDir.path}/$_modelFolderName';
    return _modelDir!;
  }

  Future<SherpaModelManifest> loadManifest() async {
    if (_manifest != null) return _manifest!;

    final raw = await rootBundle.loadString(_manifestAsset);
    _manifest = SherpaModelManifest.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
    );
    return _manifest!;
  }

  Future<SherpaModelPaths> getModelPaths() async {
    final manifest = await loadManifest();
    final dir = await getModelDir();
    return SherpaModelPaths(
      encoder: '$dir/${manifest.encoder}',
      decoder: '$dir/${manifest.decoder}',
      joiner: '$dir/${manifest.joiner}',
      tokens: '$dir/${manifest.tokens}',
    );
  }

  Future<bool> _isVersionCurrent() async {
    final manifest = await loadManifest();
    final versionFile = File('${await getModelDir()}/model_version.json');
    if (!await versionFile.exists()) return false;

    try {
      final data = jsonDecode(await versionFile.readAsString()) as Map<String, dynamic>;
      return data['version'] == manifest.version;
    } catch (_) {
      return false;
    }
  }

  Future<void> _clearCachedModel() async {
    final dir = Directory(await getModelDir());
    if (await dir.exists()) {
      await for (final entity in dir.list()) {
        await entity.delete(recursive: true);
      }
    }
  }

  Future<List<String>> _missingFilesInDir() async {
    final manifest = await loadManifest();
    final dir = await getModelDir();
    final missing = <String>[];

    for (final spec in manifest.files) {
      final file = File('$dir/${spec.name}');
      if (!await file.exists()) {
        missing.add(spec.name);
        continue;
      }
      final size = await file.length();
      if (size < spec.minSizeBytes) {
        missing.add(spec.name);
      }
    }

    return missing;
  }

  Future<List<String>> missingFiles() async {
    if (!await _isVersionCurrent()) {
      return (await loadManifest()).files.map((file) => file.name).toList();
    }
    return _missingFilesInDir();
  }

  Future<SherpaModelStatus> getStatus() async {
    if (_isPreparing) return SherpaModelStatus.preparing;

    final missing = await _missingFilesInDir();
    if (missing.isEmpty && await _isVersionCurrent()) {
      return SherpaModelStatus.ready;
    }

    if (await _hasBundledAssets()) {
      return SherpaModelStatus.missing;
    }

    final dir = await getModelDir();
    var anyExists = false;
    final manifest = await loadManifest();
    for (final spec in manifest.files) {
      if (await File('$dir/${spec.name}').exists()) {
        anyExists = true;
        break;
      }
    }

    return anyExists ? SherpaModelStatus.incomplete : SherpaModelStatus.missing;
  }

  Future<bool> _hasBundledAssets() async {
    final manifest = await loadManifest();
    try {
      for (final spec in manifest.files) {
        final exists = await AssetFileCopier.assetExists(
          'assets/sherpa/${spec.name}',
        );
        if (!exists) return false;
      }
      return true;
    } catch (e) {
      debugPrint('安装包内模型检查失败: $e');
      return false;
    }
  }

  Future<bool> ensureReady({SherpaDownloadProgress? onProgress}) async {
    if (_isPreparing) {
      while (_isPreparing) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      return (await _missingFilesInDir()).isEmpty && await _isVersionCurrent();
    }

    _isPreparing = true;
    try {
      if (!await _isVersionCurrent()) {
        onProgress?.call(0.01, '检测到新模型版本，正在更新...');
        await _clearCachedModel();
      }

      var missing = await _missingFilesInDir();
      if (missing.isEmpty && await _isVersionCurrent()) {
        return true;
      }

      onProgress?.call(0.02, '正在从安装包释放离线模型...');
      final copiedFromAssets = await _copyBundledAssets(onProgress: onProgress);
      if (copiedFromAssets) {
        missing = await _missingFilesInDir();
        if (missing.isEmpty) {
          onProgress?.call(1.0, '离线模型已就绪');
          return true;
        }
      }

      onProgress?.call(0.65, '安装包释放未完成，尝试在线下载...');
      return _downloadPackage(onProgress: onProgress);
    } finally {
      _isPreparing = false;
    }
  }

  Future<bool> _copyAssetToFile(
    SherpaModelFileSpec spec,
    File target,
    SherpaDownloadProgress? onProgress,
  ) async {
    onProgress?.call(0.05, '正在释放 ${spec.name}...');

    final assetPath = 'assets/sherpa/${spec.name}';
    final useNativeCopy = Platform.isAndroid ||
        Platform.isIOS ||
        spec.minSizeBytes >= AssetFileCopier.largeFileThreshold;

    if (useNativeCopy) {
      return AssetFileCopier.copyToFile(
        assetPath: assetPath,
        destPath: target.path,
        minSizeBytes: spec.minSizeBytes,
      );
    }

    try {
      final data = await rootBundle.load(assetPath);
      if (data.lengthInBytes < spec.minSizeBytes) {
        debugPrint('${spec.name} 在安装包中体积异常: ${data.lengthInBytes}');
        return false;
      }

      if (await target.exists()) {
        await target.delete();
      }

      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      await target.writeAsBytes(bytes, flush: true);

      final size = await target.length();
      return size >= spec.minSizeBytes;
    } catch (e, stack) {
      debugPrint('释放 ${spec.name} 失败: $e');
      debugPrint('$stack');
      return false;
    }
  }

  List<SherpaModelFileSpec> _sortedCopyOrder(List<SherpaModelFileSpec> files) {
    final sorted = List<SherpaModelFileSpec>.from(files);
    sorted.sort((a, b) => a.minSizeBytes.compareTo(b.minSizeBytes));
    return sorted;
  }

  Future<bool> _copyBundledAssets({SherpaDownloadProgress? onProgress}) async {
    final manifest = await loadManifest();
    final dir = await getModelDir();
    final dirFile = Directory(dir);
    if (!await dirFile.exists()) {
      await dirFile.create(recursive: true);
    }

    for (final spec in _sortedCopyOrder(manifest.files)) {
      final target = File('$dir/${spec.name}');
      if (await target.exists() && await target.length() >= spec.minSizeBytes) {
        continue;
      }

      final copied = await _copyAssetToFile(spec, target, onProgress);
      if (!copied) {
        return false;
      }
    }

    await _writeVersionFile(manifest.version);
    return true;
  }

  Future<bool> _downloadPackage({SherpaDownloadProgress? onProgress}) async {
    final manifest = await loadManifest();
    if (manifest.packageUrl.isEmpty) {
      onProgress?.call(0, '未配置模型下载地址');
      return false;
    }

    final dir = await getModelDir();
    final dirFile = Directory(dir);
    if (!await dirFile.exists()) {
      await dirFile.create(recursive: true);
    }

    try {
      onProgress?.call(0.08, '正在连接模型服务器...');
      final request = http.Request('GET', Uri.parse(manifest.packageUrl));
      final response = await request.send();

      if (response.statusCode != 200) {
        onProgress?.call(0, '下载失败: HTTP ${response.statusCode}');
        return false;
      }

      final totalBytes = response.contentLength ?? 0;
      final tempFile = File('$dir/_download.tmp');
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
      final sink = tempFile.openWrite();
      var received = 0;

      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (totalBytes > 0) {
          final ratio = 0.1 + (received / totalBytes) * 0.55;
          onProgress?.call(
            ratio,
            '下载模型 ${(received / 1024 / 1024).toStringAsFixed(1)} MB',
          );
        }
      }
      await sink.close();

      onProgress?.call(0.7, '解压模型文件...');
      late final List<int> decompressed;
      try {
        final compressed = await tempFile.readAsBytes();
        await tempFile.delete();
        decompressed = BZip2Decoder().decodeBytes(compressed);
      } catch (e) {
        debugPrint('模型解压失败(可能内存不足): $e');
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
        onProgress?.call(0, '解压失败，请关闭其他应用后重试');
        return false;
      }

      final archive = TarDecoder().decodeBytes(decompressed);

      final requiredNames = manifest.files.map((f) => f.name).toSet();

      for (final entry in archive) {
        if (entry.isFile) {
          final fileName = entry.name.split('/').last;
          if (requiredNames.contains(fileName)) {
            final target = File('$dir/$fileName');
            await target.writeAsBytes(entry.content as List<int>);
            onProgress?.call(0.85, '已解压 $fileName');
          }
        }
      }

      await _writeVersionFile(manifest.version);

      final stillMissing = await _missingFilesInDir();
      if (stillMissing.isNotEmpty) {
        onProgress?.call(
          0,
          '模型不完整，缺少: ${stillMissing.join(', ')}',
        );
        return false;
      }

      onProgress?.call(1.0, '离线模型已就绪');
      return true;
    } catch (e) {
      debugPrint('下载离线模型失败: $e');
      onProgress?.call(0, '下载失败: $e');
      return false;
    }
  }

  Future<void> _writeVersionFile(String version) async {
    final dir = await getModelDir();
    final versionFile = File('$dir/model_version.json');
    await versionFile.writeAsString(jsonEncode({'version': version}));
  }

  Future<String> statusMessage() async {
    final status = await getStatus();
    switch (status) {
      case SherpaModelStatus.ready:
        final manifest = await loadManifest();
        return '离线模型已就绪 (${manifest.version})';
      case SherpaModelStatus.preparing:
        return '正在从安装包释放离线模型...';
      case SherpaModelStatus.missing:
        if (await _hasBundledAssets()) {
          return '模型已打包进安装包，首次使用将自动释放（约 160MB）';
        }
        return '离线模型未安装，需下载约 130MB';
      case SherpaModelStatus.incomplete:
        final missing = await _missingFilesInDir();
        if (missing.isEmpty) {
          return '离线模型版本不匹配，正在等待更新...';
        }
        return '离线模型不完整，缺少: ${missing.join(', ')}';
    }
  }
}
