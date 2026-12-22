import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:moyue_reader/data/legado_rule.dart';
import 'package:moyue_reader/data/models.dart';

void main() {
  List<Map<String, dynamic>> load(String path) =>
      (jsonDecode(File(path).readAsStringSync()) as List)
          .cast<Map<String, dynamic>>();

  test('go-novel-dl 20 个源已内置，默认开关按体检结果下发', () {
    final extra = load('assets/sources_extra.json');
    final base = load('assets/sources.json');
    final go = extra
        .where((j) => (j['bookSourceGroup'] as String? ?? '').contains('go-novel-dl'))
        .toList();
    // v1.34.6 实网复检删除 3 个连不上的 go 源（AliceSW / Kadokado / 23QB），23 → 20。
    expect(go.length, greaterThanOrEqualTo(20));
    // 内置不等于默认开启：v1.23.31 起只把搜索/目录/正文实测通过的源打开，
    // 其余保留在源列表里，用户需要时可手动开启并登录。
    expect(go.every((j) => j['enabled'] is bool), isTrue);
    final urls = <String>{
      for (final j in base) (j['bookSourceUrl'] as String).replaceAll(RegExp(r'/$'), ''),
    };
    for (final j in go) {
      final s = BookSource.fromJson(j);
      // 原项目里 lnovel 的 Capabilities.Search 就是 false（只能按 URL 解析详情），
      // 不为它虚构一个搜索地址。
      if (s.goSite != 'lnovel') {
        expect(s.canSearch, isTrue, reason: '${s.name} 没有搜索规则');
        expect(s.searchUrl, contains('{{key}}'), reason: '${s.name} 搜索地址缺关键词占位符');
        expect(s.ruleSearch['bookList'], isNotEmpty, reason: '${s.name} 缺 bookList');
        expect(s.ruleSearch['name'], isNotEmpty, reason: '${s.name} 缺 name');
        expect(s.ruleSearch['bookUrl'], isNotEmpty, reason: '${s.name} 缺 bookUrl');
      }
      expect(s.goSite, isNotEmpty, reason: '${s.name} 未绑定原项目适配器');
      expect(urls.add(s.url), isTrue, reason: '${s.name} 与已有源 URL 重复');
    }
  });

  test('笔趣阁系规则能从真实搜索页取到书名与链接', () {
    final f = File('.probe/gn/biquge5.html');
    if (!f.existsSync()) return; // 样本是本地探针产物，CI 里可以没有
    final doc = html_parser.parse(f.readAsStringSync());
    final nodes = LegadoRule.selectNodes('dl', doc.body);
    expect(nodes, isNotEmpty);
    final names = nodes
        .map((n) => LegadoRule.extract('h3 a@text', n, 'https://www.biquge5.com'))
        .where((s) => s.isNotEmpty)
        .toList();
    expect(names, isNotEmpty);
    expect(names.any((s) => s.contains('三体')), isTrue);
    final links = nodes
        .map((n) => LegadoRule.extract('h3 a@href', n, 'https://www.biquge5.com'))
        .where((s) => s.isNotEmpty)
        .toList();
    expect(links.any((s) => s.contains('_')), isTrue);
  });

  test('SF 轻小说规则能从真实搜索页取到书名与链接', () {
    final f = File('.probe/gn/sfacg.html');
    if (!f.existsSync()) return;
    final doc = html_parser.parse(f.readAsStringSync());
    final nodes = LegadoRule.selectNodes('a.orange_link2', doc.body);
    expect(nodes.length, greaterThan(3));
    // 首条是站点广告，断言「存在命中关键词的结果」而不是第一条
    expect(nodes.any((n) => n.text.contains('三体')), isTrue);
    final novelLinks = nodes
        .map((n) => LegadoRule.extract('href', n, 'https://s.sfacg.com'))
        .where((s) => s.contains('/Novel/'))
        .toList();
    expect(novelLinks, isNotEmpty);
  });

  test('轻小说文库同时提供 .net 主域名与 .cc 镜像供下拉选择', () {
    final extra = load('assets/sources_extra.json');
    final j = extra.firstWhere(
      (x) => x['bookSourceUrl'] == 'https://www.wenku8.net',
      orElse: () => throw StateError('缺少轻小说文库源'),
    );
    final s = BookSource.fromJson(j);
    expect(s.name, '轻小说文库');
    expect(s.hostOptions, [
      'https://www.wenku8.net',
      'https://www.wenku8.cc',
    ]);
    // 主域名在前；用户切到 .cc 后 effectiveUrl 跟着变
    expect(s.effectiveUrl, 'https://www.wenku8.net');
    s.selectedMirror = 'https://www.wenku8.cc';
    expect(s.effectiveUrl, 'https://www.wenku8.cc');
    expect(s.ruleSearch['bookList'], isNotEmpty);
    expect(s.ruleToc['chapterList'], isNotEmpty);
    expect(s.ruleContent['content'], isNotEmpty);
  });

  test('有账号体系的 go 源都标了 needsLogin，纯免费站不误标', () {
    final extra = load('assets/sources_extra.json');
    final go = extra.where(
      (j) => (j['bookSourceGroup'] as String? ?? '').contains('go-novel-dl'),
    );

    // 这些站点的完整详情/目录要登录才给，必须让用户能点进去录账号
    final mustLogin = <String>[
      'ciweimao.com', 'qidian.com', 'qq.com', 'faloo.com',
      '17k.com', 'esjzone', 'ruochu.com', 'wenku8',
    ];
    for (final host in mustLogin) {
      final j = go.firstWhere(
        (x) => (x['bookSourceUrl'] as String).contains(host),
        orElse: () => throw StateError('缺少 $host 源'),
      );
      expect(j['needsLogin'], isTrue,
          reason: '${j['bookSourceName']} 应标记 needsLogin');
    }

    // SF 在原项目里 Login:false，录了 Cookie 反而让搜索页返回风控页；
    // 笔趣阁这类无账号体系的免费站也不该逼用户先登录
    final free = <String>['biquge5.com', 'xbiquge345.com', 'buguxs.com'];
    for (final host in free) {
      final j = go.firstWhere(
        (x) => (x['bookSourceUrl'] as String).contains(host),
        orElse: () => throw StateError('缺少 $host 源'),
      );
      expect(j['needsLogin'] != true, isTrue,
          reason: '${j['bookSourceName']} 不应标记 needsLogin');
    }
  });

  test('菠萝包是「可选登录」：不挡启用开关，但有独立的登录入口', () {
    final extra = load('assets/sources_extra.json');
    final j = extra.firstWhere(
      (x) => x['goSite'] == 'sfacg',
      orElse: () => throw StateError('缺少菠萝包源'),
    );
    final s = BookSource.fromJson(j);

    // needsLogin 会让「启用开关」先弹登录页，等于不登录连免费书都搜不了；
    // SF 的搜索/详情/目录/免费章都不需要账号，只有已购付费章要。
    expect(s.needsLogin, isFalse, reason: 'SF 不该是必需登录');
    expect(s.optionalLogin, isTrue, reason: 'SF 需要「可选登录」入口来读已购章');
    expect(s.canLogin, isTrue, reason: '界面靠 canLogin 决定是否显示登录按钮');

    // 登录页必须指到移动端登录页：bookSourceUrl 是搜索域 s.sfacg.com，
    // 根域没有登录表单，打开只会看到首页。
    expect(s.loginUrl, 'https://m.sfacg.com/login/');
    expect(s.canSearch, isTrue);
  });

  test('optionalLogin / loginUrl 能完整往返 JSON', () {
    final s = BookSource(
      name: 'x',
      url: 'https://s.sfacg.com',
      optionalLogin: true,
      loginUrl: 'https://m.sfacg.com/login/',
      goSite: 'sfacg',
    );
    final back = BookSource.fromJson(s.toJson());
    expect(back.optionalLogin, isTrue);
    expect(back.loginUrl, 'https://m.sfacg.com/login/');
    expect(back.goSite, 'sfacg');
    expect(back.needsLogin, isFalse);
  });
}
