import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:permission_handler/permission_handler.dart';
import '../models/teleprompter_model.dart';
import '../providers/teleprompter_provider.dart';
import '../services/hardware_scroll_service.dart';

class TeleprompterScreen extends StatefulWidget {
  const TeleprompterScreen({super.key});

  @override
  State<TeleprompterScreen> createState() => _TeleprompterScreenState();
}

class _TeleprompterScreenState extends State<TeleprompterScreen> {
  bool _showControls = true;
  bool _wasPlaying = false;
  double _fontSize = 48.0;
  double _scrollSpeed = 1.0;
  Timer? _hideControlsTimer;
  static const Duration _autoHideDelay = Duration(seconds: 3);
  final _hardwareScroll = HardwareScrollService.instance;
  TeleprompterProvider? _provider;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _provider ??= context.read<TeleprompterProvider>();
  }

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);

    _hardwareScroll.onPageScroll = _onHardwarePageScroll;
    
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _hardwareScroll.setEnabled(true);

      if (!mounted) return;
      final provider = _provider!;
      provider.addListener(_onProviderUpdate);
      _fontSize = provider.model.fontSize;
      _scrollSpeed = provider.model.scrollSpeed;
      
      if (provider.model.playMode == PlayMode.voiceControlled) {
        final canListen = await _requestPermissions(provider);
        if (canListen &&
            provider.speechInitialized &&
            !provider.speechService.isListening) {
          await provider.startListeningForCommands();
        }
      }
    });
  }
  
  @override
  void dispose() {
    _hideControlsTimer?.cancel();
    _provider?.removeListener(_onProviderUpdate);
    _hardwareScroll.onPageScroll = null;
    unawaited(_hardwareScroll.setEnabled(false));
    unawaited(_provider?.exitTeleprompter());
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _onProviderUpdate() {
    if (!mounted) return;
    final isPlaying = _provider?.model.isPlaying ?? false;
    if (isPlaying && !_wasPlaying && _showControls) {
      _startAutoHideTimer();
    }
    _wasPlaying = isPlaying;
  }

  void _onHardwarePageScroll(String direction) {
    if (!mounted) return;
    final provider = context.read<TeleprompterProvider>();
    _cancelAutoHideTimer();
    if (direction == 'up') {
      provider.pageScrollUp();
    } else if (direction == 'down') {
      provider.pageScrollDown();
    }
    if (provider.model.isPlaying) {
      _startAutoHideTimer();
    }
  }
  
  void _startAutoHideTimer() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(_autoHideDelay, () {
      if (mounted && context.read<TeleprompterProvider>().model.isPlaying) {
        setState(() {
          _showControls = false;
        });
      }
    });
  }
  
  void _cancelAutoHideTimer() {
    _hideControlsTimer?.cancel();
  }

  Future<bool> _requestPermissions(TeleprompterProvider provider) async {
    final micStatus = await Permission.microphone.request();

    debugPrint('麦克风权限: $micStatus');

    if (micStatus.isGranted) {
      if (!provider.speechInitialized) {
        final success = await provider.ensureSpeechInitialized();
        if (!success && mounted) {
          _showSpeechNotAvailableDialog(provider);
          return false;
        }
      }
      return provider.speechInitialized;
    } else if (micStatus.isPermanentlyDenied) {
      if (mounted) {
        _showPermissionPermanentlyDeniedDialog();
      }
      return false;
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('请授予麦克风权限'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return false;
    }
  }

  void _showPermissionPermanentlyDeniedDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.mic_off, color: Colors.orange),
              SizedBox(width: 8),
              Text('麦克风权限被禁用'),
            ],
          ),
          content: const Text(
            '麦克风权限已被永久拒绝，需要在 iOS 系统设置中手动开启。\n\n'
            '设置路径：设置 → 隐私与安全性 → 麦克风 → 东方提词\n\n'
            '开启后请重新进入此页面。',
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                if (mounted) Navigator.of(context).pop();
              },
              child: const Text('退出提词'),
            ),
            ElevatedButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                openAppSettings();
              },
              child: const Text('去设置'),
            ),
          ],
        ),
      ),
    );
  }
  
  void _showSpeechNotAvailableDialog(TeleprompterProvider provider) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber, color: Colors.orange),
            SizedBox(width: 8),
            Text('语音识别不可用'),
          ],
        ),
        content: Text(
          provider.speechInitError ??
              (provider.speechService.lastError.isNotEmpty
                  ? provider.speechService.lastError
                  : '此设备不支持语音识别功能。建议切换到"手动播放"模式。'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('继续使用语音模式'),
          ),
          ElevatedButton(
            onPressed: () {
              provider.setPlayMode(PlayMode.manual);
              Navigator.pop(context);
            },
            child: const Text('切换到手动模式'),
          ),
        ],
      ),
    );
  }

  void _toggleControls() {
    setState(() {
      _showControls = !_showControls;
    });
    
    final provider = context.read<TeleprompterProvider>();
    if (_showControls && provider.model.isPlaying) {
      _startAutoHideTimer();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: true,
      child: Consumer<TeleprompterProvider>(
        builder: (context, provider, child) {
          return Scaffold(
            backgroundColor: provider.model.backgroundColor,
            body: OrientationBuilder(
              builder: (context, orientation) {
                final isLandscape = orientation == Orientation.landscape;
                return Stack(
                  children: [
                    _buildTeleprompterContent(provider),
                    if (_showControls) ...[
                      _buildControlOverlay(provider, isLandscape),
                      _buildStatusIndicator(provider),
                      _buildSettingsPanel(provider, isLandscape),
                    ],
                    _buildToggleControlsButton(),
                  ],
                );
              },
            ),
          );
        },
      ),
    );
  }

  Widget _buildTeleprompterContent(TeleprompterProvider provider) {
    final text = provider.model.text;
    
    if (text.isEmpty) {
      return Center(
        child: Text(
          '没有文本内容',
          style: TextStyle(color: provider.model.textColor, fontSize: 24),
        ),
      );
    }

    return GestureDetector(
      onTap: _toggleControls,
      child: Container(
        color: provider.model.backgroundColor,
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final viewportH = constraints.maxHeight;
              final topPad = viewportH * 0.5;
              final textWidth = constraints.maxWidth;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
                provider.updateLayout(
                  textWidth: textWidth,
                  viewportHeight: viewportH,
                );
              });

              return Transform(
                transform: Matrix4.identity()
                  ..setEntry(0, 0, provider.model.isMirrored ? -1.0 : 1.0),
                alignment: Alignment.center,
                child: SingleChildScrollView(
                  controller: provider.scrollController,
                  physics: const ClampingScrollPhysics(),
                  padding: EdgeInsets.fromLTRB(24, topPad, 24, topPad),
                  child: Text(
                    text,
                    style: TextStyle(
                      color: provider.model.textColor,
                      fontSize: provider.model.fontSize,
                      height: 1.8,
                      fontWeight: FontWeight.normal,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildToggleControlsButton() {
    return Positioned(
      top: 16,
      left: 16,
      child: SafeArea(
        child: Row(
          children: [
            GestureDetector(
              onTap: _toggleControls,
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.5),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  _showControls ? Icons.visibility_off : Icons.visibility,
                  color: Colors.white,
                  size: 24,
                ),
              ),
            ),
            const SizedBox(width: 12),
            GestureDetector(
              onTap: () {
                Navigator.of(context).pop();
              },
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.5),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.arrow_back,
                  color: Colors.white,
                  size: 24,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildControlOverlay(TeleprompterProvider provider, bool isLandscape) {
    return Positioned(
      bottom: 0,
      left: 0,
      right: 0,
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.transparent,
              Colors.black.withValues(alpha: 0.8),
            ],
          ),
        ),
        padding: EdgeInsets.all(isLandscape ? 24.0 : 16.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListenableBuilder(
              listenable: Listenable.merge([
                provider,
                provider.scrollController,
              ]),
              builder: (context, _) =>
                  _buildHorizontalProgressBar(provider),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
            _buildControlButton(
              icon: Icons.home,
              label: '返回',
              onPressed: () {
                Navigator.of(context).pop();
              },
            ),
            if (provider.model.playMode == PlayMode.manual) ...[
              _buildControlButton(
                icon: Icons.keyboard_arrow_up,
                label: '上移',
                onPressed: () => provider.scrollUp(),
              ),
            ],
            _buildPlayButton(provider),
            if (provider.model.playMode == PlayMode.manual) ...[
              _buildControlButton(
                icon: Icons.keyboard_arrow_down,
                label: '下移',
                onPressed: () => provider.scrollDown(),
              ),
            ],
            _buildControlButton(
              icon: Icons.refresh,
              label: '重置',
              onPressed: () => provider.reset(),
            ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHorizontalProgressBar(TeleprompterProvider provider) {
    final progress = provider.scrollProgress;
    final percent = (progress * 100).round();
    final total = provider.totalCleanChars;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.linear_scale, color: Colors.white70, size: 16),
              const SizedBox(width: 6),
              Text(
                '阅读进度 $percent%',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
              const Spacer(),
              if (total > 0)
                Text(
                  '${provider.voiceProgress}/$total',
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            ),
            child: Slider(
              value: progress,
              min: 0,
              max: 1,
              activeColor: provider.model.textColor.withValues(alpha: 0.9),
              inactiveColor: Colors.white24,
              onChanged: (value) {
                _cancelAutoHideTimer();
                provider.seekToProgress(value);
              },
              onChangeStart: (_) => _cancelAutoHideTimer(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPlayButton(TeleprompterProvider provider) {
    final isPlaying = provider.model.isPlaying;
    
    return Container(
      decoration: BoxDecoration(
        color: isPlaying ? Colors.red : Colors.green,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: (isPlaying ? Colors.red : Colors.green).withValues(alpha: 0.5),
            blurRadius: 20,
            spreadRadius: 5,
          ),
        ],
      ),
      child: IconButton(
        iconSize: 48,
        icon: Icon(
          isPlaying ? Icons.pause : Icons.play_arrow,
          color: Colors.white,
        ),
        onPressed: () async {
          final started = await provider.togglePlay();
          if (!started && mounted) {
            final micStatus = await Permission.microphone.status;
            if (!mounted) return;
            if (micStatus.isPermanentlyDenied) {
              _showPermissionPermanentlyDeniedDialog();
            } else {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('请授予麦克风权限以使用语音控制'),
                  backgroundColor: Colors.red,
                ),
              );
            }
          }

          if (provider.model.isPlaying) {
            _startAutoHideTimer();
          } else {
            _cancelAutoHideTimer();
          }
        },
      ),
    );
  }

  Widget _buildControlButton({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
  }) {
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: Colors.white,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 28),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(fontSize: 11)),
        ],
      ),
    );
  }

  Widget _buildStatusIndicator(TeleprompterProvider provider) {
    final voiceMode = provider.model.playMode == PlayMode.voiceControlled;
    final hasError = voiceMode &&
        (!provider.speechInitialized || provider.hasSpeechUiError);
    final isListening = provider.speechService.isListening;
    
    return Positioned(
      top: 24,
      right: 24,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: hasError 
              ? Colors.red.withValues(alpha: 0.7)
              : Colors.black.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (voiceMode) ...[
              Icon(
                hasError
                    ? Icons.error_outline
                    : isListening
                        ? Icons.mic
                        : Icons.mic_none,
                color: hasError
                    ? Colors.white
                    : isListening
                        ? Colors.green
                        : Colors.grey,
                size: 18,
              ),
              const SizedBox(width: 6),
            ],
            Icon(
              provider.model.isMirrored ? Icons.flip : Icons.flip_outlined,
              color: provider.model.isMirrored ? Colors.yellow : Colors.grey,
              size: 18,
            ),
            const SizedBox(width: 6),
            Text(
              hasError
                  ? '语音错误'
                  : voiceMode && provider.speechInitialized
                      ? provider.speechService.currentModeName
                      : provider.model.isPlaying
                          ? '播放中'
                          : '已暂停',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSettingsPanel(TeleprompterProvider provider, bool isLandscape) {
    if (isLandscape) {
      return Positioned(
        top: 80,
        right: 16,
        child: _buildSettingsPanelContent(provider, 280),
      );
    } else {
      return Positioned(
        bottom: 100,
        left: 16,
        right: 16,
        child: _buildSettingsPanelContent(provider, double.infinity),
      );
    }
  }

  Widget _buildSettingsPanelContent(TeleprompterProvider provider, double width) {
    return Container(
      width: width,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            '实时调整',
            style: TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          _buildQuickSetting(
            icon: Icons.text_fields,
            label: '字体大小',
            value: _fontSize.round().toString(),
            slider: Slider(
              value: _fontSize,
              min: 24,
              max: 120,
              divisions: 24,
              activeColor: Colors.white,
              onChanged: (value) {
                setState(() {
                  _fontSize = value;
                });
                provider.setFontSize(value);
              },
            ),
          ),
          const SizedBox(height: 4),
          _buildQuickSetting(
            icon: Icons.speed,
            label: '滚动速度',
            value: _scrollSpeed.toStringAsFixed(1),
            slider: Slider(
              value: _scrollSpeed,
              min: 0.5,
              max: 3.0,
              divisions: 10,
              activeColor: Colors.white,
              onChanged: (value) {
                setState(() {
                  _scrollSpeed = value;
                });
                provider.setScrollSpeed(value);
              },
            ),
          ),
          const SizedBox(height: 8),
          _buildMirrorButton(provider),
          const SizedBox(height: 6),
          Row(
            children: [
              const Icon(Icons.bluetooth, color: Colors.white54, size: 14),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  Platform.isIOS
                      ? '外接键盘方向键：上下翻页'
                      : '音量键 / 蓝牙上一曲·下一曲：上下翻页',
                  style: const TextStyle(color: Colors.white54, fontSize: 10),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildQuickSetting({
    required IconData icon,
    required String label,
    required String value,
    required Widget slider,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, color: Colors.white70, size: 16),
            const SizedBox(width: 6),
            Text(
              label,
              style: const TextStyle(color: Colors.white70, fontSize: 11),
            ),
            const Spacer(),
            Text(
              value,
              style: const TextStyle(color: Colors.white, fontSize: 11),
            ),
          ],
        ),
        slider,
      ],
    );
  }

  Widget _buildMirrorButton(TeleprompterProvider provider) {
    return InkWell(
      onTap: () => provider.toggleMirror(),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
        decoration: BoxDecoration(
          color: provider.model.isMirrored
              ? Colors.blue.withValues(alpha: 0.3)
              : Colors.white.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: provider.model.isMirrored ? Colors.blue : Colors.white30,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.flip,
              color: provider.model.isMirrored ? Colors.blue : Colors.white70,
              size: 18,
            ),
            const SizedBox(width: 6),
            Text(
              provider.model.isMirrored ? '镜像已开启' : '开启镜像',
              style: TextStyle(
                color: provider.model.isMirrored ? Colors.blue : Colors.white70,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
