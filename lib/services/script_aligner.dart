import 'dart:math' as math;

/// 将语音识别结果对齐到提词文稿中的阅读位置。
///
/// 匹配在「token 序列」上进行，token 可以是单个汉字/字母/数字（汉字模式），
/// 也可以是无声调拼音音节（拼音回退模式）。由于一个干净字符恒对应一个 token，
/// 返回的下标与「干净字符下标」一致，上层滚动定位逻辑无需改动。
///
/// 两个入口：
/// - [alignTokens]：常规「近距匹配」，只在锚点附近小窗口推进，稳、防跳。
/// - [recoverTokens]：掉队后的「追赶匹配」，要求更长的连续命中（强证据），
///   避免跳到远处相同字词。
class ScriptAligner {
  ScriptAligner._();

  static String normalize(String text) {
    return text
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll(RegExp(r'[^\u4e00-\u9fa5a-zA-Z0-9]'), '')
        .toLowerCase();
  }

  /// 常规近距匹配。
  ///
  /// [anchor] 当前阅读进度（token/干净字符下标）。
  /// [maxLookAhead] 最多向前推进多少个 token，限制单次跳跃幅度。
  static int alignTokens(
    List<String> spoken,
    List<String> script,
    int anchor, {
    int maxLookAhead = 36,
  }) {
    if (spoken.isEmpty || script.isEmpty) return anchor;

    final searchStart = math.max(0, anchor - 12);
    final searchEnd = math.min(script.length, anchor + maxLookAhead);
    return _matchInWindow(spoken, script, anchor, searchStart, searchEnd);
  }

  /// 掉队后的追赶匹配：在 [anchor, anchor+lookAhead] 内寻找识别序列尽可能长的
  /// 后缀出现处，要求长度 ≥ [minMatch]，取靠近 anchor 的最早出现。证据不足返回原锚点。
  static int recoverTokens(
    List<String> spoken,
    List<String> script,
    int anchor, {
    int lookAhead = 500,
    int minMatch = 4,
  }) {
    if (spoken.isEmpty || script.isEmpty) return anchor;
    if (spoken.length < minMatch) return anchor;

    final from = math.max(0, anchor);
    final end = math.min(script.length, anchor + lookAhead);
    final maxLen = math.min(spoken.length, 40);

    for (var len = maxLen; len >= minMatch; len--) {
      final suffix = spoken.sublist(spoken.length - len);
      final idx = _indexOfSub(script, suffix, from, end);
      if (idx >= 0 && idx + len <= end && idx + len > anchor) {
        return idx + len;
      }
    }
    return anchor;
  }

  /// 近距窗口内的匹配（后缀连续匹配 + 逐 token 容错），返回不小于 anchor 的最佳位置。
  static int _matchInWindow(
    List<String> s,
    List<String> f,
    int anchor,
    int searchStart,
    int searchEnd,
  ) {
    if (searchEnd <= searchStart) return anchor;

    var best = anchor;

    // 识别序列的后缀在窗口内做连续匹配（越长越优先）
    final maxSuffix = math.min(s.length, 32);
    for (var len = maxSuffix; len >= 1; len--) {
      final suffix = s.sublist(s.length - len);
      var pos = searchStart;
      while (pos <= searchEnd - len) {
        final idx = _indexOfSub(f, suffix, pos, searchEnd);
        if (idx < 0 || idx + len > searchEnd) break;
        final end = idx + len;
        if (end >= anchor - 1 && end > best) {
          best = end;
        }
        pos = idx + 1;
      }
      if (best > anchor) return best;
    }

    // 顺序逐 token 向前匹配（容错 ASR 错字/漏字），限制在窗口内
    final sequential = _sequentialForward(s, f, anchor, searchEnd);
    return math.max(best, sequential);
  }

  static int _sequentialForward(
    List<String> spoken,
    List<String> full,
    int anchor,
    int searchEnd,
  ) {
    var scriptIndex = math.max(0, anchor);
    var matched = 0;
    var lastMatchedEnd = anchor;

    for (var i = 0; i < spoken.length; i++) {
      final tok = spoken[i];
      if (scriptIndex >= searchEnd) break;
      final found = _indexOfToken(full, tok, scriptIndex, searchEnd);
      if (found < 0) continue;

      // 跳过距离过远的误匹配
      if (found - scriptIndex > 5) continue;

      scriptIndex = found + 1;
      matched++;
      lastMatchedEnd = scriptIndex;
    }

    // 需匹配到足够多的 token 才认为对齐成功，避免零散误匹配导致进度乱跳
    if (matched >= 2 && lastMatchedEnd > anchor) {
      return lastMatchedEnd;
    }
    return anchor;
  }

  /// 在 [from, end) 内查找 [tok] 首次出现的下标，找不到返回 -1。
  static int _indexOfToken(List<String> list, String tok, int from, int end) {
    for (var i = math.max(0, from); i < end && i < list.length; i++) {
      if (list[i] == tok) return i;
    }
    return -1;
  }

  /// 在 [from, end) 内查找子序列 [pat] 连续出现的起始下标，找不到返回 -1。
  static int _indexOfSub(List<String> list, List<String> pat, int from, int end) {
    if (pat.isEmpty) return -1;
    final limit = math.min(end, list.length) - pat.length;
    for (var i = math.max(0, from); i <= limit; i++) {
      var match = true;
      for (var j = 0; j < pat.length; j++) {
        if (list[i + j] != pat[j]) {
          match = false;
          break;
        }
      }
      if (match) return i;
    }
    return -1;
  }
}
