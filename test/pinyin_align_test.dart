import 'package:flutter_test/flutter_test.dart';
import 'package:eastseer_teleprompter/services/pinyin_tokenizer.dart';
import 'package:eastseer_teleprompter/services/script_aligner.dart';

void main() {
  test('pinyin tokenizer maps homophones to same syllable', () {
    expect(PinyinTokenizer.tokenize('在再'), ['zai', 'zai']);
    expect(PinyinTokenizer.tokenize('做作'), ['zuo', 'zuo']);
    // latin/digits passthrough
    expect(PinyinTokenizer.tokenize('a1'), ['a', '1']);
  });

  test('hanzi exact match advances', () {
    final script = '我在这里读稿子'.split('');
    final spoken = '我在这'.split('');
    final p = ScriptAligner.alignTokens(spoken, script, 0);
    expect(p, 3);
  });

  test('pinyin fallback matches homophone error in near window', () {
    final clean = ScriptAligner.normalize('我在这里读稿子');
    final scriptPinyin = PinyinTokenizer.tokenize(clean);

    // ASR heard 「再」instead of 「在」(homophone)
    final spokenPinyin = PinyinTokenizer.tokenize(
      ScriptAligner.normalize('我再这'),
    );
    final pinyin = ScriptAligner.alignTokens(spokenPinyin, scriptPinyin, 0);
    expect(pinyin, 3);
  });

  test('pinyin restores a contiguous recovery run broken by a homophone', () {
    // 要求 ≥6 连续命中时，中间同音错字会打断汉字匹配，拼音能救回。
    final clean = ScriptAligner.normalize('开场白开场白我在这里给大家读稿子');
    final scriptHanzi = clean.split('');
    final scriptPinyin = PinyinTokenizer.tokenize(clean);

    final spokenHanzi = ScriptAligner.normalize('我再这里给大').split('');
    final spokenPinyin = PinyinTokenizer.tokenize(
      ScriptAligner.normalize('我再这里给大'),
    );

    final hanzi = ScriptAligner.recoverTokens(
      spokenHanzi,
      scriptHanzi,
      0,
      minMatch: 6,
    );
    final pinyin = ScriptAligner.recoverTokens(
      spokenPinyin,
      scriptPinyin,
      0,
      minMatch: 6,
    );

    expect(hanzi, 0);
    expect(pinyin > 0, true);
  });
}
