/// 批 92：Go 目录页结构化抽取 Rust 原生化 + 片段 HTML 自动补骨架。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/go_html_native.dart';

void main() {
  test('decodeGoTocPayload 解析卷/链接事件与空字段', () {
    final got = decodeGoTocPayload(
      '0\u0000V\u00001\u0000第一卷\u0000'
      'L\u0000/ch/1\u0000go(1)\u0000第一章\u0000ep\u0000第一章 在线阅读\u0000标题\u0000\u0000'
      'V\u00000\u0000\u0000V\u00001\u0000\u0000',
    );
    expect(got, isNotNull);
    expect(got!.length, 4);
    expect(got[0].isVolume, isTrue);
    expect(got[0].hasVolume, isTrue);
    expect(got[0].volume, '第一卷');
    expect(got[1].isVolume, isFalse);
    final link = got[1].link!;
    expect(link.href, '/ch/1');
    expect(link.onclick, 'go(1)');
    expect(link.text, '第一章');
    expect(link.klass, 'ep');
    expect(link.nameAttr, '第一章 在线阅读');
    expect(link.firstInner, '标题');
    expect(link.containerText, '');
    expect(got[2].isVolume, isTrue);
    expect(got[2].hasVolume, isFalse);
    expect(got[2].volume, '');
    expect(got[3].isVolume, isTrue);
    expect(got[3].hasVolume, isTrue);
    expect(got[3].volume, '');
  });

  test('decodeGoTocPayload 协议错误返回 null', () {
    expect(decodeGoTocPayload(''), isNull);
    expect(decodeGoTocPayload('0'), isNull);
    // 缺少结尾 NUL
    expect(decodeGoTocPayload('0\u0000V\u00001\u0000卷一'), isNull);
    // status 非 0
    expect(decodeGoTocPayload('1\u0000'), isNull);
    // V 字段不足
    expect(decodeGoTocPayload('0\u0000V\u00001\u0000'), isNull);
    // V 的 has 非 0/1
    expect(decodeGoTocPayload('0\u0000V\u00002\u0000卷一\u0000'), isNull);
    // L 字段不足（应为 8 个）
    expect(decodeGoTocPayload('0\u0000L\u0000/a\u0000b\u0000c\u0000'), isNull);
    // 未知事件
    expect(decodeGoTocPayload('0\u0000X\u0000'), isNull);
  });

  test('GoHtmlNative.toc 在非 Android 环境安全回落 null', () {
    expect(
      GoHtmlNative.toc(
        '<html><body><a href="/1">第一章</a></body></html>',
        spec: const GoTocSpec(linkSelector: 'a'),
      ),
      isNull,
    );
  });

  test('批 92 迁移的目录函数接入原生抽取并保留 DOM 回退', () {
    final src = File('lib/data/go_site_adapters.dart').readAsStringSync();
    String tocBodyOf(String fn) {
      final m = RegExp('Future<List<Chapter>> $fn\\(').firstMatch(src);
      expect(m, isNotNull, reason: '$fn 不存在');
      final next = RegExp(r'\nFuture<').firstMatch(src.substring(m!.end));
      return next == null
          ? src.substring(m.start)
          : src.substring(m.start, m.end + next.start);
    }

    const fns = <String>[
      '_linovelToc',
      '_lnovelToc',
      '_ltxswuToc',
      '_falooToc',
      '_ixdzsToc',
      '_n23qbToc',
      '_n8novelToc',
      '_esjToc',
      '_wenku8Toc',
      '_qidianToc',
      '_alphapolisToc',
    ];
    for (final fn in fns) {
      final body = tocBodyOf(fn);
      expect(
        body,
        anyOf(contains('GoHtmlNative.toc('), contains('GoHtmlNative.links(')),
        reason: '$fn 未接原生目录/链接抽取',
      );
      expect(body, contains('goDoc('), reason: '$fn 必须保留旧 so 的 DOM 回退');
    }

    final start = src.indexOf('List<Chapter> _ciweimaoParseTocHtml(');
    expect(start, isNonNegative);
    final next = RegExp(r'\nList<Chapter> _ciweimaoParseToc\(')
        .firstMatch(src.substring(start + 1));
    expect(next, isNotNull);
    final ciweimao = src.substring(start, start + 1 + next!.start);
    expect(ciweimao, contains('GoHtmlNative.toc('));
    expect(ciweimao, contains('_ciweimaoParseToc(goDoc(body)'));

    final cwToc = tocBodyOf('_ciweimaoToc');
    expect(cwToc, contains('_ciweimaoParseTocHtml('));
  });

  test('Rust 目录抽取对无 html/body 的片段自动补骨架', () {
    final rs = File('tool/hanmap_rs/src/rule.rs').readAsStringSync();
    final start = rs.indexOf('fn go_toc_dom(');
    expect(start, isNonNegative);
    final body = rs.substring(start, start + 1400);
    expect(body, contains('contains_ascii_case(html, "<html")'));
    expect(body, contains('<html><head></head><body>{html}</body></html>'));
  });
}