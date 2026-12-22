/// 书源订阅更新的纯逻辑测试。
///
/// 事故形态：一次自动更新把用户手动关掉的源重新打开、把用户自己改过的
/// 源覆盖掉、或者把上游已经下线的源直接删掉 —— 书架里的书当场取不到正文。
/// 这组用例把四条保护逐条钉住。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_sync.dart';

BookSource _src(
  String url, {
  String name = '源',
  String search = '/s?q=%s',
  String searchRule = '.result@.book',
  bool enabled = true,
}) => BookSource(
  name: name,
  url: url,
  enabled: enabled,
  searchUrl: search,
  ruleSearch: {'bookList': searchRule},
  ruleBookInfo: {'name': '.title'},
  ruleToc: {'chapterList': '.chapters@a'},
  ruleContent: {'content': '#content'},
);

void main() {
  group('规则指纹', () {
    test('同样的规则算出同样的指纹', () {
      expect(
        sourceFingerprint(_src('https://a.com')),
        sourceFingerprint(_src('https://a.com')),
      );
    });

    test('搜索规则变了，指纹就变', () {
      expect(
        sourceFingerprint(_src('https://a.com')),
        isNot(
          sourceFingerprint(_src('https://a.com', searchRule: '.new@.book')),
        ),
      );
    });

    test('正文规则变了，指纹就变', () {
      final a = _src('https://a.com');
      final b = BookSource(
        name: a.name,
        url: a.url,
        searchUrl: a.searchUrl,
        ruleSearch: a.ruleSearch,
        ruleBookInfo: a.ruleBookInfo,
        ruleToc: a.ruleToc,
        ruleContent: {'content': '#article'},
      );
      expect(sourceFingerprint(a), isNot(sourceFingerprint(b)));
    });

    test('只改名字 / 分组不算规则变化', () {
      // 上游给源改名、挪分组是常事，不该让用户看到「规则已更新」。
      expect(
        sourceFingerprint(_src('https://a.com', name: '旧名')),
        sourceFingerprint(_src('https://a.com', name: '新名')),
      );
    });

    test('规则键的书写顺序不影响指纹', () {
      final a = BookSource(
        name: 'x',
        url: 'https://a.com',
        ruleSearch: {'a': '1', 'b': '2'},
      );
      final b = BookSource(
        name: 'x',
        url: 'https://a.com',
        ruleSearch: {'b': '2', 'a': '1'},
      );
      expect(sourceFingerprint(a), sourceFingerprint(b));
    });
  });

  group('更新计划', () {
    test('本地没有的源算新增', () {
      final plan = planSourceUpdate(
        upstream: [_src('https://new.com')],
        local: [_src('https://old.com')],
        previousUrls: const {},
      );
      expect(plan.added.map((s) => s.url), ['https://new.com']);
      expect(plan.updated, isEmpty);
      expect(plan.changed, 1);
    });

    test('规则一致的源算无变化，不进计划', () {
      final plan = planSourceUpdate(
        upstream: [_src('https://a.com')],
        local: [_src('https://a.com')],
        previousUrls: {'https://a.com'},
      );
      expect(plan.isEmpty, isTrue);
      expect(plan.unchanged, 1);
    });

    test('规则改了算更新', () {
      final plan = planSourceUpdate(
        upstream: [_src('https://a.com', searchRule: '.new@.book')],
        local: [_src('https://a.com')],
        previousUrls: {'https://a.com'},
      );
      expect(plan.updated.map((s) => s.url), ['https://a.com']);
      expect(plan.added, isEmpty);
    });

    test('上游不再提供、本地还有的源算下线', () {
      final plan = planSourceUpdate(
        upstream: [_src('https://a.com')],
        local: [_src('https://a.com'), _src('https://gone.com')],
        previousUrls: {'https://a.com', 'https://gone.com'},
      );
      expect(plan.retired, ['https://gone.com']);
    });

    test('从没同步过的源不会被误判为下线', () {
      // previousUrls 为空 = 第一次同步，此时不能把本地任何源标成下线。
      final plan = planSourceUpdate(
        upstream: [_src('https://a.com')],
        local: [_src('https://a.com'), _src('https://mine.com')],
        previousUrls: const {},
      );
      expect(plan.retired, isEmpty);
    });

    test('用户自己导入的同址源不被上游覆盖', () {
      final plan = planSourceUpdate(
        upstream: [_src('https://a.com', searchRule: '.new@.book')],
        local: [_src('https://a.com')],
        previousUrls: {'https://a.com'},
        // a.com 不在内置集合里 = 用户自己导入的
        builtinUrls: const {},
      );
      expect(plan.updated, isEmpty);
      expect(plan.unchanged, 1);
    });
  });

  group('应用更新', () {
    test('新增源默认关闭（站点可用性未知，不替用户开）', () {
      final plan = SourceUpdatePlan(
        added: [_src('https://new.com')],
        updated: const [],
        retired: const [],
        unchanged: 0,
      );
      final out = applySourceUpdate([], plan: plan);
      expect(out.single.enabled, isFalse);
    });

    test('已知死源即使上游再次下发也不会导入', () {
      final plan = SourceUpdatePlan(
        added: [_src('https://dead.com')],
        updated: const [],
        retired: const [],
        unchanged: 0,
      );
      final out = applySourceUpdate(
        [],
        plan: plan,
        blockedUrls: const {'https://dead.com'},
      );
      expect(out, isEmpty);
    });

    test('实测通过的订阅源首次导入默认开启', () {
      final plan = SourceUpdatePlan(
        added: [_src('https://healthy.com')],
        updated: const [],
        retired: const [],
        unchanged: 0,
      );
      final out = applySourceUpdate(
        [],
        plan: plan,
        defaultEnabledUrls: const {'https://healthy.com'},
      );
      expect(out.single.enabled, isTrue);
    });

    test('更新规则时保留用户关掉的状态', () {
      // 这是最容易踩的一条：用户嫌某个源老超时把它关了，
      // 一次自动更新又把它拉起来，后台搜索又被拖慢。
      final plan = SourceUpdatePlan(
        added: const [],
        updated: [_src('https://a.com', searchRule: '.new@.book')],
        retired: const [],
        unchanged: 0,
      );
      final out = applySourceUpdate([
        _src('https://a.com', enabled: false),
      ], plan: plan);
      expect(out.single.enabled, isFalse);
      expect(out.single.ruleSearch['bookList'], '.new@.book');
    });

    test('更新规则时保留登录态标记', () {
      final plan = SourceUpdatePlan(
        added: const [],
        updated: [_src('https://a.com', searchRule: '.new@.book')],
        retired: const [],
        unchanged: 0,
      );
      final local = _src('https://a.com')..needsLogin = true;
      final out = applySourceUpdate([local], plan: plan);
      expect(out.single.needsLogin, isTrue);
    });

    test('不删除任何本地源', () {
      final plan = SourceUpdatePlan(
        added: const [],
        updated: const [],
        retired: ['https://gone.com'],
        unchanged: 0,
      );
      final out = applySourceUpdate([
        _src('https://a.com'),
        _src('https://gone.com'),
      ], plan: plan);
      expect(out.length, 2);
    });

    test('新增 + 更新同时发生时，列表顺序稳定', () {
      final plan = SourceUpdatePlan(
        added: [_src('https://new.com')],
        updated: [_src('https://b.com', searchRule: '.new@.book')],
        retired: const [],
        unchanged: 0,
      );
      final out = applySourceUpdate([
        _src('https://a.com'),
        _src('https://b.com'),
        _src('https://c.com'),
      ], plan: plan);
      expect(out.map((s) => s.url), [
        'https://a.com',
        'https://b.com',
        'https://c.com',
        'https://new.com',
      ]);
    });
  });

  group('订阅清单', () {
    test('默认订阅地址都是 https 且不重复', () {
      final urls = kDefaultSubscriptions.map((s) => s.url).toList();
      expect(urls.toSet().length, urls.length);
      for (final u in urls) {
        expect(u.startsWith('https://'), isTrue, reason: u);
      }
    });

    test('订阅的 toJson / fromJson 往返一致', () {
      const s = SourceSubscription(
        name: '测试',
        url: 'https://x.com/a.json',
        enabled: false,
        kind: '漫画',
      );
      final r = SourceSubscription.fromJson(s.toJson());
      expect(r.name, s.name);
      expect(r.url, s.url);
      expect(r.enabled, s.enabled);
      expect(r.kind, s.kind);
    });

    test('copyWith 只改开关，其余字段不动', () {
      const s = SourceSubscription(name: 'n', url: 'https://x.com', kind: '漫画');
      final off = s.copyWith(enabled: false);
      expect(off.name, 'n');
      expect(off.kind, '漫画');
      expect(off.enabled, isFalse);
    });
  });
}
