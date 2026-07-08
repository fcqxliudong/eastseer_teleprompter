import 'package:flutter/material.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;

class SpeechService {
  final stt.SpeechToText _speech = stt.SpeechToText();
  bool _isInitialized = false;
  String _lastRecognizedWords = '';
  String _lastError = '';
  String _lastStatus = '';
  bool _callbacksActive = false;
  String? _listenLocaleId;
  DateTime _lastListenStart = DateTime.fromMillisecondsSinceEpoch(0);
  static const Duration _minRestartGap = Duration(milliseconds: 400);
  
  Function(String)? onWordRecognized;
  Function()? onStartDetected;
  Function()? onResumeDetected;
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
        _listenLocaleId = await _resolveChineseLocaleId();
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
    const blocking = [
      'error_audio',
      'error_network',
      'error_insufficient_permissions',
      'not authorized',
      'permission',
      'denied',
    ];
    for (final b in blocking) {
      if (lower.contains(b)) return true;
    }
    return permanent;
  }

  /// 优先选用中文语音识别 locale，避免系统默认走英文。
  Future<String?> _resolveChineseLocaleId() async {
    final locales = await _speech.locales();
    final system = await _speech.systemLocale();

    debugPrint(
      '系统语音识别 locale: ${system?.localeId} (${system?.name})',
    );
    for (final locale in locales) {
      debugPrint('可用语音识别 locale: ${locale.localeId} (${locale.name})');
    }

    bool isChinese(String id) {
      final normalized = id.replaceAll('-', '_').toLowerCase();
      return normalized.startsWith('zh') || normalized.startsWith('cmn');
    }

    String? matchFromList(Iterable<String> candidates) {
      final exact = {for (final l in locales) l.localeId: l.localeId};
      final normalized = {
        for (final l in locales)
          l.localeId.replaceAll('-', '_').toLowerCase(): l.localeId,
      };
      for (final candidate in candidates) {
        if (exact.containsKey(candidate)) return candidate;
        final key = candidate.replaceAll('-', '_').toLowerCase();
        if (normalized.containsKey(key)) return normalized[key];
      }
      return null;
    }

    if (system != null && isChinese(system.localeId)) {
      debugPrint('使用系统中文 locale: ${system.localeId}');
      return system.localeId;
    }

    const preferredChinese = [
      'zh_CN',
      'zh-CN',
      'zh-Hans-CN',
      'zh-Hans',
      'zh_TW',
      'zh-TW',
      'zh-Hant-TW',
      'zh-Hant',
      'cmn-Hans-CN',
      'cmn-Hant-TW',
    ];

    final preferred = matchFromList(preferredChinese);
    if (preferred != null) {
      debugPrint('选用中文语音识别 locale: $preferred');
      return preferred;
    }

    for (final locale in locales) {
      if (isChinese(locale.localeId)) {
        debugPrint('选用中文语音识别 locale: ${locale.localeId}');
        return locale.localeId;
      }
    }

    debugPrint('未找到中文 locale，回退系统默认: ${system?.localeId}');
    return system?.localeId;
  }

  Future<bool> startListening() async {
    if (!_isInitialized) {
      debugPrint('语音识别未初始化，尝试初始化...');
      final success = await initialize();
      if (!success) {
        debugPrint('语音识别初始化失败: $_lastError');
        return false;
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
    _listenLocaleId ??= await _resolveChineseLocaleId();
    debugPrint('开始语音监听... localeId=$_listenLocaleId');
    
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
          onResumeDetected?.call();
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
        localeId: _listenLocaleId,
      ),
    );
    _lastListenStart = DateTime.now();
    return _speech.isListening;
    } catch (e) {
      debugPrint('语音监听启动失败: $e');
      _lastError = '语音识别启动失败';
      return false;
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
    onResumeDetected = null;
    onPauseDetected = null;
    onStopDetected = null;
    onResetDetected = null;
    onSpeechEnd = null;
    onError = null;
    _listenLocaleId = null;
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
