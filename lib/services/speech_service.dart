import 'package:flutter/material.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;

class SpeechService {
  final stt.SpeechToText _speech = stt.SpeechToText();
  bool _isInitialized = false;
  String _lastRecognizedWords = '';
  String _lastError = '';
  String _lastStatus = '';
  bool _callbacksActive = false;
  DateTime _lastListenStart = DateTime.fromMillisecondsSinceEpoch(0);
  static const Duration _minRestartGap = Duration(milliseconds: 400);
  
  Function(String)? onWordRecognized;
  Function()? onStartDetected;
  Function()? onPauseDetected;
  Function()? onStopDetected;
  Function()? onResetDetected;
  Function()? onSpeechEnd;
  Function(String)? onError;

  bool get isInitialized => _isInitialized;
  bool get isListening => _speech.isListening;
  String get lastError => _lastError;
  String get lastStatus => _lastStatus;

  void clearLastError() {
    _lastError = '';
  }

  Future<bool> initialize() async {
    if (_isInitialized) return true;
    
    debugPrint('初始化语音识别...');
    
    try {
      _isInitialized = await _speech.initialize(
        onError: (error) {
          if (!_callbacksActive) return;
          debugPrint('语音识别错误: ${error.errorMsg} - permanent=${error.permanent}');
          if (SpeechService.isBlockingSpeechError(error.errorMsg, error.permanent)) {
            _lastError = error.errorMsg;
            onError?.call(_lastError);
          }
        },
        onStatus: (status) {
          if (!_callbacksActive) return;
          _lastStatus = status;
          debugPrint('语音识别状态: $status');
          if (status == 'done' || status == 'notListening') {
            onSpeechEnd?.call();
          }
        },
        debugLogging: true,
      );
      
      debugPrint('语音识别初始化结果: $_isInitialized');
      
      if (_isInitialized) {
        _lastError = '';
        _callbacksActive = true;
      } else {
        _lastError = '此设备不支持在线语音识别，请改用「自动」或「离线」模式';
      }
    } catch (e) {
      debugPrint('语音识别初始化异常: $e');
      _isInitialized = false;
      _lastError = '此设备不支持在线语音识别，请改用「自动」或「离线」模式';
    }
    
    return _isInitialized;
  }

  /// 判断是否为需要向用户展示的阻塞性错误。
  static bool isBlockingSpeechError(String message, [bool permanent = false]) {
    final lower = message.toLowerCase();
    const transient = [
      'error_no_match',
      'error_speech_timeout',
      'error_client',
      'error_busy',
      'no match',
      'speech timeout',
    ];
    for (final t in transient) {
      if (lower.contains(t)) return false;
    }
    return permanent;
  }

  Future<void> startListening() async {
    if (!_isInitialized) {
      debugPrint('语音识别未初始化，尝试初始化...');
      final success = await initialize();
      if (!success) {
        debugPrint('语音识别初始化失败: $_lastError');
        return;
      }
    }
    
    if (_speech.isListening) {
      debugPrint('正在监听，先停止...');
      await _speech.stop();
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }

    final sinceLast = DateTime.now().difference(_lastListenStart);
    if (sinceLast < _minRestartGap) {
      await Future<void>.delayed(_minRestartGap - sinceLast);
    }

    _lastRecognizedWords = '';
    _lastError = '';
    debugPrint('开始语音监听...');
    
    try {
      await _speech.listen(
      onResult: (result) {
        final words = result.recognizedWords;
        debugPrint('识别结果: "$words" (final: ${result.finalResult})');
        
        if (_checkExactCommand(words, '开始播放')) {
          debugPrint('检测到指令: 开始播放');
          onStartDetected?.call();
          _lastRecognizedWords = words;
          return;
        }
        
        if (_checkExactCommand(words, '继续播放')) {
          debugPrint('检测到指令: 继续播放');
          onStartDetected?.call();
          _lastRecognizedWords = words;
          return;
        }
        
        if (_checkExactCommand(words, '暂停播放')) {
          debugPrint('检测到指令: 暂停播放');
          onPauseDetected?.call();
          _lastRecognizedWords = words;
          return;
        }
        
        if (_checkExactCommand(words, '停止播放')) {
          debugPrint('检测到指令: 停止播放');
          onStopDetected?.call();
          _lastRecognizedWords = words;
          return;
        }
        
        if (_checkExactCommand(words, '重新播放')) {
          debugPrint('检测到指令: 重新播放');
          onResetDetected?.call();
          _lastRecognizedWords = words;
          return;
        }
        
        if (words.isNotEmpty && words != _lastRecognizedWords) {
          _lastRecognizedWords = words;
          onWordRecognized?.call(words.trim());
        }
      },
      listenOptions: stt.SpeechListenOptions(
        listenFor: const Duration(minutes: 30),
        pauseFor: const Duration(seconds: 5),
        partialResults: true,
        cancelOnError: false,
        listenMode: stt.ListenMode.dictation,
      ),
    );
    _lastListenStart = DateTime.now();
    } catch (e) {
      debugPrint('语音监听启动失败: $e');
      _lastError = '语音识别启动失败';
    }
  }

  bool _checkExactCommand(String words, String command) {
    final lowerWords = words.toLowerCase().trim();
    final lowerCommand = command.toLowerCase();
    
    if (lowerWords.endsWith(lowerCommand)) {
      final beforeCommand = lowerWords.substring(0, lowerWords.length - lowerCommand.length);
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

  /// 停用在线识别回调（离线模式时避免与 Sherpa 抢麦克风/刷日志）。
  Future<void> deactivate() async {
    _callbacksActive = false;
    await stopListening();
    onWordRecognized = null;
    onStartDetected = null;
    onPauseDetected = null;
    onStopDetected = null;
    onResetDetected = null;
    onSpeechEnd = null;
    onError = null;
    _isInitialized = false;
    debugPrint('在线语音识别已停用');
  }

  Future<void> stopListening() async {
    debugPrint('停止语音监听');
    await _speech.stop();
    _lastRecognizedWords = '';
  }

  void dispose() {
    _callbacksActive = false;
    _speech.stop();
  }
}
