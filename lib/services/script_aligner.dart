import 'dart:math' as math;

/// 将语音识别结果对齐到提词文稿中的阅读位置。
///
/// 只在当前锚点附近的窗口内匹配，避免在文稿远处（如底部）匹配到
/// 相同字词而导致跳行/跳到底部。
class ScriptAligner {
  ScriptAligner._();

  static String normalize(String text) {
    return text
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll(RegExp(r'[^\u4e00-\u9fa5a-zA-Z0-9]'), '')
        .toLowerCase();
  }

  /// [anchor] 当前阅读进度（归一化字符索引）。
  /// [maxLookAhead] 最多允许向前推进多少个归一化字符，限制单次跳跃幅度。
  static int align(
    String spoken,
    String script,
    int anchor, {
    int maxLookAhead = 30,
  }) {
    final s = normalize(spoken);
    final f = normalize(script);

    if (s.isEmpty || f.isEmpty) return anchor;

    final searchStart = math.max(0, anchor - 12);
    final searchEnd = math.min(f.length, anchor + maxLookAhead);
    if (searchEnd <= searchStart) return anchor;

    var best = anchor;

    // 1. 整段识别文本在窗口内查找
    final directIndex = f.indexOf(s, searchStart);
    if (directIndex >= 0 && directIndex + s.length <= searchEnd) {
      best = math.max(best, directIndex + s.length);
    }

    // 2. 识别文本后缀匹配（适合离线分段识别），限制在窗口内
    final maxSuffix = math.min(s.length, 32);
    for (var len = maxSuffix; len >= 1; len--) {
      final suffix = s.substring(s.length - len);
      var pos = searchStart;
      while (pos <= searchEnd - len) {
        final idx = f.indexOf(suffix, pos);
        if (idx < 0 || idx + len > searchEnd) break;
        final end = idx + len;
        if (end >= anchor - 1 && end > best) {
          best = end;
        }
        pos = idx + 1;
      }
      if (best > anchor) return best;
    }

    // 3. 顺序逐字向前匹配（容错 ASR 错字/漏字），限制在窗口内
    final sequential = _sequentialForward(s, f, anchor, searchEnd);
    return math.max(best, sequential);
  }

  static int _sequentialForward(
    String spoken,
    String full,
    int anchor,
    int searchEnd,
  ) {
    var scriptIndex = math.max(0, anchor);
    var matched = 0;
    var lastMatchedEnd = anchor;

    for (var i = 0; i < spoken.length; i++) {
      final ch = spoken[i];
      if (scriptIndex >= searchEnd) break;
      final found = full.indexOf(ch, scriptIndex);
      if (found < 0 || found >= searchEnd) continue;

      // 跳过距离过远的误匹配
      if (found - scriptIndex > 8) continue;

      scriptIndex = found + 1;
      matched++;
      lastMatchedEnd = scriptIndex;
    }

    // 需匹配到足够多的字才认为对齐成功，避免零散误匹配导致进度乱跳
    if (matched >= 2 && lastMatchedEnd > anchor) {
      return lastMatchedEnd;
    }
    return anchor;
  }
}
