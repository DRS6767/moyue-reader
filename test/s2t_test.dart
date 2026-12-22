// 简→繁 转换（v1.26.41）。
//
// 钉住四类行为，任何一条被改坏都会在真机上表现为「繁体开关一开满屏错字」：
// 1. 一对多字必须走词组：「头发」不能变「头發」。
// 2. 锁定条目要挡住单字层：「皇后」不能变「皇後」。
// 3. 生僻/常用字都要覆盖到（单字表 4012 条）。
// 4. 已经是繁体的文本原样返回同一个对象 —— 调用方靠 `identical` 判「没变」。
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/s2t.dart';

void main() {
  setUpAll(S2T.warmUp);

  test('词表规模没有塌方', () {
    final (chars, phrases) = S2T.size;
    expect(chars, greaterThan(3900));
    expect(phrases, greaterThan(9000));
    expect(S2T.ready, isTrue);
  });

  test('一对多：词组优先于单字', () {
    // 「发」单字首候选是「發」，只有词组表能给「頭髮」「頭髮」。
    expect(S2T.convert('头发'), '頭髮');
    expect(S2T.convert('发现'), '發現');
    expect(S2T.convert('出发'), '出發');
    // 「干」单字首候选是「幹」，词组纠正成「乾淨」「乾淨」。
    expect(S2T.convert('干净'), '乾淨');
    expect(S2T.convert('饼干'), '餅乾');
  });

  test('锁定条目挡住单字层的误判', () {
    expect(S2T.convert('皇后'), '皇后');
    expect(S2T.convert('皇后娘娘'), '皇后娘娘');
    // 「一了百了」「了」这类：
    expect(S2T.convert('了不起'), '了不起');
  });

  test('常规单字', () {
    expect(S2T.convert('简体中文'), '簡體中文');
    expect(S2T.convert('这个国家'), '這個國家');
    expect(S2T.convert('学习'), '學習');
    expect(S2T.convert('时间'), '時間');
  });

  test('已经是繁体：原样返回同一个对象', () {
    const src = '臺灣輕小說與圖書館';
    final out = S2T.convert(src);
    expect(out, src);
    expect(identical(out, src), isTrue);
  });

  test('空串与无待转字的文本走零拷贝分支', () {
    expect(identical(S2T.convert(''), ''), isTrue);
    const abc = 'hello 123';
    expect(identical(S2T.convert(abc), abc), isTrue);
  });

  test('扩展 B 区字不会被代理对拆坏', () {
    // 生僻字在 UTF-16 里占两个 code unit，按 codeUnit 查表会永远落空。
    const src = '兰𧶧';
    final out = S2T.convert(src);
    expect(out.contains('𧶧'), isTrue, reason: '代理对字必须原样保留');
  });
}
