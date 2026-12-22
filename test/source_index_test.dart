import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/data/source_sync.dart';

const _host = 'https://books.test';
BookSource _source(String path, [String name = '源']) =>
    BookSource(name: name, url: '$_host$path');

void main() {
  test('精确地址优先于规范化地址，同主机的兜底按注册顺序取第一条', () {
    final fallback = _source('/first');
    final canonical = _source('/list/?q=1');
    final exact = _source('/list?q=1');
    final repo = SourceRepo()
      ..registerBuiltin(fallback)
      ..registerBuiltin(canonical)
      ..registerBuiltin(exact);
    expect(
      repo.sourceByUrl('http://BOOKS.test:80/list//?q=1'),
      same(canonical),
    );
    expect(repo.sourceByUrl('  ${exact.url}  '), same(exact));
    expect(repo.sourceByUrl('$_host/list?q=2'), same(fallback));
    expect(
      repo.sourceByUrl('https://books.test:8443/list?q=1'),
      same(fallback),
    );
    expect(
      SourceRepo.matchSource([
        canonical,
        exact,
        _source('/list?q=1'),
      ], exact.url),
      same(exact),
    );
  });

  test('无效地址不会降级匹配，非网址标识仍可精确命中', () {
    final local = BookSource(name: '本地', url: 'legacy-id');
    final repo = SourceRepo()
      ..registerBuiltin(local)
      ..registerBuiltin(_source('/one'));
    expect(repo.sourceByUrl(local.url), same(local));
    for (final url in [
      null,
      '',
      '  ',
      '/one',
      'http://[',
      'https://other.test/one',
    ]) {
      expect(repo.sourceByUrl(url), isNull, reason: url);
    }
  });

  test('替换内置源保留次序，重复导入计入条数且移到末位，旧索引随之失效', () async {
    final first = _source('/one');
    final second = _source('/two');
    final repo = SourceRepo()
      ..registerBuiltin(first)
      ..registerBuiltin(second);
    expect(repo.sourceByUrl('$_host/old'), same(first));
    final replacement = _source('/one', '替换');
    repo.registerBuiltin(replacement);
    expect(repo.all, [replacement, second]);
    expect(repo.sourceByUrl('http://books.test/one/'), same(replacement));
    expect(repo.sourceByUrl('$_host/old'), same(replacement));

    final count = await repo.importFromJson(
      jsonEncode({
        'sources': [null, {}, first.toJson(), _source('/one', '最后一条').toJson()],
      }),
    );
    expect(count, 2);
    expect(repo.all.map((s) => s.name), [second.name, '最后一条']);
    expect(repo.all.last.enabled, isFalse);
    expect(repo.sourceByUrl('$_host/old'), same(second));
    expect(repo.sourceByUrl('http://books.test/one/'), same(repo.all.last));
    expect(repo.sourceByUrl(first.url), same(repo.all.last));
    await expectLater(repo.importFromJson('['), throwsFormatException);
    expect(repo.all, hasLength(2));
  });

  test('仓库之间不共享内置标记，同地址的用户自定义规则不被订阅覆盖', () async {
    final builtIn = _source('/custom');
    final main = SourceRepo()..registerBuiltin(builtIn);
    final other = SourceRepo();
    await other.importFromJson(jsonEncode(builtIn.toJson()));
    expect(main.builtinUrls, contains(builtIn.url));
    expect(other.builtinUrls, isEmpty);
    final plan = planSourceUpdate(
      upstream: [BookSource(name: '订阅', url: builtIn.url, searchUrl: '/new')],
      local: other.all,
      previousUrls: const {},
      builtinUrls: other.builtinUrls,
    );
    expect(plan.unchanged, 1);
    expect(plan.updated, isEmpty);
  });

  test('新增与更新都保留上游 UA 和目录检索规则，手选镜像和登录开关沿用本地值', () {
    const mirror = 'https://mirror.test';
    final old = BookSource(
      name: '已有',
      url: _host,
      group: '本地分组',
      goSite: 'site',
      enabled: false,
      needsLogin: true,
      mirrorUrls: const [mirror],
      selectedMirror: mirror,
    );
    for (final onlyUa in [true, false]) {
      BookSource rule(String url) => BookSource(
        name: '订阅',
        url: url,
        userAgent: onlyUa ? 'desktop' : '',
        catalogSearch: !onlyUa,
      );
      final update = rule(_host);
      final add = rule('https://new.test');
      final plan = planSourceUpdate(
        upstream: [add, update],
        local: [old],
        previousUrls: const {},
      );
      expect(plan.updated, [update]);
      expect(plan.added, [add]);
      final out = applySourceUpdate(
        [old],
        plan: plan,
        defaultEnabledUrls: {_host, add.url},
      );
      expect(out.map((s) => s.url), [_host, add.url]);
      for (final source in out) {
        expect(source.userAgent, update.userAgent);
        expect(source.catalogSearch, update.catalogSearch);
      }
      expect(out.first.enabled, isFalse);
      expect(out.first.needsLogin, isTrue);
      expect(out.first.group, old.group);
      expect(out.first.goSite, old.goSite);
      expect(out.first.effectiveUrl, mirror);
      expect(out.last.enabled, isTrue);
      expect(out.last.needsLogin, isFalse);
    }
  });

  test('上游没有客户端专用字段时，保留同一搜索入口已有的 UA 和目录检索标记', () {
    final old = BookSource(
      name: '原规则',
      url: _host,
      userAgent: 'desktop',
      catalogSearch: true,
      searchUrl: '/index',
    );
    final up = BookSource(name: '刷新', url: _host, searchUrl: '/index');
    expect(
      planSourceUpdate(upstream: [up], local: [old], previousUrls: {}).isEmpty,
      isTrue,
    );
    final update = BookSource(
      name: '刷新',
      url: _host,
      searchUrl: '/index',
      ruleToc: {'list': 'li'},
    );
    final plan = planSourceUpdate(
      upstream: [update],
      local: [old],
      previousUrls: {},
    );
    final merged = applySourceUpdate([old], plan: plan).single;
    expect(merged.userAgent, 'desktop');
    expect(merged.catalogSearch, isTrue);
    expect(merged.ruleToc, {'list': 'li'});
  });
}
