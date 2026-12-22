/// 锁定「文库数据是乱码」这个回归点。
///
/// 站点是 GBK；WebView 桥接早期用 `Response.text()` 按 UTF-8 解码，中文全变
/// 乱码。现在 JS 侧回传 base64 原始字节，Dart 侧统一走 WenkuParser.decode。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/wenku/wenku_bridge.dart';
import 'package:moyue_reader/wenku/wenku_parser.dart';

void main() {
  const chinese = '轻小说文库 · 关于我转生变成史莱姆这档事';

  group('站点编码判定', () {
    test('GBK 字节能还原中文，不是乱码', () {
      final bytes = Uint8List.fromList(gbk.encode('<title>$chinese - 文库</title>'));
      final html = WenkuParser.decode(bytes);
      expect(html, contains(chinese));
      expect(html, isNot(contains('\uFFFD')));
    });

    test('UTF-8 页面不会被误判成 GBK', () {
      final html = WenkuParser.decode(utf8.encode('<title>$chinese</title>'));
      expect(html, contains(chinese));
    });

    test('按 UTF-8 强解 GBK 会产生替换字符（这正是旧实现乱码的原因）', () {
      final broken = utf8.decode(gbk.encode(chinese), allowMalformed: true);
      expect(broken, isNot(equals(chinese)));
      expect(broken, contains('\uFFFD'));
    });
  });

  group('WebView 桥接字节回传', () {
    test('base64 载荷还原后交给解码器，中文完整', () {
      final payload = base64.encode(gbk.encode('<caption>$chinese</caption>'));
      final bytes = WenkuBridge.decodePayload(payload);
      expect(bytes.length, greaterThan(0));
      expect(WenkuParser.decode(bytes), contains(chinese));
    });

    test('非法 base64 抛异常而不是静默返回乱码', () {
      expect(() => WenkuBridge.decodePayload('%%%'), throwsA(isA<FormatException>()));
    });
  });
}
