import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/split.dart';

/// v1.23.92：阅读页换章时重建句子索引，从「整章切两遍句」改成「切一遍 +
/// [firstLineIsTitle]」。前者判「要不要把章名当朗读首段」靠的是
/// `withSpokenTitle(切句结果, 标题).length != 切句结果.length`，后者靠
/// [firstLineIsTitle]。两条判据必须给出同一个答案，否则会出现
/// 「听书念了标题、界面又画一遍」或反过来的偏差。
///
/// 这里把旧判据原样复刻成 [_titlePrefixedOld]，逐例与新判据对比。
bool _titlePrefixedOld(List<String> lines, String title) {
  final plain = <String>[];
  for (final l in lines) {
    plain.addAll(splitForSpeech(l));
  }
  return withSpokenTitle(plain, title).length != plain.length;
}

bool _titlePrefixedNew(List<String> lines, String title) =>
    spokenTitlePrepended(lines, title);

void main() {
  final cases = <(List<String>, String)>[
    // 正文首行就是标题：两边都应判为「不另插标题」（prefixed=false）
    (['第一章 初入江湖', '他推开门，风雪灌了进来。'], '第一章 初入江湖'),
    // 标题写法有空格差异，spokenKey 归一化后仍命中
    (['第 1 章  初入江湖', '正文。'], '第1章 初入江湖'),
    // 正文不含标题：两边都应判为「要另插标题」（prefixed=true）
    (['他推开门，风雪灌了进来。', '第二章的事下回再说。'], '第一章 初入江湖'),
    // 首行是纯装饰 / 空：不该被当成标题命中
    (['　　 ', '正文第一段。'], '第一章 初入江湖'),
    // 英文标题
    (['Chapter One', 'It was a cold night.'], 'Chapter One'),
    // 正文首行以标题开头但后面还有别的字（contains 命中）
    (['第一章 初入江湖（上）', '正文。'], '第一章 初入江湖'),
    // 空正文
    (<String>[], '第一章'),
    // 标题为空：不加
    (['随便一行'], ''),
  ];

  group('句子索引：判标题新判据 ≡ 旧判据', () {
    for (var i = 0; i < cases.length; i++) {
      final (lines, title) = cases[i];
      test('用例 $i：${lines.isEmpty ? "空正文" : lines.first} / "$title"', () {
        expect(
          _titlePrefixedNew(lines, title),
          _titlePrefixedOld(lines, title),
          reason: '新判据（firstLineIsTitle）与旧判据（withSpokenTitle 长度差）'
              '在「是否另插朗读标题」上必须一致',
        );
      });
    }
  });

  group('句子索引：累加下标与旧实现一致', () {
    // _segStarts 的累加规则：标题占 segment 0 → acc 从 1 起；否则从 0 起；
    // 每行无论是否标题都占一个起点，非图片行按切句数推进 acc。
    List<int> segStartsOld(List<String> lines, String title) {
      final prefixed = _titlePrefixedOld(lines, title);
      final starts = <int>[];
      var acc = prefixed ? 1 : 0;
      for (final l in lines) {
        if (isSpeakable(l)) {
          // isImageLine 在阅读页外不可见；这里用「能否切出句子」近似非图片行
          starts.add(acc);
          acc += splitForSpeech(l).length;
        } else {
          starts.add(acc);
        }
      }
      return starts;
    }

    test('单遍累加与两遍判标题后累加给出同一张表', () {
      final lines = ['第一章 开端', '第一段正文，有标点。', '第二段。'];
      // 新：先用 firstLineIsTitle 决定 acc 起点，再单遍累加（与阅读页一致）
      final prefixed = _titlePrefixedNew(lines, '第一章 开端');
      final starts = <int>[];
      var acc = prefixed ? 1 : 0;
      for (final l in lines) {
        starts.add(acc);
        if (isSpeakable(l)) acc += splitForSpeech(l).length;
      }
      expect(starts, segStartsOld(lines, '第一章 开端'));
    });
  });
}
