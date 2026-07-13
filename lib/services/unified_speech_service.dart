import 'dart:async';
import 'package:flutter/material.dart';
import 'offline_speech_service.dart';
import 'sherpa_model_manager.dart';
import 'speech_service.dart';

enum SpeechMode {
  online,
  offline,
  auto,
}

class UnifiedSpeechService {
  final SpeechService _onlineService = SpeechService();
  final OfflineSpeechService _offlineService = OfflineSpeechService();

  SpeechMode _mode = SpeechMode.auto;
  bool _useOffline = false;
  bool _isInitialized = false;
  bool _isListening = false;
  int _onlineErrorCount = 0;
  int _onlineClientErrorCount = 0;
  Timer? _onlineRestartTimer;
  bool _onlineRestartPending = false;
  bool _fallbackInProgress = false;
  // 在线识别结束后尽快重启监听，缩短「不采音」死区，避免间隙里说的话被丢掉。
  static const Duration _onlineRestartDelay = Duration(milliseconds: 300);

  Function(String)? onWordRecognized;
  Function()? onStartDetected;
  Function()? onResumeDetected;
  Function()? onPauseDetected;
  Function()? onStopDetected;
  Function()? onResetDetected;
  Function()? onSpeechEnd;
  Function()? onSessionReset;
  Function(String)? onError;

  bool get isInitialized => _isInitialized;
  bool get isListening =>
      _useOffline ? _offlineService.isListening : _onlineService.isListening;
  String get lastError =>
      _useOffline ? _offlineService.lastError : _onlineService.lastError;
  SpeechMode get mode => _mode;
  bool get useOffline => _useOffline;
  String get currentModeName =>
      _useOffline ? '离线 (sherpa_onnx)' : '在线 (系统语音)';

  Future<SherpaModelStatus> get offlineModelStatus =>
      SherpaModelManager.instance.getStatus();

  Future<String> get offlineModelStatusMessage =>
      SherpaModelManager.instance.statusMessage();

  Future<bool> ensureOfflineModels({
    void Function(double progress, String message)? onProgress,
  }) {
    return SherpaModelManager.instance.ensureReady(onProgress: onProgress);
  }

  void setScriptHotwords(String script) {
    _offlineService.setScriptHotwords(script);
  }

  Future<void> setMode(SpeechMode mode) async {
    if (_mode == mode && _isInitialized) return;

    debugPrint('切换语音识别模式: $_mode -> $mode');

    if (_isListening) {
      await stopListening();
    }

    await _shutdownCurrentEngine();
    _mode = mode;
    _isInitialized = false;
    _onlineErrorCount = 0;
  }

  Future<void> _shutdownCurrentEngine() async {
    _cancelOnlineRestart();
    await _onlineService.deactivate();
    await _offlineService.disposeAsync();
  }

  Future<bool> initialize() async {
    if (_isInitialized) return true;

    debugPrint('===== 初始化统一语音识别服务 (mode=$_mode) =====');

    if (_mode == SpeechMode.offline) {
      _useOffline = true;
      await _onlineService.deactivate();
      final success = await _initOffline();
      _isInitialized = success;
      return success;
    }

    if (_mode == SpeechMode.online) {
      _useOffline = false;
      await _offlineService.stopListening();
      final success = await _initOnline();
      _isInitialized = success;
      return success;
    }

    debugPrint('自动模式: 优先尝试在线语音识别...');
    final onlineSuccess = await _initOnline();

    if (onlineSuccess) {
      debugPrint('在线语音识别可用，使用在线模式');
      _useOffline = false;
      _isInitialized = true;
      return true;
    }

    debugPrint('在线语音识别不可用，尝试离线模式...');
    await _onlineService.deactivate();
    final offlineSuccess = await _initOffline();

    if (offlineSuccess) {
      debugPrint('离线语音识别可用，使用离线模式');
      _onlineService.clearLastError();
      _useOffline = true;
      _isInitialized = true;
      _onlineErrorCount = 0;
      return true;
    }

    debugPrint('所有语音识别都不可用');
    _isInitialized = false;
    return false;
  }

  Future<bool> _initOnline() async {
    try {
      _setupOnlineCallbacks();
      final success = await _onlineService.initialize();
      if (success) {
        debugPrint('在线语音识别初始化成功');
      } else {
        debugPrint('在线语音识别初始化失败');
      }
      return success;
    } catch (e) {
      debugPrint('在线语音识别初始化异常: $e');
      return false;
    }
  }

  Future<bool> _initOffline() async {
    try {
      _setupOfflineCallbacks();
      final success = await _offlineService.initialize();
      if (success) {
        debugPrint('离线语音识别初始化成功');
      } else {
        debugPrint('离线语音识别初始化失败: ${_offlineService.lastError}');
      }
      return success;
    } catch (e) {
      debugPrint('离线语音识别初始化异常: $e');
      return false;
    }
  }

  void _setupOnlineCallbacks() {
    _onlineService.onWordRecognized = (words) {
      debugPrint('[在线] 识别到: $words');
      onWordRecognized?.call(words);
    };
    _onlineService.onStartDetected = () => onStartDetected?.call();
    _onlineService.onResumeDetected = () => onResumeDetected?.call();
    _onlineService.onPauseDetected = () => onPauseDetected?.call();
    _onlineService.onStopDetected = () => onStopDetected?.call();
    _onlineService.onResetDetected = () => onResetDetected?.call();
    _onlineService.onSpeechEnd = () {
      debugPrint('[在线] 语音结束');
      _scheduleOnlineListeningRestart();
      onSpeechEnd?.call();
    };
    _onlineService.onError = (error) {
      debugPrint('[在线] 错误: $error');
      final isClientError = error.toLowerCase().contains('error_client');

      if (isClientError) {
        _onlineClientErrorCount++;
        if (_mode == SpeechMode.auto &&
            !_useOffline &&
            _onlineClientErrorCount >= 2) {
          debugPrint('在线 error_client 过多，降级到离线模式');
          _cancelOnlineRestart();
          unawaited(_fallbackToOffline());
          return;
        }
        if (_isListening) {
          _scheduleOnlineListeningRestart(
            delay: const Duration(milliseconds: 900),
          );
        }
        return;
      }

      _onlineErrorCount++;
      if (_onlineErrorCount >= 3 && _mode == SpeechMode.auto && !_useOffline) {
        debugPrint('在线错误次数过多($_onlineErrorCount)，降级到离线模式');
        _cancelOnlineRestart();
        unawaited(_fallbackToOffline());
      } else if (SpeechService.isBlockingSpeechError(error)) {
        onError?.call(error);
      }
    };
  }

  void _cancelOnlineRestart() {
    _onlineRestartTimer?.cancel();
    _onlineRestartTimer = null;
    _onlineRestartPending = false;
  }

  void _scheduleOnlineListeningRestart({Duration? delay}) {
    if (!_isListening || _useOffline) return;
    if (_onlineRestartPending) return;

    _onlineRestartTimer?.cancel();
    _onlineRestartPending = true;
    _onlineRestartTimer = Timer(delay ?? _onlineRestartDelay, () async {
      _onlineRestartPending = false;
      if (!_isListening || _useOffline) return;
      if (_onlineService.isListening) return;

      try {
        debugPrint('[在线] 延迟重启监听...');
        await _onlineService.startListening();
        _onlineClientErrorCount = 0;
      } catch (e) {
        debugPrint('[在线] 延迟重启失败: $e');
        if (_mode == SpeechMode.auto) {
          unawaited(_fallbackToOffline());
        }
      }
    });
  }

  void _setupOfflineCallbacks() {
    _offlineService.onWordRecognized = (words) {
      debugPrint('[离线] 识别到: $words');
      onWordRecognized?.call(words);
    };
    _offlineService.onStartDetected = () => onStartDetected?.call();
    _offlineService.onResumeDetected = () => onResumeDetected?.call();
    _offlineService.onPauseDetected = () => onPauseDetected?.call();
    _offlineService.onStopDetected = () => onStopDetected?.call();
    _offlineService.onResetDetected = () => onResetDetected?.call();
    _offlineService.onSessionReset = () {
      debugPrint('[离线] 会话分段重置');
      onSessionReset?.call();
    };
    _offlineService.onError = (error) {
      debugPrint('[离线] 错误: $error');
      onError?.call(error);
    };
  }

  Future<void> _fallbackToOffline() async {
    if (_fallbackInProgress) return;
    _fallbackInProgress = true;
    debugPrint('===== 降级到离线模式 =====');
    _cancelOnlineRestart();

    try {
      await _onlineService.deactivate();
      await _offlineService.disposeAsync();

      final offlineSuccess = await _initOffline();
      if (offlineSuccess) {
        _useOffline = true;
        _isInitialized = true;
        _onlineClientErrorCount = 0;
        _onlineErrorCount = 0;
        debugPrint('已切换到离线模式');
        if (_isListening) {
          await _offlineService.startListening();
        }
      } else {
        debugPrint('离线模式也不可用');
        _isListening = false;
        onError?.call('在线和离线语音识别都不可用');
      }
    } finally {
      _fallbackInProgress = false;
    }
  }

  Future<bool> startListening() async {
    if (!_isInitialized) {
      final success = await initialize();
      if (!success) {
        onError?.call(lastError.isNotEmpty ? lastError : '语音识别初始化失败');
        return false;
      }
    }

    _onlineErrorCount = 0;
    _onlineClientErrorCount = 0;
    _cancelOnlineRestart();

    var started = false;
    if (_useOffline) {
      await _onlineService.deactivate();
      started = await _offlineService.startListening();
    } else {
      await _offlineService.stopListening();
      try {
        started = await _onlineService.startListening();
        if (!started && _mode == SpeechMode.auto) {
          debugPrint('尝试降级到离线模式...');
          await _fallbackToOffline();
          started = _offlineService.isListening;
        } else if (!started) {
          onError?.call(
            lastError.isNotEmpty ? lastError : '在线语音监听启动失败',
          );
        }
      } catch (e) {
        debugPrint('在线监听启动失败: $e');
        if (_mode == SpeechMode.auto) {
          debugPrint('尝试降级到离线模式...');
          await _fallbackToOffline();
          started = _offlineService.isListening;
        } else {
          onError?.call('在线语音监听启动失败: $e');
        }
      }
    }

    _isListening = started;
    return started;
  }

  Future<void> stopListening() async {
    _isListening = false;
    _cancelOnlineRestart();
    await _offlineService.stopListening();
    await _onlineService.stopListening();
  }

  Future<void> disposeAsync() async {
    _cancelOnlineRestart();
    await stopListening();
    await _offlineService.disposeAsync();
    _onlineService.dispose();
    _isInitialized = false;
  }

  void dispose() {
    _cancelOnlineRestart();
    unawaited(disposeAsync());
  }
}
