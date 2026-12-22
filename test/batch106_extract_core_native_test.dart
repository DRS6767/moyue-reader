/// 批 106：抽取核心 `extractFromHtml` 原生接线（`ExtractCoreNative` /
/// `han_extract_core`）与 Dart 回落语义回归。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/extract_core.dart';
import 'package:moyue_reader/assistant/tools/extract_core_native.dart';
import 'package:moyue_reader/core/clean_rule.dart';

void main() {
  tearDown(() {
    ExtractCoreNative.debugExtractOverride = null;
    setUserCleanRules(const []);
  });

  test('han_extract_core 源检查：Rust 导出、模块声明、伪类闸门与 Dart 接线', () {
    final lib = File('tool/hanmap_rs/src/lib.rs').readAsStringSync();
    expect(lib, contains('pub mod extract_core;'));
    final ffi = File('tool/hanmap_rs/src/extract_core.rs').readAsStringSync();
    expect(ffi, contains('pub unsafe extern "C" fn han_extract_core('));
    expect(ffi, contains('extract_core_dom('));
    final rule = File('tool/hanmap_rs/src/rule.rs').readAsStringSync();
    expect(rule, contains('pub(crate) fn extract_core_dom('));
    expect(rule, contains('fn extract_walk(doc: &Doc'));
    expect(rule, contains('fn extract_risky_pseudo('));
    expect(rule, contains('fn inner_html_filtered('));
    expect(rule, contains('fn extract_strip_tags('));
    final tidy = File('tool/hanmap_rs/src/article_tidy.rs').readAsStringSync();
    expect(tidy, contains('pub(crate) fn tidy_slices('));
    final dart = File('lib/assistant/tools/extract_core.dart').readAsStringSync();
    expect(dart, contains('if (userCleanRules.isEmpty) {'));
    expect(dart, contains('final native = ExtractCoreNative.extract('));
    final native = File(
      'lib/assistant/tools/extract_core_native.dart',
    ).readAsStringSync();
    expect(
      native,
      contains("lookupFunction<_ExtractC, _ExtractD>('han_extract_core')"),
    );
    expect(native, contains("selector.contains('\\u0000')"));
    // 对拍语料 + 脚本在仓库里（批 106 原生结果以此为准）。
    expect(
      File('tool/hanmap_rs/verify_extract_core106.mjs').existsSync(),
      isTrue,
    );
    expect(
      File('tool/hanmap_rs/extract106_cases.json').existsSync(),
      isTrue,
    );
  });

  test('Dart 回落语义：正文 / html / 未知 attr / strip / all+join', () {
    const html =
        '<div id="c"><h1>标题文字</h1><p>第一段正文<em>强调</em>结束</p>'
        '<p>中间段落正文</p><div class="ad">广告点击下载</div><p>第二段正文</p></div>';
    final text = extractFromHtml(html, selector: '#c', strip: ['.ad']);
    expect(text.matched, 1);
    expect(text.text, '标题文字\n第一段正文强调结束\n中间段落正文\n第二段正文');

    final parts = extractFromHtml(
      html,
      selector: '#c p',
      all: true,
      join: '|',
    );
    expect(parts.matched, 3);
    // text 走 cleanBodyLines，join 参数不参与（只影响 html / href / src 分支）。
    expect(parts.text, '第一段正文强调结束\n中间段落正文\n第二段正文');

    final asHtml = extractFromHtml(html, selector: '#c p', attr: 'html');
    expect(asHtml.text, '第一段正文<em>强调</em>结束');

    // 未知 attr 走 Dart switch default：收集 innerHtml，再因为 a != 'text' 直接 join。
    final unknown = extractFromHtml(html, selector: '#c p', attr: 'class');
    expect(unknown.text, '第一段正文<em>强调</em>结束');

    // href 基于 baseUrl 解析成绝对地址。
    final links = extractFromHtml(
      '<div><a href="/b/2.html">二</a><a href="3.html">三</a></div>',
      selector: 'a',
      attr: 'href',
      all: true,
      baseUrl: 'https://ex.com/a/1.html',
    );
    expect(links.text, 'https://ex.com/b/2.html\nhttps://ex.com/a/3.html');
    expect(links.matched, 2);
  });

  test('debugExtractOverride 生效：原生可用时直接采用原生输出', () {
    final seen = <Map<String, Object?>>[];
    ExtractCoreNative.debugExtractOverride =
        ({
          required html,
          required selector,
          required attr,
          required strip,
          required all,
          required join,
          required baseUrl,
        }) {
          seen.add({
            'selector': selector,
            'attr': attr,
            'strip': strip,
            'all': all,
            'join': join,
            'baseUrl': baseUrl,
          });
          return const ExtractNativeResult(text: '原生结果', matched: 7);
        };
    final out = extractFromHtml(
      '<p>x</p>',
      selector: '#c',
      attr: 'text',
      strip: ['.ad'],
      all: true,
      join: ',',
      baseUrl: 'https://ex.com/',
    );
    expect(out.text, '原生结果');
    expect(out.matched, 7);
    expect(seen, hasLength(1));
    expect(seen.single['selector'], '#c');
    expect(seen.single['strip'], ['.ad']);
    expect(seen.single['all'], true);
    expect(seen.single['baseUrl'], 'https://ex.com/');
  });

  test('debugExtractOverride 返回 null 或抛异常时回落 Dart 实现', () {
    ExtractCoreNative.debugExtractOverride =
        ({
          required html,
          required selector,
          required attr,
          required strip,
          required all,
          required join,
          required baseUrl,
        }) => null;
    expect(extractFromHtml('<p>回落正文</p>', selector: 'p').text, '回落正文');
    ExtractCoreNative.debugExtractOverride =
        ({
          required html,
          required selector,
          required attr,
          required strip,
          required all,
          required join,
          required baseUrl,
        }) => throw StateError('boom');
    expect(extractFromHtml('<p>回落正文</p>', selector: 'p').text, '回落正文');
  });

  test('存在用户清洗规则时不走原生，规则照常生效', () {
    var called = 0;
    ExtractCoreNative.debugExtractOverride =
        ({
          required html,
          required selector,
          required attr,
          required strip,
          required all,
          required join,
          required baseUrl,
        }) {
          called++;
          return const ExtractNativeResult(text: '不该出现', matched: 1);
        };
    setUserCleanRules(const [CleanRule(pattern: r'广告', replacement: '')]);
    final out = extractFromHtml('<div><p>正文内容</p><p>广告尾巴</p></div>', selector: 'div');
    expect(called, 0);
    expect(out.text, '正文内容\n尾巴');
  });

  test('伪类不在白名单时走 Dart：:nth-child 序号 / :nth-of-type 抛错吞成 0 命中', () {
    const html = '<div id="c"><p>甲段正文</p><p>乙段正文</p></div>';
    // package:html 的 :nth-child(1) 命中第 2 个 p（原实现如此，原生侧遇伪类会回落）。
    expect(
      extractFromHtml(html, selector: '#c p:nth-child(1)').text,
      '乙段正文',
    );
    final thrown = extractFromHtml(html, selector: '#c p:nth-of-type(1)');
    expect(thrown.matched, 0);
    expect(thrown.text, '');
  });
}