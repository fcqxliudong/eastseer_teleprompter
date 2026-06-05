# 东方提词（EastSeer Teleprompter）

> 「东方术士」专业提词器应用 —— 一款面向主播、讲师、演播者的智能语音跟读提词工具。

基于 Flutter 打造，跨 Android / iOS 平台；以"**跟着嘴巴走**"为核心，把"念稿—识别—自动滚屏"做成了一条丝滑闭环。

---

## 核心特色

### 1. 语音跟读自动滚屏 —— 念到哪，稿到哪

- **说话即翻页**：麦克风拾音 → 实时识别 → 智能匹配到原稿位置 → 屏幕自动滚动，**不再用手拨稿**。
- **三级匹配策略**（`lib/services/script_aligner.dart`）：
  1. 整段识别文本窗口内查找
  2. 识别文本后缀匹配（兼容分段识别）
  3. 顺序逐字前向匹配（容错错字/漏字）
- **仅在当前屏幕窗口内匹配**，杜绝"念一句跳到底部"的现象。
- **填充词自动剔除**：`嗯嗯 / 啊啊 / 呃呃 / 对对对` 等口头禅不污染进度。
- **停顿自动停滚**：连续 700 ms 无语音活动即保持画面不动，避免空隙中跑过头。

### 2. 三种语音识别模式 —— 总有一款适配你的环境

| 模式 | 说明 | 网络要求 | 典型场景 |
| ---- | ---- | -------- | -------- |
| **自动** | 优先系统在线，失败自动转离线 | 首次在线需联网 | 默认推荐，兼容性好 |
| **在线** | 调用系统语音（`speech_to_text`） | 需要 | 普通话标准、追求识别率 |
| **离线** | 本地 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) 流式 Zipformer | **完全离线** | 演播室、无网环境、隐私场景 |

- 离线模式使用 sherpa-onnx int8 量化的中文流式模型，首次启动自动下载约 130 MB（`model_manifest.json` 内置地址），后续启动即开即用。
- 模型从 `sherpa_model_manager.dart` 释放到 app 文档目录，**完全离线运行**，不向云端发送任何音频。
- 三种模式可一键切换，错误自动回退，UI 实时显示当前模式与状态。

### 3. 脚本热词自动生成 —— ASR 更懂你的稿子

- `lib/services/hotwords_builder.dart` 在每次新建文稿时自动从正文抽取 2~4 字高频词组作为热词。
- 长词组按字符长度加权（4 字 > 3 字 > 2 字），同时注入 `开始播放 / 暂停播放 / 停止播放 / 重新播放` 等控制指令词。
- 上限 80 条热词，让专有名词、行业术语、节目名称都能被准确识别。

### 4. 语音指令 —— 双手不离稿也能控制播放

| 指令 | 行为 |
| ---- | ---- |
| 「开始播放」 | 从头开始滚屏并启用语音跟随 |
| 「继续播放」 | 在暂停后继续滚屏 |
| 「暂停播放」 | 暂停滚屏（再次说"继续"则恢复） |
| 「停止播放」 | 停止滚屏与识别 |
| 「重新播放」 | 清空进度，从头开始 |

所有指令通过上述热词机制与正文一起参与识别，无需单独训练。

### 5. 丝滑滚动算法 —— 没有整屏跳页

- **60 fps 滚动定时器**（每 16 ms 一步）逐帧推进，**永不整屏跳页**。
- 滚动步长封顶 `_maxScrollStepPerFrame = 30 px`，距离越远步子越大，但有上限。
- 目标位置对齐到整行（按 `fontSize × 1.8` 行高取整），避免上下边缘切半行。
- 文本位置居屏幕 **35 %**（即中上部），给眼睛留出"往下看"的下半屏舒适区。
- 用户手指拖动 / 进度条跳转后自动 snap 到整行，并同步语音识别锚点。

### 6. 硬件外设全支持 —— 蓝牙翻页器、键盘、音量键

- **Android 原生拦截音量键**（`MethodChannel: com.eastseer.teleprompter/hardware_scroll_control`）：让任何"蓝牙上一曲/下一曲"遥控器直接当翻页器用。
- **键盘**：方向键 ↑↓、PageUp / PageDown 等同翻页。
- **280 ms 防抖**，避免连按误触。
- 提词页右上角图标实时显示「镜像 / 语音模式 / 错误」状态。

### 7. 演播室级显示设置

- **字号**：24 ~ 120 无级可调，提词页内可热改热生效。
- **滚速**：0.5 ~ 3.0 倍速。
- **配色**：6 套文字色 + 6 套演播室深色背景预设（黑、深蓝、午夜紫等），可同时设文字色与背景色。
- **镜像模式**：水平翻转文字，配合实体分光镜/反射玻璃使用。
- **横竖屏自适应**：横屏时设置面板靠右悬浮，竖屏时悬浮于控制栏上方。
- **沉浸式播放**：进入提词页自动 `SystemUiMode.immersiveSticky`，3 秒无操作自动隐藏控件，点击屏幕重新唤出。

### 8. 文稿管理 —— 多文稿、批量导入、GBK 兼容

- **多选导入** `.txt` / `.text` 文件（`file_picker` 插件）。
- **自动识别编码**：优先 UTF-8，发现 `U+FFFD` 替换字符则回退 GBK（`gbk_codec` 插件）—— 完美兼容 Windows 简体中文 txt。
- **本地存储**：`shared_preferences` 持久化保存所有文稿，无网络同步。
- **文稿列表**：
  - 搜索（标题 / 正文模糊匹配）
  - 4 种排序：更新时间、创建时间、标题、内容大小
  - 多选 / 全选 / 批量删除
  - 分页浏览（每页 10 条）
  - 当前正在编辑的文稿有高亮标识

### 9. 进度可视化与跳转

- 提词页底部进度条实时显示：
  - 百分比进度
  - 字符级 `voiceProgress / totalCleanChars`
- 拖动进度条任意跳转，位置计算精确到 TextPainter 的 `getOffsetForCaret`。
- 跳转后自动同步语音识别锚点，不会"跳到一半但语音还在追原位"。

### 10. 离线模型智能管理

- `lib/services/sherpa_model_manager.dart` 提供完整的"就绪"判定：
  - 检查文档目录是否存在 `model_version.json` 与版本号匹配
  - 每个模型文件按 `minSizeBytes` 校验大小（防止下载不完整）
  - 优先从 APK 安装包释放（仅当开发者把模型打进 assets）
  - 否则按 `packageUrl` 在线下载并自动解压 tar.bz2
- 状态机：`missing → preparing → incomplete / ready`，UI 全程可见。
- 模型文件总大小约 160 MB，但只下载一次，永久缓存。

### 11. 健壮性

- 在线识别遇 `error_client` 不会无限重试导致闪退：延迟 700 ms 单次重启。
- 临时性 ASR 错误（`isBlockingSpeechError == false`）自动忽略，不打断播放。
- 离开提词页自动 `stopListening + setEnabled(false)`，杜绝后台耗电。
- 麦克风权限拒绝时给出 SnackBar 与降级到手动模式的入口。

---

## 技术栈

| 类别 | 选型 |
| ---- | ---- |
| 框架 | Flutter 3.11+ / Dart 3 |
| 状态管理 | `provider` 6.x（`ChangeNotifier`） |
| 在线语音 | `speech_to_text` 7.x |
| 离线语音 | `sherpa_onnx` 1.10+（流式 Zipformer 中文 int8） |
| 文本处理 | `gbk_codec`（GBK ↔ UTF-8 兼容） |
| 文件 / 存储 | `file_picker` 8.x，`shared_preferences` 2.x，`path_provider` 2.x |
| 录音 / 解码 | `flutter_sound` 9.x（备用，未直接使用） |
| 网络 / 压缩 | `http` 1.x，`archive` 4.x（tar.bz2 解压） |
| 权限 | `permission_handler` 12.x |
| 图标 | `flutter_launcher_icons` 0.14 |

---

## 项目结构

```
lib/
├── main.dart                          # 应用入口，ChangeNotifierProvider 挂载
├── models/
│   ├── teleprompter_model.dart        # 提词状态模型（字体/速度/颜色/模式）
│   └── text_item.dart                 # 文稿数据模型
├── providers/
│   └── teleprompter_provider.dart     # 核心业务：滚屏控制 + 语音对齐
├── screens/
│   ├── home_screen.dart               # 首页：编辑文稿 + 模式与显示设置
│   ├── teleprompter_screen.dart       # 提词页：播放控制 + 进度条
│   ├── text_list_screen.dart          # 文稿列表：搜索/排序/分页
│   └── speech_test_screen.dart        # 语音测试页：调试识别效果
└── services/
    ├── unified_speech_service.dart    # 语音引擎统一入口
    ├── speech_service.dart            # 在线（系统）语音
    ├── offline_speech_service.dart    # 离线（sherpa-onnx）语音
    ├── sherpa_model_manager.dart      # 离线模型下载/校验/版本管理
    ├── script_aligner.dart            # 识别文本 → 原稿位置匹配
    ├── hotwords_builder.dart          # 文稿热词自动抽取
    ├── hardware_scroll_service.dart   # 蓝牙/音量键/键盘翻页
    ├── text_storage_service.dart      # 文稿本地持久化
    └── asset_file_copier.dart         # 大文件原生层拷贝
```

---

## 快速上手

```bash
# 1. 安装依赖
flutter pub get

# 2. Android 必装：授予麦克风权限后进入「语音控制」模式
#    iOS 需在 Info.plist 配置 NSMicrophoneUsageDescription 与 NSSpeechRecognitionUsageDescription

# 3. 首次以「离线」模式播放：自动从 GitHub Release 下载 ~130 MB 中文 Zipformer 模型

# 4. 推荐：先用「语音测试」页验证你的麦克风与识别效果
```

> 详细模型说明与手动打包方法见 [assets/sherpa/README.md](assets/sherpa/README.md)。

---

## 适用场景

- 直播带货 / 短视频口播
- 会议发言、演讲、培训
- 演播室新闻 / 财经播报
- 录播课程、访谈节目
- 法庭、婚礼、典礼等需要逐字稿的场合
- 任何想"照着念、解放双手"的场景
