/// 统一「账号管理」与统一「书城」的结构回归（v1.35.8）。
///
/// 这两块是"入口统一"的约束，核心是路由与代码归属，不是纯函数，所以直接对
/// 关键源码做断言，防止以后又在业务页里长出独立的扫码/登录流程或独立书城卡片。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/settings_page.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  group('设置页 · 第三方文库', () {
    test('「第三方文库」分组紧跟在「书源」之后，收拢账号管理与文库书城', () {
      final t = SettingsPage.kTitlesInOrder;
      expect(t.contains('第三方文库'), isTrue);
      expect(t.where((e) => e == '第三方文库').length, 1);
      expect(t.indexOf('第三方文库'), 1);
      expect(t.contains('账号管理'), isFalse);
      expect(t.contains('轻小说文库'), isFalse);
      expect(t.contains('账号与登录'), isFalse);
    });

    test('分组含两行：账号管理 -> AccountsPage，文库书城 -> WenkuPage', () {
      final src = _read('lib/ui/settings_page.dart');
      expect(src.contains("SettingsSection('第三方文库'"), isTrue);
      expect(src.contains("title: '账号管理'"), isTrue);
      expect(src.contains("title: '文库书城'"), isTrue);
      expect(src.contains('const AccountsPage()'), isTrue);
      expect(src.contains('WenkuPage()'), isTrue);
      // 旧的散落账号行已经移走，由统一页集中管理。
      expect(src.contains('WenkuLoginPage'), isFalse);
      expect(src.contains('RenrenAccountPage'), isFalse);
      expect(src.contains('JmAccountPage'), isFalse);
      expect(src.contains("title: '文库账号'"), isFalse);
      expect(src.contains("title: '人人书库账号'"), isFalse);
      expect(src.contains("title: '禁漫账号'"), isFalse);
      expect(src.contains("SettingsSection('轻小说文库'"), isFalse);
    });
  });

  group('统一账号页 AccountsPage', () {
    final src = _read('lib/ui/accounts_page.dart');

    test('列出所有需要登录的平台', () {
      for (final name in <String>[
        '番茄小说 · 番茄书城',
        '禁漫（JM）',
        '轻小说文库',
        '人人书库',
        'SF 菠萝包',
        '刺猬猫',
        '书源网站 Cookie',
      ]) {
        expect(src.contains(name), isTrue, reason: '账号管理里缺少平台：$name');
      }
    });

    test('番茄扫码/轮询/退出逻辑保留，并继续用 FanqieStoreApi', () {
      expect(src.contains('startLogin()'), isTrue);
      expect(src.contains('pollLogin('), isTrue);
      expect(src.contains('api.logout()'), isTrue);
      expect(src.contains('FanqieStoreApi'), isTrue);
      expect(src.contains("case 'fanqie':"), isTrue);
    });

    test('其它平台仍走各自原有登录页/会话 API，能力未删除', () {
      expect(src.contains('JmAccountPage('), isTrue);
      expect(src.contains('JmApi.instance.logout()'), isTrue);
      expect(src.contains('RenrenAccountPage('), isTrue);
      expect(src.contains('RenrenApi.instance.authLogout()'), isTrue);
      expect(src.contains('WenkuLoginPage('), isTrue);
      expect(src.contains('wenku.session.logout()'), isTrue);
      expect(src.contains('SfLoginPage('), isTrue);
      expect(src.contains('SfApi.instance.logout()'), isTrue);
      expect(src.contains('CwmLoginPage('), isTrue);
      expect(src.contains('CwmApi.instance.logout()'), isTrue);
      expect(src.contains('SourceCookies.clearAll()'), isTrue);
      expect(src.contains('SourceLoginPage('), isTrue);
    });

    test('注明七猫没有可用的官方账号接口（保持本地书架）', () {
      expect(src.contains('七猫免费小说暂无可用的官方账号接口'), isTrue);
    });
  });

  group('业务页不再维护独立登录流程', () {
    test('番茄书城不再自己发二维码/轮询/退出，改为跳账号管理', () {
      final src = _read('lib/ui/fanqie_store_page.dart');
      expect(src.contains('startLogin()'), isFalse);
      expect(src.contains('pollLogin('), isFalse);
      expect(src.contains('_api.logout()'), isFalse);
      expect(src.contains('base64Decode'), isFalse);
      expect(src.contains('Image.memory'), isFalse);
      expect(src.contains('AccountsPage(focus: \'fanqie\')'), isTrue);
      expect(src.contains('设置 · 账号管理'), isTrue);
    });

    test('禁漫/人人登录闸门、文库、下载、漫画入口统一走 AccountsPage', () {
      for (final f in <String, String>{
        'lib/ui/manga/jm_account_page.dart': "focus: 'jm'",
        'lib/ui/renren_account_page.dart': "focus: 'renren'",
        'lib/ui/download_sheet.dart': "focus: src.goSite == 'sfacg'",
        'lib/ui/manga/manga_detail_page.dart': "AccountsPage(focus: 'jm')",
        'lib/ui/manga/jm_adult_page.dart': "AccountsPage(focus: 'jm')",
      }.entries) {
        final src = _read(f.key);
        expect(src.contains('AccountsPage('), isTrue, reason: '${f.key} 未走统一账号页');
        expect(src.contains(f.value), isTrue, reason: '${f.key} 缺少预期 focus');
      }
      // 闸门函数不再直接推各自旧账号页，但登录页本身保留。
      expect(
        _read('lib/ui/manga/jm_account_page.dart')
            .contains('builder: (_) => JmAccountPage('),
        isFalse,
      );
      expect(
        _read('lib/ui/renren_account_page.dart')
            .contains('builder: (_) => RenrenAccountPage('),
        isFalse,
      );
      // 文库页保留测试钩子，但正常路径不再直接推 WenkuLoginPage。
      final wenku = _read('lib/ui/wenku/wenku_page.dart');
      expect(wenku.contains('widget.loginOverride'), isTrue);
      expect(wenku.contains('AccountsPage('), isTrue);
      expect(wenku.contains('focus: platform.loginFocus'), isTrue);
      expect(wenku.contains('const WenkuLoginPage()'), isFalse);
      // 下载面板保留按书源分流，但不再直接推三个登录页。
      final dl = _read('lib/ui/download_sheet.dart');
      expect(dl.contains('SfLoginPage()'), isFalse);
      expect(dl.contains('CwmLoginPage()'), isFalse);
      expect(dl.contains('SourceLoginPage('), isFalse);
    });
  });

  group('统一书城 · 单源换源不聚合', () {
    // 书源目录在 bookstore_sources.dart，书城页负责渲染与切换。
    final bookstore =
        '${_read('lib/ui/bookstore_page.dart')}\n'
        '${_read('lib/ui/bookstore_sources.dart')}';

    test('书城页提供 番茄 / 七猫 / 人人 三个源', () {
      expect(bookstore.contains("'番茄'"), isTrue);
      expect(bookstore.contains("'七猫'"), isTrue);
      expect(bookstore.contains("'人人'"), isTrue);
      expect(bookstore.contains('FanqieStorePage('), isTrue);
      expect(bookstore.contains('QimaoStorePage('), isTrue);
      expect(bookstore.contains('RenrenStorePage('), isTrue);
      expect(bookstore.contains('embedded: true'), isTrue);
      expect(bookstore.contains('IndexedStack('), isTrue);
      expect(bookstore.contains('不聚合'), isTrue);
    });

    test('番茄/七猫支持嵌入模式，嵌入时不画自己的 PageChrome', () {
      for (final f in <String>[
        'lib/ui/fanqie_store_page.dart',
        'lib/ui/qimao_store_page.dart',
        'lib/ui/renren_store_page.dart',
      ]) {
        final src = _read(f);
        expect(src.contains('this.embedded = false'), isTrue, reason: f);
        expect(src.contains('if (widget.embedded)'), isTrue, reason: f);
      }
    });

    test('探索页只保留一个「书城」卡片入口，不再分别放番茄/七猫卡片', () {
      final rec = _read('lib/ui/recommend_page.dart');
      expect(rec.contains('BookstorePage()'), isTrue);
      expect(rec.contains('FanqieStorePage'), isFalse);
      expect(rec.contains('QimaoStorePage'), isFalse);
      expect(rec.contains('recommend:bookstore'), isTrue);
      expect(rec.contains('_themes.length + 2'), isTrue);
    });

    test('外层「找书」仍是原有多源聚合 SearchPage', () {
      final shell = _read('lib/ui/shell.dart');
      expect(shell.contains('RecommendPage()'), isTrue);
      expect(shell.contains('SearchPage('), isTrue);
      expect(shell.contains('BookstorePage('), isFalse);
    });

    test('人人书城只查人人自己的接口与缓存', () {
      final src = _read('lib/ui/renren_store_page.dart');
      expect(src.contains('RenrenApi.instance.search('), isTrue);
      expect(src.contains('RenrenStore.bookOf('), isTrue);
      expect(src.contains('RenrenStore.instance'), isTrue);
      expect(src.contains('BrowseBooksPage('), isTrue);
      expect(src.contains('DetailPage(book: book)'), isTrue);
      expect(src.contains('fanqie'), isFalse);
      expect(src.contains('qimao'), isFalse);
      // 少于 2 个字按接口规则给明确提示，不发请求。
      expect(src.contains('至少需要 2 个字'), isTrue);
    });

    test('番茄书城搜索仍保留漫画类型（各源按能力搜）', () {
      final src = _read('lib/ui/fanqie_store_page.dart');
      expect(src.contains('漫画'), isTrue);
      // 原有多类型搜索 tab 类型未被删。
      expect(src.contains('FanqieStoreApi'), isTrue);
    });
  });
}