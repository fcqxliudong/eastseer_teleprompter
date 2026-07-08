import 'dart:io';
import 'dart:convert';
import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:provider/provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:gbk_codec/gbk_codec.dart';
import '../models/teleprompter_model.dart';
import '../models/text_item.dart';
import '../providers/teleprompter_provider.dart';
import '../services/text_storage_service.dart';
import '../services/unified_speech_service.dart';
import '../services/sherpa_model_manager.dart';
import 'teleprompter_screen.dart';
import 'text_list_screen.dart';
import 'speech_test_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final TextEditingController _textController = TextEditingController();
  final TextEditingController _titleController = TextEditingController();
  final TextStorageService _storageService = TextStorageService();
  
  double _fontSize = 48.0;
  double _scrollSpeed = 1.0;
  bool _isMirrored = false;
  Color _textColor = Colors.white;
  Color _backgroundColor = Colors.black;
  PlayMode _playMode = PlayMode.voiceControlled;
  SpeechMode _speechMode = SpeechMode.auto;
  String _offlineModelStatus = '';
  SherpaModelStatus _offlineModelState = SherpaModelStatus.missing;
  
  List<TextItem> _savedTexts = [];
  bool _isLoading = true;
  String? _editingId;

  final List<Color> _presetTextColors = [
    Colors.white,
    Colors.yellow,
    Colors.green,
    Colors.cyan,
    Colors.orange,
    Colors.pink,
  ];

  final List<Color> _presetBackgroundColors = [
    Colors.black,
    const Color(0xFF1a1a2e),
    const Color(0xFF16213e),
    const Color(0xFF0f3460),
    const Color(0xFF2d132c),
    const Color(0xFF1b1b2f),
  ];

  @override
  void initState() {
    super.initState();
    _loadSavedTexts();
    _refreshOfflineModelStatus();
  }

  Future<void> _refreshOfflineModelStatus({bool autoPrepare = false}) async {
    if (autoPrepare || _speechMode == SpeechMode.offline) {
      if (mounted) {
        setState(() {
          _offlineModelState = SherpaModelStatus.preparing;
          _offlineModelStatus = '正在从安装包释放离线模型...';
        });
      }

      await SherpaModelManager.instance.ensureReady(
        onProgress: (progress, message) {
          if (mounted) {
            setState(() {
              _offlineModelStatus = message;
            });
          }
        },
      );
    }

    final status = await SherpaModelManager.instance.getStatus();
    final message = await SherpaModelManager.instance.statusMessage();
    if (mounted) {
      setState(() {
        _offlineModelState = status;
        _offlineModelStatus = message;
      });
    }
  }

  Future<void> _loadSavedTexts() async {
    final texts = await _storageService.loadAllTexts();
    setState(() {
      _savedTexts = texts;
      _isLoading = false;
    });
  }

  @override
  void dispose() {
    _textController.dispose();
    _titleController.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['txt', 'text'],
        allowMultiple: true,
      );

      if (result != null && result.files.isNotEmpty) {
        final List<TextItem> importedItems = [];
        
        for (int i = 0; i < result.files.length; i++) {
          final fileResult = result.files[i];
          final Uint8List? bytes = fileResult.bytes ??
              (fileResult.path != null
                  ? await File(fileResult.path!).readAsBytes()
                  : null);
          if (bytes == null || bytes.isEmpty) continue;

          final fileName = fileResult.name.replaceAll('.txt', '').replaceAll('.text', '');
          
          String content = '';
          
          bool hasInvalidUtf8 = false;
          try {
            content = utf8.decode(bytes);
            for (int j = 0; j < content.length; j++) {
              if (content.codeUnitAt(j) == 0xFFFD) {
                hasInvalidUtf8 = true;
                break;
              }
            }
          } catch (e) {
            hasInvalidUtf8 = true;
          }
          
          if (hasInvalidUtf8) {
            try {
              content = gbk.decode(bytes);
            } catch (e) {
              content = String.fromCharCodes(bytes);
            }
          }
          
          if (content.trim().isNotEmpty) {
            final textItem = TextItem(
              id: '${DateTime.now().millisecondsSinceEpoch}_$i',
              title: fileName,
              content: content,
              createdAt: DateTime.now(),
            );
            importedItems.add(textItem);
            await _storageService.saveText(textItem);
          }
        }
        
        await _loadSavedTexts();
        
        if (importedItems.isNotEmpty) {
          final lastItem = importedItems.last;
          setState(() {
            _textController.text = lastItem.content;
            _titleController.text = lastItem.title;
            _editingId = lastItem.id;
          });
          
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('成功导入 ${importedItems.length} 个文本')),
            );
          }
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('读取文件失败: $e')),
        );
      }
    }
  }

  Future<void> _startTeleprompter() async {
    if (_textController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请输入或导入文本内容')),
      );
      return;
    }

    final provider = context.read<TeleprompterProvider>();
    provider.setText(_textController.text);
    provider.setFontSize(_fontSize);
    provider.setScrollSpeed(_scrollSpeed);
    provider.setMirror(_isMirrored);
    provider.setTextColor(_textColor);
    provider.setBackgroundColor(_backgroundColor);
    provider.setPlayMode(_playMode);

    if (_playMode == PlayMode.voiceControlled) {
      final micStatus = await Permission.microphone.request();
      if (!micStatus.isGranted) {
        if (!mounted) return;
        if (micStatus.isPermanentlyDenied) {
          _showMicPermanentlyDeniedDialog();
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('请授予麦克风权限以使用语音控制'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }

      final prepared = await _prepareSpeechService(provider);
      if (!prepared) return;
    } else {
      await provider.speechService.setMode(_speechMode);
    }

    if (!mounted) return;

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const TeleprompterScreen(),
      ),
    );
  }

  Future<bool> _prepareSpeechService(TeleprompterProvider provider) async {
    final showDownloadDialog =
        _speechMode == SpeechMode.offline &&
        _offlineModelState != SherpaModelStatus.ready;

    final progressNotifier = ValueNotifier<(double, String)>(
      (0.0, '正在准备语音服务...'),
    );

    if (showDownloadDialog && mounted) {
      unawaited(
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) {
            return ValueListenableBuilder<(double, String)>(
              valueListenable: progressNotifier,
              builder: (context, value, child) {
                return AlertDialog(
                  title: const Text('准备离线语音模型'),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      LinearProgressIndicator(
                        value: value.$1 > 0 ? value.$1 : null,
                      ),
                      const SizedBox(height: 12),
                      Text(value.$2),
                      const SizedBox(height: 8),
                      Text(
                        '首次使用需下载约 130MB，仅需一次',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      );
    }

    final success = await provider.prepareSpeech(
      mode: _speechMode,
      scriptText: _textController.text,
      onModelProgress: (progress, message) {
        progressNotifier.value = (progress, message);
      },
    );

    progressNotifier.dispose();

    if (showDownloadDialog && mounted) {
      Navigator.of(context, rootNavigator: true).pop();
    }

    await _refreshOfflineModelStatus();

    if (!success && mounted) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.error_outline, color: Colors.red),
              SizedBox(width: 8),
              Text('语音服务不可用'),
            ],
          ),
          content: Text(
            provider.speechInitError ??
                (_speechMode == SpeechMode.online
                    ? '此设备可能不支持系统在线语音识别。\n建议改用「自动」（优先在线、失败转离线）或「离线」模式。'
                    : _speechMode == SpeechMode.auto
                        ? '在线和离线语音识别均不可用。\n若使用离线，请先在首页释放离线模型。'
                        : '语音识别初始化失败，请检查麦克风权限或切换为手动模式。'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('知道了'),
            ),
            if (_speechMode == SpeechMode.offline)
              TextButton(
                onPressed: () async {
                  Navigator.pop(context);
                  await _downloadOfflineModelManually(provider);
                },
                child: const Text('重试下载'),
              ),
          ],
        ),
      );
      return false;
    }

    return true;
  }

  Future<void> _downloadOfflineModelManually(TeleprompterProvider provider) async {
    final progressNotifier = ValueNotifier<(double, String)>(
      (0.0, '正在下载离线模型...'),
    );

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return ValueListenableBuilder<(double, String)>(
          valueListenable: progressNotifier,
          builder: (context, value, child) {
            return AlertDialog(
              title: const Text('下载离线模型'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LinearProgressIndicator(value: value.$1 > 0 ? value.$1 : null),
                  const SizedBox(height: 12),
                  Text(value.$2),
                ],
              ),
            );
          },
        );
      },
    );

    final success = await SherpaModelManager.instance.ensureReady(
      onProgress: (progress, message) {
        progressNotifier.value = (progress, message);
      },
    );

    progressNotifier.dispose();

    if (mounted) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    await _refreshOfflineModelStatus();

    if (!success && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_offlineModelStatus),
          backgroundColor: Colors.red,
        ),
      );
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('离线模型已就绪')),
      );
    }
  }

  Future<void> _saveCurrentText() async {
    if (_textController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请输入文本内容')),
      );
      return;
    }

    final title = _titleController.text.trim().isEmpty
        ? '文本 ${DateTime.now().month}-${DateTime.now().day}'
        : _titleController.text.trim();

    DateTime createdAt = DateTime.now();
    if (_editingId != null) {
      for (final item in _savedTexts) {
        if (item.id == _editingId) {
          createdAt = item.createdAt;
          break;
        }
      }
    }

    final textItem = TextItem(
      id: _editingId ?? DateTime.now().millisecondsSinceEpoch.toString(),
      title: title,
      content: _textController.text,
      createdAt: createdAt,
      updatedAt: DateTime.now(),
    );

    await _storageService.saveText(textItem);
    await _loadSavedTexts();
    
    setState(() {
      _editingId = textItem.id;
    });

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('保存成功')),
      );
    }
  }

  void _loadText(TextItem item) {
    setState(() {
      _textController.text = item.content;
      _titleController.text = item.title;
      _editingId = item.id;
    });
  }

  void _newText() {
    setState(() {
      _textController.clear();
      _titleController.clear();
      _editingId = null;
    });
  }

  Future<void> _openTextList() async {
    final result = await Navigator.of(context).push<TextItem>(
      MaterialPageRoute(
        builder: (_) => TextListScreen(
          storageService: _storageService,
          currentId: _editingId,
        ),
      ),
    );
    
    await _loadSavedTexts();
    
    if (result != null) {
      _loadText(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('东方提词'),
        centerTitle: true,
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        actions: [
          IconButton(
            icon: const Icon(Icons.mic),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (context) => const SpeechTestScreen()),
              );
            },
            tooltip: '语音测试',
          ),
          IconButton(
            icon: const Icon(Icons.list_alt),
            onPressed: _openTextList,
            tooltip: '文本列表',
          ),
          IconButton(
            icon: const Icon(Icons.add),
            onPressed: _newText,
            tooltip: '新建',
          ),
          IconButton(
            icon: const Icon(Icons.save),
            onPressed: _saveCurrentText,
            tooltip: '保存',
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                children: [
                  if (_editingId != null || _titleController.text.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(
                        children: [
                          Icon(
                            Icons.article_outlined,
                            size: 18,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '当前: ${_titleController.text.isEmpty ? "未命名" : _titleController.text}',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.primary,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  _buildTitleInput(),
                  const SizedBox(height: 12),
                  _buildFilePickerButton(),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 200,
                    child: _buildTextInput(),
                  ),
                  const SizedBox(height: 16),
                  _buildSettingsPanel(),
                  const SizedBox(height: 16),
                  _buildStartButton(),
                ],
              ),
            ),
    );
  }

  Widget _buildTitleInput() {
    return TextField(
      controller: _titleController,
      decoration: InputDecoration(
        hintText: '标题（可选）',
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        filled: true,
        prefixIcon: const Icon(Icons.title),
      ),
    );
  }

  Widget _buildFilePickerButton() {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        onPressed: _pickFile,
        icon: const Icon(Icons.folder_open),
        label: const Text('导入文本文件（支持多选）'),
        style: ElevatedButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 16),
        ),
      ),
    );
  }

  Widget _buildTextInput() {
    return TextField(
      controller: _textController,
      maxLines: null,
      expands: true,
      textAlign: TextAlign.left,
      style: const TextStyle(fontSize: 16, height: 1.5),
      decoration: InputDecoration(
        hintText: '在此输入或粘贴文本内容...\n\n每行文字将作为独立的一行显示在提词器中。',
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        filled: true,
      ),
    );
  }

  Widget _buildSettingsPanel() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '显示设置',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
          ),
          const SizedBox(height: 16),
          _buildFontSizeSlider(),
          const SizedBox(height: 12),
          _buildScrollSpeedSlider(),
          const SizedBox(height: 16),
          _buildMirrorToggle(),
          const SizedBox(height: 16),
          _buildPlayModeSelector(),
          const SizedBox(height: 16),
          _buildSpeechModeSelector(),
          const SizedBox(height: 16),
          _buildColorPickers(),
        ],
      ),
    );
  }

  Widget _buildFontSizeSlider() {
    return Row(
      children: [
        const Icon(Icons.text_fields, size: 20),
        const SizedBox(width: 8),
        const Text('字体大小:', style: TextStyle(fontSize: 14)),
        Expanded(
          child: Slider(
            value: _fontSize,
            min: 24,
            max: 120,
            divisions: 24,
            label: _fontSize.round().toString(),
            onChanged: (value) {
              setState(() {
                _fontSize = value;
              });
            },
          ),
        ),
        SizedBox(
          width: 40,
          child: Text('${_fontSize.round()}', textAlign: TextAlign.right),
        ),
      ],
    );
  }

  Widget _buildScrollSpeedSlider() {
    return Row(
      children: [
        const Icon(Icons.speed, size: 20),
        const SizedBox(width: 8),
        const Text('滚动速度:', style: TextStyle(fontSize: 14)),
        Expanded(
          child: Slider(
            value: _scrollSpeed,
            min: 0.5,
            max: 3.0,
            divisions: 10,
            label: _scrollSpeed.toStringAsFixed(1),
            onChanged: (value) {
              setState(() {
                _scrollSpeed = value;
              });
            },
          ),
        ),
        SizedBox(
          width: 40,
          child: Text(_scrollSpeed.toStringAsFixed(1), textAlign: TextAlign.right),
        ),
      ],
    );
  }

  void _showMicPermanentlyDeniedDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.mic_off, color: Colors.orange),
            SizedBox(width: 8),
            Text('麦克风权限被禁用'),
          ],
        ),
        content: const Text(
          '麦克风权限已被永久拒绝，需要在系统设置中手动开启。\n\n'
          'iOS：设置 → 隐私与安全性 → 麦克风 → 东方提词\n'
          'Android：设置 → 应用 → 东方提词 → 权限 → 麦克风',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              openAppSettings();
            },
            child: const Text('去设置'),
          ),
        ],
      ),
    );
  }

  Widget _buildMirrorToggle() {
    return Material(
      color: Colors.transparent,
      child: SwitchListTile(
      title: const Text('镜像模式'),
      subtitle: const Text('文字水平翻转，配合反射板使用'),
      secondary: const Icon(Icons.flip),
      value: _isMirrored,
      onChanged: (value) {
        setState(() {
          _isMirrored = value;
        });
      },
      ),
    );
  }

  Widget _buildPlayModeSelector() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('播放模式:', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _buildModeButton(
                '语音控制',
                Icons.mic,
                PlayMode.voiceControlled,
                '根据语音自动滚动',
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _buildModeButton(
                '手动播放',
                Icons.touch_app,
                PlayMode.manual,
                '自动滚动或手动控制',
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildModeButton(String label, IconData icon, PlayMode mode, String subtitle) {
    final isSelected = _playMode == mode;
    return InkWell(
      onTap: () {
        setState(() {
          _playMode = mode;
        });
      },
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isSelected
              ? Theme.of(context).colorScheme.primaryContainer
              : Colors.transparent,
          border: Border.all(
            color: isSelected
                ? Theme.of(context).colorScheme.primary
                : Colors.grey.withValues(alpha: 0.3),
            width: 2,
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          children: [
            Icon(
              icon,
              color: isSelected
                  ? Theme.of(context).colorScheme.primary
                  : Colors.grey,
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                color: isSelected
                    ? Theme.of(context).colorScheme.primary
                    : null,
              ),
            ),
            Text(
              subtitle,
              style: TextStyle(
                fontSize: 10,
                color: Colors.grey[600],
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSpeechModeSelector() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('语音识别模式:', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _buildSpeechModeButton(
                '自动',
                Icons.auto_fix_high,
                SpeechMode.auto,
                '优先在线\n自动切换',
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _buildSpeechModeButton(
                '在线',
                Icons.cloud,
                SpeechMode.online,
                '系统语音\n需网络',
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _buildSpeechModeButton(
                '离线',
                Icons.offline_bolt,
                SpeechMode.offline,
                '本地识别\n无需网络',
              ),
            ),
          ],
        ),
        if (_speechMode == SpeechMode.offline) ...[
          const SizedBox(height: 10),
          _buildOfflineModelStatus(),
        ],
      ],
    );
  }

  Widget _buildOfflineModelStatus() {
    final isReady = _offlineModelState == SherpaModelStatus.ready;
    final isPreparing = _offlineModelState == SherpaModelStatus.preparing;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: isReady
            ? Colors.green.withValues(alpha: 0.12)
            : Colors.orange.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isReady ? Colors.green : Colors.orange,
        ),
      ),
      child: Row(
        children: [
          Icon(
            isReady
                ? Icons.check_circle_outline
                : isPreparing
                    ? Icons.hourglass_top
                    : Icons.download_outlined,
            size: 18,
            color: isReady ? Colors.green : Colors.orange,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _offlineModelStatus,
              style: TextStyle(
                fontSize: 12,
                color: isReady ? Colors.green.shade800 : Colors.orange.shade900,
              ),
            ),
          ),
          if (!isReady && !isPreparing)
            TextButton(
              onPressed: () async {
                await _refreshOfflineModelStatus(autoPrepare: true);
              },
              child: const Text('释放模型', style: TextStyle(fontSize: 12)),
            ),
        ],
      ),
    );
  }

  Widget _buildSpeechModeButton(String label, IconData icon, SpeechMode mode, String subtitle) {
    final isSelected = _speechMode == mode;
    return InkWell(
      onTap: () {
        setState(() {
          _speechMode = mode;
        });
        if (mode == SpeechMode.offline) {
          _refreshOfflineModelStatus(autoPrepare: true);
        }
      },
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isSelected
              ? Theme.of(context).colorScheme.primaryContainer
              : Colors.transparent,
          border: Border.all(
            color: isSelected
                ? Theme.of(context).colorScheme.primary
                : Colors.grey.withValues(alpha: 0.3),
            width: 2,
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          children: [
            Icon(
              icon,
              color: isSelected
                  ? Theme.of(context).colorScheme.primary
                  : Colors.grey,
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                color: isSelected
                    ? Theme.of(context).colorScheme.primary
                    : Colors.grey,
              ),
            ),
            Text(
              subtitle,
              style: TextStyle(
                fontSize: 10,
                color: Colors.grey[600],
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildColorPickers() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('文字颜色:', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
        const SizedBox(height: 8),
        _buildColorSelector(
          colors: _presetTextColors,
          selectedColor: _textColor,
          onColorSelected: (color) {
            setState(() {
              _textColor = color;
            });
          },
        ),
        const SizedBox(height: 16),
        const Text('背景颜色:', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
        const SizedBox(height: 8),
        _buildColorSelector(
          colors: _presetBackgroundColors,
          selectedColor: _backgroundColor,
          onColorSelected: (color) {
            setState(() {
              _backgroundColor = color;
            });
          },
        ),
      ],
    );
  }

  Widget _buildColorSelector({
    required List<Color> colors,
    required Color selectedColor,
    required Function(Color) onColorSelected,
  }) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: colors.map((color) {
        final isSelected = selectedColor.toARGB32() == color.toARGB32();
        return GestureDetector(
          onTap: () => onColorSelected(color),
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(
                color: isSelected ? Theme.of(context).colorScheme.primary : Colors.grey,
                width: isSelected ? 3 : 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.2),
                  blurRadius: 4,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: isSelected
                ? Icon(
                    Icons.check,
                    color: color.computeLuminance() > 0.5 ? Colors.black : Colors.white,
                    size: 20,
                  )
                : null,
          ),
        );
      }).toList(),
    );
  }

  Widget _buildStartButton() {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton(
        onPressed: _startTeleprompter,
        style: ElevatedButton.styleFrom(
          backgroundColor: Theme.of(context).colorScheme.primary,
          foregroundColor: Theme.of(context).colorScheme.onPrimary,
          padding: const EdgeInsets.symmetric(vertical: 20),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        child: const Text(
          '开始提词',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
      ),
    );
  }
}
