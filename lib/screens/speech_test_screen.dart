import 'dart:async';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import '../providers/teleprompter_provider.dart';
import '../services/unified_speech_service.dart';
import '../services/sherpa_model_manager.dart';

class SpeechTestScreen extends StatefulWidget {
  const SpeechTestScreen({super.key});

  @override
  State<SpeechTestScreen> createState() => _SpeechTestScreenState();
}

class _SpeechTestScreenState extends State<SpeechTestScreen> {
  final UnifiedSpeechService _speechService = UnifiedSpeechService();
  final List<String> _recognizedTexts = [];
  String _status = '未初始化';
  String _offlineModelStatus = '';
  bool _isListening = false;
  bool _isInitializing = false;
  SpeechMode _speechMode = SpeechMode.auto;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await context.read<TeleprompterProvider>().speechService.stopListening();
    });
    _refreshOfflineModelStatus();
  }

  @override
  void dispose() {
    _speechService.dispose();
    super.dispose();
  }

  Future<void> _refreshOfflineModelStatus() async {
    final message = await SherpaModelManager.instance.statusMessage();
    if (mounted) {
      setState(() {
        _offlineModelStatus = message;
      });
    }
  }

  void _bindCallbacks() {
    _speechService.onWordRecognized = (words) {
      setState(() {
        _recognizedTexts.add(words);
        _status = '识别到: $words';
      });
    };

    _speechService.onStartDetected = () {
      setState(() {
        _recognizedTexts.add('检测到指令: 开始播放');
        _status = '检测到: 开始播放';
      });
    };

    _speechService.onResumeDetected = () {
      setState(() {
        _recognizedTexts.add('检测到指令: 继续播放');
        _status = '检测到: 继续播放';
      });
    };

    _speechService.onPauseDetected = () {
      setState(() {
        _recognizedTexts.add('检测到指令: 暂停播放');
        _status = '检测到: 暂停播放';
      });
    };

    _speechService.onStopDetected = () {
      setState(() {
        _recognizedTexts.add('检测到指令: 停止播放');
        _status = '检测到: 停止播放';
      });
    };

    _speechService.onResetDetected = () {
      setState(() {
        _recognizedTexts.add('检测到指令: 重新播放');
        _status = '检测到: 重新播放';
      });
    };

    _speechService.onSessionReset = () {
      setState(() {
        _recognizedTexts.add('--- 会话分段 ---');
      });
    };

    _speechService.onError = (error) {
      setState(() {
        _error = error;
        _status = '错误: $error';
      });
    };
  }

  Future<void> _initSpeech() async {
    setState(() {
      _isInitializing = true;
      _status = '正在初始化...';
      _error = null;
    });

    _bindCallbacks();
    await _speechService.setMode(_speechMode);

    if (_speechMode == SpeechMode.offline) {
      final modelsReady = await _speechService.ensureOfflineModels(
        onProgress: (progress, message) {
          if (mounted) {
            setState(() {
              _status = message;
            });
          }
        },
      );
      if (!modelsReady) {
        setState(() {
          _isInitializing = false;
          _status = '离线模型未就绪';
          _error = _offlineModelStatus;
        });
        return;
      }
    }

    try {
      final success = await _speechService.initialize();
      await _refreshOfflineModelStatus();
      setState(() {
        _isInitializing = false;
        if (success) {
          _status = _speechService.useOffline
              ? '离线模式已就绪 (sherpa_onnx)'
              : '在线模式已就绪 (${_speechService.mode})';
        } else {
          _status = '初始化失败';
          _error = _speechService.lastError;
        }
      });
    } catch (e) {
      setState(() {
        _isInitializing = false;
        _status = '初始化异常: $e';
        _error = e.toString();
      });
    }
  }

  Future<void> _toggleListening() async {
    if (_isListening) {
      await _speechService.stopListening();
      setState(() {
        _isListening = false;
        _status = '已停止监听';
      });
    } else {
      final micStatus = await Permission.microphone.request();
      if (!micStatus.isGranted) {
        setState(() {
          _error = '麦克风权限被拒绝';
        });
        return;
      }

      final started = await _speechService.startListening();
      setState(() {
        _isListening = started;
        _status = started ? '正在监听...' : '监听启动失败';
        if (!started) {
          _error = _speechService.lastError;
        }
      });
    }
  }

  void _clearTexts() {
    setState(() {
      _recognizedTexts.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('语音识别测试'),
        backgroundColor: Colors.deepPurple,
        foregroundColor: Colors.white,
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildModeSelector(),
            const SizedBox(height: 12),
            _buildStatusCard(),
            const SizedBox(height: 16),
            _buildControlButtons(),
            const SizedBox(height: 16),
            const Text(
              '支持的语音指令:',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _buildCommandChip('开始播放'),
                _buildCommandChip('暂停播放'),
                _buildCommandChip('继续播放'),
                _buildCommandChip('停止播放'),
                _buildCommandChip('重新播放'),
              ],
            ),
            const SizedBox(height: 16),
            const Divider(),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  '识别结果:',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                ),
                TextButton.icon(
                  onPressed: _clearTexts,
                  icon: const Icon(Icons.clear_all),
                  label: const Text('清空'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: _recognizedTexts.isEmpty
                    ? const Center(
                        child: Text(
                          '暂无识别结果\n点击"开始监听"按钮开始测试',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.grey),
                        ),
                      )
                    : ListView.builder(
                        itemCount: _recognizedTexts.length,
                        itemBuilder: (context, index) {
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text(
                              '• ${_recognizedTexts[index]}',
                              style: const TextStyle(fontSize: 14),
                            ),
                          );
                        },
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildModeSelector() {
    return SegmentedButton<SpeechMode>(
      segments: const [
        ButtonSegment(
          value: SpeechMode.auto,
          label: Text('自动'),
          icon: Icon(Icons.auto_fix_high, size: 16),
        ),
        ButtonSegment(
          value: SpeechMode.online,
          label: Text('在线'),
          icon: Icon(Icons.cloud, size: 16),
        ),
        ButtonSegment(
          value: SpeechMode.offline,
          label: Text('离线'),
          icon: Icon(Icons.offline_bolt, size: 16),
        ),
      ],
      selected: {_speechMode},
      onSelectionChanged: _speechService.isInitialized
          ? null
          : (selection) {
              setState(() {
                _speechMode = selection.first;
              });
              if (_speechMode == SpeechMode.offline) {
                _refreshOfflineModelStatus();
              }
            },
    );
  }

  Widget _buildStatusCard() {
    Color statusColor = Colors.grey;
    if (_status.contains('就绪')) {
      statusColor = Colors.green;
    } else if (_status.contains('错误') || _status.contains('失败')) {
      statusColor = Colors.red;
    } else if (_status.contains('监听') || _status.contains('识别')) {
      statusColor = Colors.blue;
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  _isListening ? Icons.mic : Icons.mic_none,
                  color: _isListening ? Colors.red : Colors.grey,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '状态: $_status',
                    style: TextStyle(
                      fontSize: 16,
                      color: statusColor,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
            if (_speechMode == SpeechMode.offline && _offlineModelStatus.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                _offlineModelStatus,
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                '错误详情: $_error',
                style: const TextStyle(color: Colors.red, fontSize: 12),
              ),
            ],
            if (_speechService.isInitialized) ...[
              const SizedBox(height: 8),
              Text(
                '当前模式: ${_speechService.useOffline ? "离线 (sherpa_onnx)" : "在线 (系统语音)"}',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildControlButtons() {
    return Row(
      children: [
        Expanded(
          child: ElevatedButton.icon(
            onPressed: _isInitializing || _speechService.isInitialized
                ? null
                : _initSpeech,
            icon: _isInitializing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.settings),
            label: Text(_isInitializing ? '初始化中...' : '初始化'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.deepPurple,
              foregroundColor: Colors.white,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: ElevatedButton.icon(
            onPressed: _speechService.isInitialized ? _toggleListening : null,
            icon: Icon(_isListening ? Icons.stop : Icons.play_arrow),
            label: Text(_isListening ? '停止监听' : '开始监听'),
            style: ElevatedButton.styleFrom(
              backgroundColor: _isListening ? Colors.red : Colors.green,
              foregroundColor: Colors.white,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCommandChip(String command) {
    return Chip(
      label: Text(command),
      backgroundColor: Colors.deepPurple.shade50,
      side: BorderSide(color: Colors.deepPurple.shade200),
    );
  }
}
