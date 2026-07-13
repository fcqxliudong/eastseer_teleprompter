import 'package:lpinyin/lpinyin.dart';

/// 把「干净字符」逐字转成无声调拼音音节，用于语音跟读的同音字回退匹配。
///
/// 关键约定：输出与输入**严格 1:1**（一个字符 → 一个音节 token），
/// 这样拼音 token 序列的下标可以直接复用汉字（干净字符）下标，
/// 上层的滚动定位逻辑完全不需要改动。
///
/// - 汉字 → 无声调拼音（如 「在/再」→ `zai`），同音字天然相等。
/// - 字母/数字 → 保持原字符（已由上层小写化）。
class PinyinTokenizer {
  PinyinTokenizer._();

  static final Map<String, String> _cache = {};
  static final RegExp _cjk = RegExp(r'[\u4e00-\u9fa5]');

  /// 把已归一化的「干净字符」串逐字转为音节列表，长度与输入字符数一致。
  static List<String> tokenize(String clean) {
    final tokens = List<String>.filled(clean.length, '', growable: false);
    for (var i = 0; i < clean.length; i++) {
      tokens[i] = _syllableOf(clean[i]);
    }
    return tokens;
  }

  static String _syllableOf(String ch) {
    if (!_cjk.hasMatch(ch)) return ch;

    final cached = _cache[ch];
    if (cached != null) return cached;

    String syllable;
    try {
      // getPinyinE 不会抛异常；无法转换时用原字符兜底。
      syllable = PinyinHelper.getPinyinE(
        ch,
        separator: '',
        defPinyin: ch,
        format: PinyinFormat.WITHOUT_TONE,
      );
      if (syllable.isEmpty) syllable = ch;
    } catch (_) {
      syllable = ch;
    }

    _cache[ch] = syllable;
    return syllable;
  }
}
