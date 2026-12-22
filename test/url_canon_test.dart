/// 抓页去重：URL 规范化 + 本轮台账。
///
/// 这两条坏掉的表现很"安静"：要么同一页被抓几十次（慢、被限流），要么
/// 反过来把两章不同的正文当成同一页（内容丢失）。所以分开钉死。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/turn_fetch_log.dart';
import 'package:moyue_reader/assistant/core/url_canon.dart';
import 'package:moyue_reader/assistant/tools/tool.dart';

void main() {
  group('canonUrl 规范化', () {
    test('去掉 fragment', () {
      expect(
        canonUrl('https://a.com/book/1#chapter2'),
        canonUrl('https://a.com/book/1'),
      );
    });

    test('host / scheme 大小写归一', () {
      expect(
        canonUrl('HTTPS://Example.COM/Path'),
        canonUrl('https://example.com/Path'),
      );
      // 路径大小写不被改动（中文站路径可能大小写敏感）
      expect(
        canonUrl('https://example.com/Path'),
        isNot(canonUrl('https://example.com/path')),
      );
    });

    test('去追踪参数，保留业务参数', () {
      final a = canonUrl('https://a.com/x?utm_source=wx&id=7&from=share');
      final b = canonUrl('https://a.com/x?id=7');
      expect(a, b);
    });

    test('page=1 与不写页码视为同一页', () {
      expect(canonUrl('https://a.com/list?page=1'), canonUrl('https://a.com/list'));
      // page=2 是不同的页，不能被合并
      expect(
        canonUrl('https://a.com/list?page=2'),
        isNot(canonUrl('https://a.com/list')),
      );
    });

    test('query 顺序不影响', () {
      expect(
        canonUrl('https://a.com/s?b=2&a=1'),
        canonUrl('https://a.com/s?a=1&b=2'),
      );
    });

    test('末尾多余斜杠归一，但根路径保留', () {
      expect(canonUrl('https://a.com/book/'), canonUrl('https://a.com/book'));
      expect(canonUrl('https://a.com/'), 'https://a.com/');
    });

    test('默认端口去掉，非默认端口保留', () {
      expect(canonUrl('https://a.com:443/x'), canonUrl('https://a.com/x'));
      expect(
        canonUrl('https://a.com:8443/x'),
        isNot(canonUrl('https://a.com/x')),
      );
    });

    test('幂等：规范化结果再规范一次不变', () {
      final once = canonUrl('https://A.com:443/B/?utm_id=9&page=1#f');
      expect(canonUrl(once), once);
    });

    test('残缺/非绝对地址不抛异常', () {
      expect(canonUrl(''), '');
      expect(canonUrl('  '), '');
      expect(canonUrl('/relative/path'), '/relative/path');
    });

    test('两章不同地址不会被合并（防误杀）', () {
      expect(
        sameUrl('https://a.com/book/1/2.html', 'https://a.com/book/1/3.html'),
        isFalse,
      );
    });
  });

  group('TurnFetchLog 本轮台账', () {
    test('第一次查为空，记录后可命中', () {
      final log = TurnFetchLog();
      expect(log.lookup('u1'), isNull);
      log.record('u1', const OpResult.ok('内容'), ok: true);
      expect(log.lookup('u1')?.message, '内容');
      expect(log.hitsOf('u1'), 1);
    });

    test('失败的页面不缓存（允许下次重试）', () {
      final log = TurnFetchLog();
      log.record('u1', const OpResult.fail('404'), ok: false);
      expect(log.lookup('u1'), isNull);
      expect(log.hitsOf('u1'), 1);
    });

    test('重复记录计入 hits', () {
      final log = TurnFetchLog();
      log.record('u1', const OpResult.ok('a'), ok: true);
      log.record('u1', const OpResult.ok('b'), ok: true);
      expect(log.hitsOf('u1'), 2);
      // 后写覆盖前写
      expect(log.lookup('u1')?.message, 'b');
    });

    test('clear 清空', () {
      final log = TurnFetchLog();
      log.record('u1', const OpResult.ok('a'), ok: true);
      log.clear();
      expect(log.lookup('u1'), isNull);
      expect(log.size, 0);
    });
  });
}
