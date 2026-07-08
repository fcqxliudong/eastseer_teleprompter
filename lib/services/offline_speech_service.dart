import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;
import 'package:flutter_sound/flutter_sound.dart';
import 'sherpa_model_manager.dart';

/// 离线 Sherpa 识别服务。
///
/// 不使用文稿热词：热词 + beam search 在手机上极易 OOM/卡顿；
/// 文稿对齐由 [ScriptAligner] 负责，识别只需稳定输出文本即可。
class OfflineSpeechService {
  sherpa.OnlineRecognizer? _recognizer;
  sherpa.OnlineStream? _stream;
  FlutterSoundRecorder? _recorder;

  bool _isInitialized = false;
  bool _isListening = false;
  String _lastRecognizedWords = '';
  String _lastError = '';
  StreamSubscription<Uint8List>? _audioStreamSubscription;
  StreamController<Uint8List>? _audioStreamController;
  Timer? _decodeTimer;
  final List<double> _pendingSamples = [];

  static const int _maxTranscriptLength = 80;
  static const int _maxDecodeStepsPerBatch = 6;
  static const int _maxPendingSamples = 16000 * 5;
  static const Duration _decodeInterval = Duration(milliseconds: 120);

  Function(String)? onWordRecognized;
  Function()? onStartDetected;
  Function()? onResumeDetected;
  Function()? onPauseDetected;
  Function()? onStopDetected;
  Function()? onResetDetected;
  Function()? onSessionReset;
  Function(String)? onError;

  bool get isInitialized => _isInitialized;
  bool get isListening => _isListening;
  String get lastError => _lastError;

  /// 保留接口供上层调用；当前不向 Sherpa 注入热词，避免 native 崩溃与卡顿。
  void setScriptHotwords(String script) {
    debugPrint('离线识别: 文稿 ${script.length} 字，热词已禁用（由文稿对齐驱动滚动）');
  }

  Future<bool> initialize() async {
    if (_isInitialized) return true;

    debugPrint('初始化离线语音识别...');

    try {
      final modelReady = await SherpaModelManager.instance.ensureReady(
        onProgress: (progress, message) {
          debugPrint('[模型] ${(progress * 100).toStringAsFixed(0)}% $message');
        },
      );

      if (!modelReady) {
        _lastError = await SherpaModelManager.instance.statusMessage();
        return false;
      }

      final missing = await SherpaModelManager.instance.missingFiles();
      if (missing.isNotEmpty) {
        _lastError = '离线模型文件缺失: ${missing.join(', ')}';
        return false;
      }

      final modelPaths = await SherpaModelManager.instance.getModelPaths();

      sherpa.initBindings();
      debugPrint('sherpa_onnx bindings 初始化完成');

      // 先加载模型，再开麦克风，避免两段高峰内存叠加
      final config = sherpa.OnlineRecognizerConfig(
        model: sherpa.OnlineModelConfig(
          transducer: sherpa.OnlineTransducerModelConfig(
            encoder: modelPaths.encoder,
            decoder: modelPaths.decoder,
            joiner: modelPaths.joiner,
          ),
          tokens: modelPaths.tokens,
          numThreads: 1,
          provider: 'cpu',
          debug: false,
        ),
        decodingMethod: 'greedy_search',
        maxActivePaths: 1,
        enableEndpoint: true,
        rule1MinTrailingSilence: 1.8,
        rule2MinTrailingSilence: 0.9,
        rule3MinUtteranceLength: 12,
      );

      debugPrint('Sherpa 配置: decoding=greedy_search, hotwords=0');

      _recognizer = sherpa.OnlineRecognizer(config);
      debugPrint('Sherpa 识别器创建完成');

      _recorder = FlutterSoundRecorder();
      await _recorder!.openRecorder();
      debugPrint('录音器初始化完成');

      _isInitialized = true;
      _lastError = '';
      debugPrint('离线语音识别初始化成功');
      return true;
    } catch (e, stack) {
      debugPrint('离线语音识别初始化失败: $e');
      debugPrint('Stack: $stack');
      _lastError = '离线语音识别初始化失败: $e';
      _isInitialized = false;
      await _releaseRecognizer();
      return false;
    }
  }

  Future<bool> startListening() async {
    if (!_isInitialized) {
      final success = await initialize();
      if (!success) {
        onError?.call(_lastError.isNotEmpty ? _lastError : '离线语音识别初始化失败');
        return false;
      }
    }

    if (_isListening) return true;

    try {
      _isListening = true;
      _lastRecognizedWords = '';
      _pendingSamples.clear();
      _createStream();

      _audioStreamController = StreamController<Uint8List>();
      _audioStreamSubscription = _audioStreamController!.stream.listen(
        _handleAudioChunk,
        onError: (Object error) {
          debugPrint('音频流错误: $error');
          onError?.call('音频采集错误: $error');
        },
      );

      await _recorder!.startRecorder(
        toStream: _audioStreamController!.sink,
        codec: Codec.pcm16,
        numChannels: 1,
        sampleRate: 16000,
      );

      debugPrint('开始离线语音监听...');
      return true;
    } catch (e) {
      debugPrint('离线语音监听启动失败: $e');
      _isListening = false;
      onError?.call('启动监听失败: $e');
      return false;
    }
  }

  void _createStream() {
    _stream?.free();
    _stream = _recognizer!.createStream();
  }

  void _handleAudioChunk(Uint8List buffer) {
    if (!_isListening) return;

    final samples = _bytesToFloat32(buffer);
    if (samples.isEmpty) return;

    _pendingSamples.addAll(samples);
    if (_pendingSamples.length > _maxPendingSamples) {
      _pendingSamples.removeRange(
        0,
        _pendingSamples.length - _maxPendingSamples,
      );
    }

    if (_decodeTimer?.isActive ?? false) return;
    _decodeTimer = Timer(_decodeInterval, _processPendingAudio);
  }

  void _processPendingAudio() {
    if (!_isListening || _stream == null || _recognizer == null) return;
    if (_pendingSamples.isEmpty) return;

    try {
      final batch = Float32List.fromList(_pendingSamples);
      _pendingSamples.clear();

      _stream!.acceptWaveform(samples: batch, sampleRate: 16000);

      var steps = 0;
      while (_recognizer!.isReady(_stream!) && steps < _maxDecodeStepsPerBatch) {
        _recognizer!.decode(_stream!);
        steps++;
      }

      final words = _recognizer!.getResult(_stream!).text;
      if (words.isNotEmpty && words != _lastRecognizedWords) {
        _processRecognizedWords(words);
      }

      if (_recognizer!.isEndpoint(_stream!)) {
        final finalWords = _recognizer!.getResult(_stream!).text;
        _handleEndpoint(finalWords);
      } else if (_lastRecognizedWords.length >= _maxTranscriptLength) {
        _handleEndpoint(_lastRecognizedWords);
      }
    } catch (e, stack) {
      debugPrint('处理音频数据错误: $e');
      debugPrint('Stack: $stack');
      onError?.call('识别处理错误: $e');
    } finally {
      if (_isListening && _pendingSamples.isNotEmpty) {
        _decodeTimer = Timer(_decodeInterval, _processPendingAudio);
      }
    }
  }

  void _handleEndpoint(String words) {
    if (words.isNotEmpty && words != _lastRecognizedWords) {
      _processRecognizedWords(words);
    }

    _recognizer?.reset(_stream!);
    _lastRecognizedWords = '';
    onSessionReset?.call();
  }

  Float32List _bytesToFloat32(Uint8List bytes) {
    final numSamples = bytes.length ~/ 2;
    if (numSamples == 0) return Float32List(0);

    final samples = Float32List(numSamples);
    final byteData = ByteData.sublistView(bytes);

    for (int i = 0; i < numSamples; i++) {
      final int16Value = byteData.getInt16(i * 2, Endian.little);
      samples[i] = int16Value / 32768.0;
    }

    return samples;
  }

  void _processRecognizedWords(String words) {
    if (_checkExactCommand(words, '开始播放')) {
      onStartDetected?.call();
      _lastRecognizedWords = words;
      return;
    }

    if (_checkExactCommand(words, '继续播放')) {
      onResumeDetected?.call();
      _lastRecognizedWords = words;
      return;
    }

    if (_checkExactCommand(words, '暂停播放')) {
      onPauseDetected?.call();
      _lastRecognizedWords = words;
      return;
    }

    if (_checkExactCommand(words, '停止播放')) {
      onStopDetected?.call();
      _lastRecognizedWords = words;
      return;
    }

    if (_checkExactCommand(words, '重新播放')) {
      onResetDetected?.call();
      _lastRecognizedWords = words;
      return;
    }

    _lastRecognizedWords = words;
    onWordRecognized?.call(words.trim());
  }

  bool _checkExactCommand(String words, String command) {
    final lowerWords = words.toLowerCase().trim();
    final lowerCommand = command.toLowerCase();

    if (lowerWords.endsWith(lowerCommand)) {
      final beforeCommand =
          lowerWords.substring(0, lowerWords.length - lowerCommand.length);
      if (beforeCommand.isEmpty ||
          beforeCommand.endsWith(' ') ||
          beforeCommand.endsWith(',') ||
          beforeCommand.endsWith('.') ||
          beforeCommand.endsWith('，') ||
          beforeCommand.endsWith('。') ||
          beforeCommand.endsWith('！') ||
          beforeCommand.endsWith('？')) {
        return true;
      }
    }

    return false;
  }

  Future<void> stopListening() async {
    debugPrint('停止离线语音监听');
    _isListening = false;

    _decodeTimer?.cancel();
    _decodeTimer = null;
    _pendingSamples.clear();

    await _audioStreamSubscription?.cancel();
    _audioStreamSubscription = null;

    await _audioStreamController?.close();
    _audioStreamController = null;

    if (_recorder != null && _recorder!.isRecording) {
      await _recorder!.stopRecorder();
    }

    _stream?.free();
    _stream = null;
    _lastRecognizedWords = '';
  }

  Future<void> _releaseRecognizer() async {
    _decodeTimer?.cancel();
    _decodeTimer = null;
    _pendingSamples.clear();

    _stream?.free();
    _stream = null;
    _recognizer?.free();
    _recognizer = null;
  }

  Future<void> disposeAsync() async {
    await stopListening();
    await _releaseRecognizer();
    if (_recorder != null) {
      await _recorder!.closeRecorder();
      _recorder = null;
    }
    _isInitialized = false;
  }

  void dispose() {
    unawaited(disposeAsync());
  }
}
