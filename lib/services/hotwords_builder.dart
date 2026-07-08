/// 从提词文稿提取 Sherpa 热词，提升专有名词和文稿词汇识别率。
class HotwordsBuilder {
  static const int maxHotwords = 80;
  static const int maxPhraseLength = 4;

  static String buildFromScript(String script) {
    if (script.trim().isEmpty) return '';

    final clean = script.replaceAll(RegExp(r'[^\u4e00-\u9fa5a-zA-Z0-9]'), '');
    if (clean.isEmpty) return '';

    final scores = <String, int>{};

    for (int len = maxPhraseLength; len >= 2; len--) {
      for (int i = 0; i <= clean.length - len; i++) {
        final phrase = clean.substring(i, i + len);
        scores[phrase] = (scores[phrase] ?? 0) + len;
      }
    }

    for (int i = 0; i < clean.length; i++) {
      final ch = clean[i];
      scores[ch] = (scores[ch] ?? 0) + 1;
    }

    const commandWords = {
      '开始播放',
      '继续播放',
      '暂停播放',
      '停止播放',
      '重新播放',
    };

    final sorted = scores.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final selected = <String>[];
    for (final entry in sorted) {
      if (selected.length >= maxHotwords) break;
      if (entry.key.length < 2 && entry.key.length != 1) continue;
      if (commandWords.contains(entry.key)) continue;
      if (selected.contains(entry.key)) continue;
      selected.add(entry.key);
    }

    return selected.join(' ');
  }
}
