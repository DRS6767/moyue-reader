/// 批 107：书旗目录解析原生接线（`ShuqiNative` / `han_shuqi_toc`）与
/// Dart 回落语义回归。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/shuqi_client.dart';
import 'package:moyue_reader/assistant/search/shuqi_native.dart';

void main() {
  tearDown(() {
    ShuqiNative.debugTocOverride = null;
  });

  test('han_shuqi_toc 源检查：Rust 导出、模块声明与 Dart 接线', () {
    final lib = File('tool/hanmap_rs/src/lib.rs').readAsStringSync();
    expect(lib, contains('pub mod shuqi;'));
    final rs = File('tool/hanmap_rs/src/shuqi.rs').readAsStringSync();
    expect(rs, contains('pub unsafe extern "C" fn han_shuqi_toc('));
    expect(rs, contains('pub fn parse_toc(html: &str, id: &str)'));
    expect(rs, contains('is_dart_space'));
    final dart = File('lib/assistant/search/shuqi_client.dart').readAsStringSync();
    expect(dart, contains("import 'shuqi_native.dart';"));
    expect(dart, contains('final native = ShuqiNative.parseToc(html: html, id: id);'));
    final native = File(
      'lib/assistant/search/shuqi_native.dart',
    ).readAsStringSync();
    expect(
      native,
      contains("lookupFunction<_TocC, _TocD>('han_shuqi_toc')"),
    );
    // 对拍语料 + 脚本在仓库里（批 107 原生结果以此为准）。
    expect(File('tool/hanmap_rs/verify_shuqi107.mjs').existsSync(), isTrue);
    expect(File('tool/hanmap_rs/shuqi107_cases.json').existsSync(), isTrue);
  });

  test('debugTocOverride 生效：原生可用时直接采用原生输出', () {
    final seen = <(String, String)>[];
    const html = '<a href="/reader?bid=77&amp;cid=5">回落章</a>';
    ShuqiNative.debugTocOverride = ({required html, required id}) {
      seen.add((html, id));
      return const [
        ShuqiTocEntry(cid: '5', name: '原生一章'),
        ShuqiTocEntry(cid: '6', name: '原生二章'),
      ];
    };
    final out = ShuqiClient.parseTocForTest(html, '77');
    expect(seen, [(html, '77')]);
    expect(out.map((c) => c.name).toList(), ['原生一章', '原生二章']);
    expect(out.map((c) => c.url).toList(), [
      'https://www.shuqi.com/reader?bid=77&cid=5',
      'https://www.shuqi.com/reader?bid=77&cid=6',
    ]);
    expect(out.every((c) => c.volume.isEmpty), isTrue);
  });

  test('debugTocOverride 返回 null 或抛异常时回落 Dart 实现', () {
    const html = '<a href="/reader?bid=9&amp;cid=1"> 第1章 </a>'
        '<a href="/reader?bid=9&amp;cid=1">重复</a>'
        '<a href="/reader?bid=9&amp;cid=2"><i>第2章</i></a>';
    ShuqiNative.debugTocOverride = ({required html, required id}) => null;
    final first = ShuqiClient.parseTocForTest(html, '9');
    expect(first.map((c) => c.name).toList(), ['第1章', '第2章']);
    ShuqiNative.debugTocOverride = ({required html, required id}) {
      throw StateError('boom');
    };
    final second = ShuqiClient.parseTocForTest(html, '9');
    expect(second.map((c) => c.name).toList(), ['第1章', '第2章']);
    expect(
      second.first.url,
      'https://www.shuqi.com/reader?bid=9&cid=1',
    );
  });

  test('Dart 回落语义（host 上原生不可用）：实体 / 标签 / 空白 / 去重', () {
    const html = '<ul>'
        '<li><a target="_blank" href="/reader?bid=53258&amp;cid=11">'
        '第1章 <i>开始</i></a></li>'
        '<li><a href="/reader?bid=53258&amp;cid=12">  第2章\n'
        ' &amp; 继续&nbsp;</a></li>'
        '<li><a href="/reader?bid=53258&amp;cid=11">重复</a></li>'
        '<li><a href="/reader?bid=53258&amp;cid=13">   </a></li>'
        '<li><a href="/reader?bid=53258&amp;cid=14">&#20013;&#25991;</a></li>'
        '</ul>';
    final out = ShuqiClient.parseTocForTest(html, '53258');
    expect(out.map((c) => c.name).toList(), [
      '第1章 开始',
      '第2章 & 继续',
      '中文',
    ]);
    expect(out.map((c) => c.url).toList(), [
      'https://www.shuqi.com/reader?bid=53258&cid=11',
      'https://www.shuqi.com/reader?bid=53258&cid=12',
      'https://www.shuqi.com/reader?bid=53258&cid=14',
    ]);
    // id 不匹配 / 空页。
    expect(ShuqiClient.parseTocForTest(html, '999').isEmpty, isTrue);
    expect(ShuqiClient.parseTocForTest('', '53258').isEmpty, isTrue);
  });
}