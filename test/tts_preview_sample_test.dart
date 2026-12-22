import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/preview_sample.dart';

void main() {
  group('previewSample', () {
    test('空输入用内置例句，保证不贴文字也能试音色', () {
      expect(previewSample('   \n  '), kPreviewFallback);
      expect(kPreviewFallback.isNotEmpty, isTrue);
    });

    test('短文本原样返回，去掉首尾空白', () {
      expect(previewSample('  今天天气不错。  '), '今天天气不错。');
    });

    test('长文本断在最后一个完整句末，不拦腰截断', () {
      final tail = '后面还有很长很长的内容' * 8;
      final r = previewSample('第一句话很短。$tail');
      expect(r, '第一句话很短。');
      expect(r.length, lessThan(60));
    });

    test('多句都在上限内时尽量多带几句', () {
      final tail = '丁' * 80;
      final r = previewSample('甲。乙。丙。$tail');
      expect(r, '甲。乙。丙。');
    });

    test('没有句末标点时按字符硬截，且不超过上限', () {
      final text = '甲乙丙丁' * 30;
      final r = previewSample(text);
      expect(r.runes.length, 60);
      expect(r, text.substring(0, 60));
    });

    test('标点太靠前时不会只取两三个字', () {
      final tail = '长' * 100;
      final r = previewSample('好。$tail');
      expect(r.runes.length, 60);
      expect(r.length, greaterThan(2));
    });

    test('换行也算断句位置', () {
      final tail = '正文' * 60;
      final r = previewSample('这一行是比较长的标题\n$tail');
      expect(r, '这一行是比较长的标题');
    });

    test('按 runes 截断，不会切坏 emoji / 生僻字', () {
      final text = '𠀀😀' * 50; // 每个字都是代理对 / 4 字节
      final r = previewSample(text);
      expect(r.runes.length, 60);
      expect(r.runes.every((c) => c == 0x20000 || c == 0x1F600), isTrue);
    });

    test('自定义上限生效', () {
      final r = previewSample('甲乙丙丁' * 10, maxChars: 10);
      expect(r.runes.length, 10);
    });
  });
}
