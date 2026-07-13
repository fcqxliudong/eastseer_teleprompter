import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:permission_handler/permission_handler.dart';
import '../models/teleprompter_model.dart';
import '../services/pinyin_tokenizer.dart';
import '../services/script_aligner.dart';
import '../services/speech_service.dart';
import '../services/unified_speech_service.dart';

class TeleprompterProvider extends ChangeNotifier {
  TeleprompterModel _model = TeleprompterModel();
  final UnifiedSpeechService _speechService = UnifiedSpeechService();
  final ScrollController scrollController = ScrollController();
  String _sessionTranscript = '';
  bool _isVoiceControlled = false;
  Timer? _scrollTimer;
  bool _speechInitialized = false;
  bool _speechInitializing = false;
  String? _speechInitError;
  bool _disposed = false;
  Completer<bool>? _prepareCompleter;
  int _voiceProgress = 0;
  double _voiceTargetOffset = 0;
  double _textLayoutWidth = 0;
  double _scrollTopPadding = 16.0;
  bool _isProgrammaticScroll = false;
  Timer? _snapScrollTimer;
  static const double _horizontalPadding = 48.0;
  static const double _textLineHeight = 1.8;

  // 平滑滚动参数：每帧向目标插值一小步，永不整屏跳转
  static const double _scrollSmoothing = 0.32;
  static const double _maxScrollStepPerFrame = 30.0;
  static const double _minScrollStepPerFrame = 0.4;

  // 识别到的文字停在屏幕上的纵向位置（0=顶，0.5=正中）。跟读时保持匹配行居中。
  static const double _readLineAnchorRatio = 0.5;

  // 语音停顿超过该时长则保持画面不动，再次说话才继续滚动
  static const Duration _voiceHoldAfterSilence = Duration(milliseconds: 700);
  DateTime _lastVoiceActivity = DateTime.fromMillisecondsSinceEpoch(0);

  // 对齐时只取识别文本最近这么多字，避免用累积长文本匹配
  static const int _recentTailChars = 18;

  // 连续多少次近距匹配失败才判定为「掉队」并触发大范围追赶匹配。
  // 画面已限为每次最多滚一行，可更早触发追赶。
  static const int _recoverAfterMisses = 2;
  // 追赶所需的最小连续命中长度（越低越容易咬合回来，略易误匹配）
  static const int _recoverMinMatch = 4;
  int _alignMissCount = 0;

  // 文稿 token 缓存：汉字优先匹配，拼音回退匹配（抗同音字）。
  // 两个列表长度一致、下标即「干净字符下标」，与 _voiceProgress 一致。
  String _tokenizedFor = '\u0000';
  List<String> _scriptHanziTokens = const [];
  List<String> _scriptPinyinTokens = const [];

  static const _fillerWords = [
    '嗯嗯',
    '啊啊',
    '哦哦',
    '呃呃',
    '对对对',
    '好好好',
    '是是是',
    '对对',
    '好好',
    '是是',
  ];

  bool get hasSpeechUiError =>
      _speechInitError != null && _speechInitError!.isNotEmpty;

  TeleprompterModel get model => _model;
  UnifiedSpeechService get speechService => _speechService;
  String get recognizedText => _sessionTranscript;
  bool get isVoiceControlled => _isVoiceControlled;
  bool get speechInitialized => _speechInitialized;
  bool get speechInitializing => _speechInitializing;
  String? get speechInitError => _speechInitError;
  int get voiceProgress => _voiceProgress;
  int get totalCleanChars => ScriptAligner.normalize(_model.text).length;

  /// 当前滚动位置占全文比例 0~1
  double get scrollProgress {
    if (!scrollController.hasClients) return 0;
    final max = scrollController.position.maxScrollExtent;
    if (max <= 0) return 0;
    return (scrollController.offset / max).clamp(0.0, 1.0);
  }

  TeleprompterProvider() {
    scrollController.addListener(_onUserScroll);
  }

  void _safeNotifyListeners() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void notifyListeners() {
    if (!_disposed) {
      super.notifyListeners();
    }
  }

  void _onUserScroll() {
    if (!scrollController.hasClients) return;
    if (!_isProgrammaticScroll) {
      final offset = scrollController.offset;
      _syncVoiceProgressFromScrollOffset(offset);
      _voiceTargetOffset = offset;
      _scheduleSnapAfterUserScroll();
      notifyListeners();
    }
  }

  double _lineHeightPx() => _model.fontSize * _textLineHeight;

  /// 将滚动偏移对齐到整行边界，避免上下边缘切半行。
  double _snapToLine(double offset, {double? maxOffset}) {
    if (!scrollController.hasClients) return offset;
    final max = maxOffset ?? scrollController.position.maxScrollExtent;
    final lineH = _lineHeightPx();
    if (lineH <= 1) return offset.clamp(0.0, max);

    final rel = offset - _scrollTopPadding;
    if (rel <= 0) return 0.0;

    final snapped = _scrollTopPadding + (rel / lineH).round() * lineH;
    return snapped.clamp(0.0, max);
  }

  void _scheduleSnapAfterUserScroll() {
    _snapScrollTimer?.cancel();
    _snapScrollTimer = Timer(const Duration(milliseconds: 120), () {
      if (_isProgrammaticScroll || !scrollController.hasClients) return;
      final current = scrollController.offset;
      final snapped = _snapToLine(current);
      if ((snapped - current).abs() < 0.5) return;
      _withProgrammaticScroll(() {
        scrollController.jumpTo(snapped);
      });
      _syncVoiceProgressFromScrollOffset(snapped);
      _voiceTargetOffset = snapped;
      notifyListeners();
    });
  }

  /// 拖动进度条或跳转：定位到全文 [ratio] 位置（0=开头，1=末尾）
  void seekToProgress(double ratio) {
    if (!scrollController.hasClients || _model.text.isEmpty) return;

    final maxOffset = scrollController.position.maxScrollExtent;
    final viewportHeight = scrollController.position.viewportDimension;
    final cleanLen = totalCleanChars;
    _voiceProgress = cleanLen > 0
        ? (ratio.clamp(0.0, 1.0) * cleanLen).round().clamp(0, cleanLen)
        : 0;

    final targetOffset = _scrollOffsetForProgress(
      _voiceProgress,
      _model.text,
      maxOffset,
      viewportHeight,
    );

    _withProgrammaticScroll(() {
      scrollController.jumpTo(targetOffset);
    });
    _voiceTargetOffset = targetOffset;
    _lastVoiceActivity = DateTime.now();
    notifyListeners();
  }

  void _syncVoiceProgressFromScrollOffset(double offset) {
    final fullText = _model.text;
    if (fullText.isEmpty) return;

    final cleanLen = totalCleanChars;
    if (cleanLen <= 0) return;

    if (!scrollController.hasClients) {
      _voiceProgress = 0;
      return;
    }

    final maxOffset = scrollController.position.maxScrollExtent;
    final viewportHeight = scrollController.position.viewportDimension;
    final centerY = offset + viewportHeight * _readLineAnchorRatio;

    final dyAtEnd = _caretContentDy(cleanLen, fullText);
    if (dyAtEnd == null || maxOffset <= 0) {
      _voiceProgress = (offset / maxOffset * cleanLen).round().clamp(0, cleanLen);
      return;
    }

    var lo = 0;
    var hi = cleanLen;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      final dy = _caretContentDy(mid, fullText) ?? 0;
      if (dy < centerY) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    _voiceProgress = lo.clamp(0, cleanLen);
  }

  void _withProgrammaticScroll(void Function() action) {
    _isProgrammaticScroll = true;
    try {
      action();
    } finally {
      _isProgrammaticScroll = false;
    }
  }

  void _bindSpeechCallbacks() {
    _speechService.onWordRecognized = _onWordRecognized;
    _speechService.onStartDetected = _onStartDetected;
    _speechService.onResumeDetected = _onResumeDetected;
    _speechService.onPauseDetected = _onPauseDetected;
    _speechService.onStopDetected = _onStopDetected;
    _speechService.onResetDetected = _onResetDetected;
    _speechService.onSpeechEnd = _onSpeechEnd;
    _speechService.onSessionReset = _onSessionReset;
    _speechService.onError = (error) {
      if (_disposed) return;
      if (!SpeechService.isBlockingSpeechError(error)) {
        debugPrint('语音识别临时错误(已忽略): $error');
        return;
      }
      _speechInitError = error;
      debugPrint('语音识别错误: $error');
      _safeNotifyListeners();
    };
  }

  Future<bool> prepareSpeech({
    required SpeechMode mode,
    required String scriptText,
    void Function(double progress, String message)? onModelProgress,
  }) async {
    if (_speechInitializing) {
      return _prepareCompleter?.future ?? Future.value(_speechInitialized);
    }

    _prepareCompleter = Completer<bool>();
    _speechInitializing = true;
    _speechInitError = null;
    notifyListeners();

    try {
      _bindSpeechCallbacks();
      _speechService.setScriptHotwords(scriptText);
      await _speechService.setMode(mode);
      _speechInitialized = false;

      if (mode == SpeechMode.offline) {
        final modelsReady = await _speechService.ensureOfflineModels(
          onProgress: onModelProgress,
        );
        if (!modelsReady) {
          _speechInitError = await _speechService.offlineModelStatusMessage;
          _speechInitialized = false;
          _prepareCompleter!.complete(false);
          return false;
        }
      }

      final success = await _speechService.initialize();
      _speechInitialized = success;

      if (success) {
        _speechInitError = null;
        debugPrint('语音服务初始化完成, 模式: ${_speechService.currentModeName}');
      } else {
        _speechInitError = _speechService.lastError.isNotEmpty
            ? _speechService.lastError
            : '语音服务初始化失败';
        debugPrint('语音服务初始化失败: $_speechInitError');
      }

      _prepareCompleter!.complete(success);
      return success;
    } catch (e) {
      _speechInitError = e.toString();
      _speechInitialized = false;
      debugPrint('语音服务初始化异常: $e');
      _prepareCompleter!.complete(false);
      return false;
    } finally {
      _speechInitializing = false;
      _prepareCompleter = null;
      _safeNotifyListeners();
    }
  }

  Future<bool> ensureSpeechInitialized() async {
    if (_speechInitialized) return true;
    return prepareSpeech(mode: _speechService.mode, scriptText: _model.text);
  }

  Future<bool> _ensureMicGranted() async {
    var status = await Permission.microphone.status;
    if (!status.isGranted && !status.isPermanentlyDenied) {
      status = await Permission.microphone.request();
    }
    return status.isGranted;
  }

  Future<bool> startListeningForCommands() async {
    if (_disposed) return false;
    final granted = await _ensureMicGranted();
    debugPrint('startListeningForCommands: micGranted=$granted');
    if (!granted) {
      debugPrint('麦克风权限未授予，跳过监听以避免 SIGKILL');
      return false;
    }
    if (!_speechInitialized) {
      await ensureSpeechInitialized();
    }
    if (_speechInitialized && !_speechService.isListening) {
      try {
        debugPrint('开始监听语音指令...');
        return await _speechService.startListening();
      } catch (e) {
        debugPrint('启动语音监听失败(已拦截): $e');
        return false;
      }
    }
    return _speechService.isListening;
  }

  void updateLayout({
    required double textWidth,
    required double viewportHeight,
  }) {
    final topPad = viewportHeight * 0.5;
    if ((textWidth - _textLayoutWidth).abs() < 1 &&
        (_scrollTopPadding - topPad).abs() < 1) {
      return;
    }
    _textLayoutWidth = textWidth;
    _scrollTopPadding = topPad;
    if (_voiceProgress > 0) {
      _refreshScrollTarget();
    }
  }

  String _removeFillerWords(String text) {
    String result = text;
    for (final filler in _fillerWords) {
      result = result.replaceAll(filler, '');
    }
    return result;
  }

  /// 按当前文稿构建（并缓存）汉字/拼音 token 列表，供混合匹配使用。
  void _ensureScriptTokens(String fullText) {
    if (_tokenizedFor == fullText &&
        _scriptHanziTokens.length == _scriptPinyinTokens.length) {
      return;
    }
    final clean = ScriptAligner.normalize(fullText);
    _scriptHanziTokens = clean.split('');
    _scriptPinyinTokens = PinyinTokenizer.tokenize(clean);
    _tokenizedFor = fullText;
  }

  /// 取识别文本最后 [maxChars] 个字符，作为「最近说的内容」。
  String _recentTail(String text, int maxChars) {
    final t = text.trim();
    if (t.length <= maxChars) return t;
    return t.substring(t.length - maxChars);
  }

  void _onWordRecognized(String transcript) {
    if (_disposed || !_model.isPlaying || _model.playMode != PlayMode.voiceControlled) {
      return;
    }

    final cleaned = _removeFillerWords(transcript);
    if (cleaned.isEmpty) return;

    _sessionTranscript = cleaned;

    final fullText = _model.text;
    if (fullText.isEmpty) return;

    // 只用最近说的一小段去定位当前位置；用累积长文本匹配既慢又会跳位
    final recent = _recentTail(cleaned, _recentTailChars);
    _ensureScriptTokens(fullText);

    final recentClean = ScriptAligner.normalize(recent);
    final spokenHanzi = recentClean.split('');
    final spokenPinyin = PinyinTokenizer.tokenize(recentClean);

    // 常规「近距匹配」：先按汉字精确匹配（更准），对不上再用拼音回退（抗同音字）。
    var progress = ScriptAligner.alignTokens(
      spokenHanzi,
      _scriptHanziTokens,
      _voiceProgress,
    );
    if (progress <= _voiceProgress) {
      progress = ScriptAligner.alignTokens(
        spokenPinyin,
        _scriptPinyinTokens,
        _voiceProgress,
      );
    }

    if (progress <= _voiceProgress) {
      // 近距没匹配上：可能只是个别错字，也可能真的掉队了。
      // 连续多次都对不上才认为掉队，去做一次「要求更强证据」的追赶匹配；
      // 证据不足则原地不动，绝不因个别错字就大范围搜索导致跳页。
      _alignMissCount++;
      if (_alignMissCount < _recoverAfterMisses) {
        debugPrint(
          '语音对齐未前进($_alignMissCount/$_recoverAfterMisses): "$cleaned" @$_voiceProgress',
        );
        return;
      }
      var recovered = ScriptAligner.recoverTokens(
        spokenHanzi,
        _scriptHanziTokens,
        _voiceProgress,
        minMatch: _recoverMinMatch,
      );
      if (recovered <= _voiceProgress) {
        recovered = ScriptAligner.recoverTokens(
          spokenPinyin,
          _scriptPinyinTokens,
          _voiceProgress,
          minMatch: _recoverMinMatch,
        );
      }
      if (recovered <= _voiceProgress) {
        debugPrint('追赶匹配未找到强匹配，保持不动 @$_voiceProgress');
        return;
      }
      progress = recovered;
      debugPrint('掉队追赶: 跳到 $progress');
    } else {
      _alignMissCount = 0;
    }

    // 识别到的位置必须在当前屏幕（可视范围）内，否则视为误匹配，不追。
    if (!_isProgressOnScreen(progress, fullText)) {
      debugPrint('识别位置不在当前屏幕内，忽略: progress=$progress');
      return;
    }

    _voiceProgress = progress;
    _alignMissCount = 0;
    _lastVoiceActivity = DateTime.now();
    debugPrint(
      '语音对齐: 用于匹配="$recent" 进度=$progress/${ScriptAligner.normalize(fullText).length}',
    );

    // 只更新目标位置，实际滚动交给 60fps 定时器平滑插值
    _refreshScrollTarget();
    notifyListeners();
  }

  /// 判断某进度对应的文字是否落在当前可视屏幕内（含少量缓冲）。
  bool _isProgressOnScreen(int progress, String fullText) {
    if (!scrollController.hasClients) return true;

    final dy = _caretContentDy(progress, fullText);
    if (dy == null) return true;

    final currentOffset = scrollController.offset;
    final viewportHeight = scrollController.position.viewportDimension;
    final margin = viewportHeight * 0.25;

    return dy >= currentOffset - margin &&
        dy <= currentOffset + viewportHeight + margin;
  }

  void _refreshScrollTarget() {
    void update() {
      if (!scrollController.hasClients) return;

      final fullText = _model.text;
      if (fullText.isEmpty) return;

      final maxOffset = scrollController.position.maxScrollExtent;
      final viewportHeight = scrollController.position.viewportDimension;

      final desired = _scrollOffsetForProgress(
        _voiceProgress,
        fullText,
        maxOffset,
        viewportHeight,
      );

      // 语音跟读：每次匹配前进最多一行，绝不大范围跳屏；只前进不后退。
      // 真正的行间平滑由 60fps 插值（_applyScrollStep）完成。
      if (_model.playMode == PlayMode.voiceControlled) {
        if (desired > _voiceTargetOffset) {
          final maxAdvance = _voiceTargetOffset + _lineHeightPx();
          _voiceTargetOffset =
              (desired < maxAdvance ? desired : maxAdvance)
                  .clamp(0.0, maxOffset);
        }
      } else {
        _voiceTargetOffset = desired;
      }
    }

    if (scrollController.hasClients) {
      update();
    } else {
      SchedulerBinding.instance.addPostFrameCallback((_) => update());
    }
  }

  double _scrollOffsetForProgress(
    int cleanProgress,
    String fullText,
    double maxOffset,
    double viewportHeight,
  ) {
    if (cleanProgress <= 0) return 0;

    final dy = _caretContentDy(cleanProgress, fullText);
    if (dy == null) {
      final cleanLen = ScriptAligner.normalize(fullText).length;
      if (cleanLen == 0) return 0;
      final ratio = cleanProgress / cleanLen;
      return (maxOffset * ratio - viewportHeight * _readLineAnchorRatio)
          .clamp(0.0, maxOffset);
    }

    // 让识别到的整行落在屏幕正中（含半行修正，使行垂直居中）
    final lineH = _lineHeightPx();
    final target = dy - viewportHeight * _readLineAnchorRatio + lineH * 0.5;
    return _snapToLine(target.clamp(0.0, maxOffset), maxOffset: maxOffset);
  }

  /// 计算某进度对应文字在滚动内容坐标系中的纵向位置（含上边距）。
  /// 布局宽度未知时返回 null。
  double? _caretContentDy(int cleanProgress, String fullText) {
    if (cleanProgress <= 0) return 0;

    final layoutWidth = _effectiveLayoutWidth();
    if (layoutWidth <= 0) return null;

    final originalIndex = _mapCleanIndexToOriginal(fullText, cleanProgress);
    final textPainter = TextPainter(
      text: TextSpan(
        text: fullText,
        style: TextStyle(
          fontSize: _model.fontSize,
          height: _textLineHeight,
          fontWeight: FontWeight.normal,
        ),
      ),
      textAlign: TextAlign.left,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: layoutWidth);

    final caretOffset = textPainter.getOffsetForCaret(
      TextPosition(offset: originalIndex.clamp(0, fullText.length)),
      Rect.zero,
    );

    return caretOffset.dy + _scrollTopPadding;
  }

  double _effectiveLayoutWidth() {
    if (_textLayoutWidth > 0) {
      return _textLayoutWidth - _horizontalPadding;
    }
    if (scrollController.hasClients) {
      return scrollController.position.viewportDimension - _horizontalPadding;
    }
    return 0;
  }

  int _mapCleanIndexToOriginal(String text, int cleanIndex) {
    if (cleanIndex <= 0) return 0;

    int cleanCount = 0;
    for (int i = 0; i < text.length; i++) {
      if (_isCleanChar(text[i])) {
        cleanCount++;
        if (cleanCount >= cleanIndex) {
          return i + 1;
        }
      }
    }
    return text.length;
  }

  bool _isCleanChar(String char) {
    return RegExp(r'[\u4e00-\u9fa5a-zA-Z0-9]').hasMatch(char);
  }

  void _applyScrollStep() {
    if (!scrollController.hasClients || !_model.isPlaying) return;

    final maxOffset = scrollController.position.maxScrollExtent;
    final currentOffset = scrollController.offset;
    final diff = _voiceTargetOffset - currentOffset;

    if (diff.abs() < _minScrollStepPerFrame) return;

    final lineH = _lineHeightPx();
    if (diff.abs() <= lineH * 0.4) {
      final snapped = _snapToLine(_voiceTargetOffset);
      _withProgrammaticScroll(() {
        scrollController.jumpTo(snapped);
      });
      return;
    }

    // 距离越远步子越大，但封顶在 _maxScrollStepPerFrame，
    // 60fps 下逐帧推进 = 平滑滚动，绝不整屏跳转、绝不冲太快
    const maxStep = _maxScrollStepPerFrame;
    double step = diff * _scrollSmoothing;
    if (step > maxStep) step = maxStep;
    if (step < -maxStep) step = -maxStep;
    if (step.abs() < _minScrollStepPerFrame) {
      step = diff.isNegative ? -_minScrollStepPerFrame : _minScrollStepPerFrame;
    }

    final newOffset = (currentOffset + step).clamp(0.0, maxOffset);
    _withProgrammaticScroll(() {
      scrollController.jumpTo(newOffset);
    });
  }

  void _onStartDetected() {
    if (_disposed) return;
    debugPrint('>>> 检测到指令: 开始播放');
    if (!_model.isPlaying) {
      _model = _model.copyWith(playMode: PlayMode.voiceControlled);
      _isVoiceControlled = true;
      startPlaying(resetProgress: true);
    }
  }

  void _onResumeDetected() {
    if (_disposed) return;
    debugPrint('>>> 检测到指令: 继续播放');
    if (!_model.isPlaying) {
      _model = _model.copyWith(playMode: PlayMode.voiceControlled);
      _isVoiceControlled = true;
      _resumePlaying();
    }
  }

  void _onPauseDetected() {
    if (_disposed) return;
    debugPrint('>>> 检测到指令: 暂停播放');
    if (_model.isPlaying) {
      _pausePlaying();
    }
  }

  void _onStopDetected() {
    if (_disposed) return;
    debugPrint('>>> 检测到指令: 停止播放');
    if (_model.isPlaying) {
      _pausePlayback();
    }
  }

  void _onResetDetected() {
    if (_disposed) return;
    debugPrint('>>> 检测到指令: 重新播放');
    _sessionTranscript = '';
    _voiceProgress = 0;
    _voiceTargetOffset = 0;
    _alignMissCount = 0;
    _lastVoiceActivity = DateTime.fromMillisecondsSinceEpoch(0);
    _model = _model.copyWith(
      playMode: PlayMode.voiceControlled,
      isPlaying: true,
    );
    _isVoiceControlled = true;

    if (scrollController.hasClients) {
      _withProgrammaticScroll(() {
        scrollController.jumpTo(0);
      });
    }
    _startContinuousScroll();
    notifyListeners();
  }

  void _onSpeechEnd() {
    debugPrint('语音结束, isVoiceControlled=$_isVoiceControlled');
    _sessionTranscript = '';
    // 在线连续监听由 UnifiedSpeechService 延迟重启，此处不再立即 startListening，
    // 避免 error_client 死循环导致闪退。
  }

  void _onSessionReset() {
    debugPrint('语音识别会话分段重置, 保留进度=$_voiceProgress');
    _sessionTranscript = '';
  }

  void setText(String text) {
    _model = _model.copyWith(text: text);
    _sessionTranscript = '';
    _voiceProgress = 0;
    _voiceTargetOffset = 0;
    _speechService.setScriptHotwords(text);
    notifyListeners();
  }

  void setFontSize(double size) {
    _model = _model.copyWith(fontSize: size);
    if (_voiceProgress > 0) {
      _refreshScrollTarget();
    }
    notifyListeners();
  }

  void setScrollSpeed(double speed) {
    _model = _model.copyWith(scrollSpeed: speed);
    notifyListeners();
  }

  void toggleMirror() {
    _model = _model.copyWith(isMirrored: !_model.isMirrored);
    notifyListeners();
  }

  void setMirror(bool value) {
    _model = _model.copyWith(isMirrored: value);
    notifyListeners();
  }

  void setTextColor(Color color) {
    _model = _model.copyWith(textColor: color);
    notifyListeners();
  }

  void setBackgroundColor(Color color) {
    _model = _model.copyWith(backgroundColor: color);
    notifyListeners();
  }

  void setPlayMode(PlayMode mode) {
    _model = _model.copyWith(playMode: mode);
    notifyListeners();
  }

  void _startContinuousScroll() {
    _scrollTimer?.cancel();

    _scrollTimer = Timer.periodic(const Duration(milliseconds: 16), (timer) {
      if (!scrollController.hasClients || !_model.isPlaying) {
        timer.cancel();
        return;
      }

      final maxOffset = scrollController.position.maxScrollExtent;
      final currentOffset = scrollController.offset;

      if (currentOffset >= maxOffset) {
        timer.cancel();
        _model = _model.copyWith(isPlaying: false);
        _safeNotifyListeners();
        return;
      }

      if (_model.playMode == PlayMode.voiceControlled) {
        if (_voiceProgress > 0 && _voiceTargetOffset == 0) {
          _refreshScrollTarget();
        }
        final silent =
            DateTime.now().difference(_lastVoiceActivity) >
            _voiceHoldAfterSilence;
        // 说话中（含说完后的短暂缓动）才滚动；停顿则保持画面不动
        if (!silent) {
          _applyScrollStep();
        }
      } else {
        final basePixelsPerFrame = _model.scrollSpeed * 30 / 60;
        final newOffset = (currentOffset + basePixelsPerFrame).clamp(
          0.0,
          maxOffset,
        );
        _withProgrammaticScroll(() {
          scrollController.jumpTo(newOffset);
        });
      }
    });
  }

  void _stopScroll() {
    _scrollTimer?.cancel();
    _scrollTimer = null;
  }

  void scrollUp() {
    if (!scrollController.hasClients) return;
    final currentOffset = scrollController.offset;
    final newOffset = (currentOffset - _model.fontSize * 2).clamp(
      0.0,
      scrollController.position.maxScrollExtent,
    );
    scrollController.animateTo(
      newOffset,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  void scrollDown() {
    if (!scrollController.hasClients) return;
    final currentOffset = scrollController.offset;
    final newOffset = (currentOffset + _model.fontSize * 2).clamp(
      0.0,
      scrollController.position.maxScrollExtent,
    );
    scrollController.animateTo(
      newOffset,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  /// 硬件翻页：向上整屏，并同步语音识别锚点。
  void pageScrollUp() {
    _pageScrollBy(-_pageScrollStep());
  }

  /// 硬件翻页：向下整屏，并同步语音识别锚点。
  void pageScrollDown() {
    _pageScrollBy(_pageScrollStep());
  }

  double _pageScrollStep() {
    if (!scrollController.hasClients) return _lineHeightPx() * 4;
    final viewport = scrollController.position.viewportDimension;
    final lineH = _lineHeightPx();
    final linesPerPage = (viewport / lineH).floor().clamp(1, 500);
    return linesPerPage * lineH;
  }

  void _pageScrollBy(double delta) {
    if (!scrollController.hasClients) return;

    final maxOffset = scrollController.position.maxScrollExtent;
    final viewportHeight = scrollController.position.viewportDimension;
    final rawOffset =
        (scrollController.offset + delta).clamp(0.0, maxOffset);
    final newOffset = _snapToLine(rawOffset, maxOffset: maxOffset);

    _withProgrammaticScroll(() {
      scrollController.jumpTo(newOffset);
    });
    _syncVoiceProgressFromScrollOffset(newOffset);
    _voiceTargetOffset = _scrollOffsetForProgress(
      _voiceProgress,
      _model.text,
      maxOffset,
      viewportHeight,
    );
    _lastVoiceActivity = DateTime.now();
    notifyListeners();
  }

  Future<bool> startPlaying({bool resetProgress = true}) async {
    debugPrint('>>> startPlaying, playMode=${_model.playMode}, reset=$resetProgress');

    if (_model.playMode == PlayMode.voiceControlled) {
      final granted = await _ensureMicGranted();
      final micStatus = await Permission.microphone.status;
      debugPrint('startPlaying: mic=$micStatus');
      if (!granted) {
        debugPrint('麦克风权限不可用，禁止启动语音监听');
        return false;
      }
    }

    _model = _model.copyWith(isPlaying: true);
    if (resetProgress) {
      _sessionTranscript = '';
      _voiceProgress = 0;
      _voiceTargetOffset = 0;
      _alignMissCount = 0;
      _lastVoiceActivity = DateTime.fromMillisecondsSinceEpoch(0);
      if (scrollController.hasClients) {
        _withProgrammaticScroll(() {
          scrollController.jumpTo(0);
        });
      }
    }
    _safeNotifyListeners();

    if (_model.playMode == PlayMode.voiceControlled) {
      _isVoiceControlled = true;
      try {
        if (!_speechService.isListening) {
          await _speechService.startListening();
        }
      } catch (e) {
        debugPrint('语音监听启动失败(已拦截): $e');
      }
    }

    _startContinuousScroll();
    return true;
  }

  void _pausePlaying() {
    debugPrint('>>> _pausePlaying');
    _pausePlayback();
  }

  void _pausePlayback() {
    _stopScroll();
    _model = _model.copyWith(isPlaying: false);
    _safeNotifyListeners();
  }

  void _resumePlaying() {
    debugPrint('>>> _resumePlaying');
    _model = _model.copyWith(isPlaying: true);
    _lastVoiceActivity = DateTime.now();
    _startContinuousScroll();
    _safeNotifyListeners();
  }

  /// 暂停播放但保留语音指令监听（语音模式下）。
  Future<void> stopPlaying() async {
    debugPrint('>>> stopPlaying');
    _pausePlayback();
    _isVoiceControlled = _model.playMode == PlayMode.voiceControlled;
  }

  /// 离开提词页时完全关闭语音监听。
  Future<void> exitTeleprompter() async {
    debugPrint('>>> exitTeleprompter');
    _pausePlayback();
    _isVoiceControlled = false;
    await _speechService.stopListening();
  }

  Future<bool> togglePlay() async {
    if (_model.isPlaying) {
      await stopPlaying();
      return true;
    }
    return startPlaying(resetProgress: true);
  }

  void reset() {
    _stopScroll();
    _model = _model.copyWith(isPlaying: false);
    _sessionTranscript = '';
    _isVoiceControlled = _model.playMode == PlayMode.voiceControlled;
    _voiceProgress = 0;
    _voiceTargetOffset = 0;
    _alignMissCount = 0;
    _lastVoiceActivity = DateTime.fromMillisecondsSinceEpoch(0);
    if (scrollController.hasClients) {
      _withProgrammaticScroll(() {
        scrollController.jumpTo(0);
      });
    }
    _safeNotifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _scrollTimer?.cancel();
    _snapScrollTimer?.cancel();
    scrollController.removeListener(_onUserScroll);
    unawaited(_speechService.disposeAsync());
    scrollController.dispose();
    super.dispose();
  }
}
