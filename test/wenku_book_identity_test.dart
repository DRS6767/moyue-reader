/// 「搜到 A 点进去变成 B」（串书）的回归测试。
///
/// 站点 URL 里有两个 id，很容易混：
///   - **bookId**：`/book/{id}.htm`、`/novel/{gid}/{bookId}/…` 的第二段
///   - **groupId**：`/novel/{gid}/{bookId}/…` 的第一段，≈ `bookId ~/ 1000`
///
/// 只要有一处把 bid 当成 gid，或者从整页正则里捞别人的 id，就会出现
/// 「点进去是另一本书」。这组用例把每条判断都钉死，站点改版时先跑它。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/wenku/wenku_binder.dart';
import 'package:moyue_reader/wenku/wenku_exception.dart';
import 'package:moyue_reader/wenku/wenku_models.dart';
import 'package:moyue_reader/wenku/wenku_parser.dart';
import 'package:moyue_reader/wenku/wenku_repository.dart';
import 'package:moyue_reader/wenku/wenku_rules.dart';

/// 详情页：**侧栏里先出现别的书的目录链接**，本书的目录入口在后面。
/// 这正是真实页面（侧栏「最近更新」、「同类推荐」）的结构。
const _detailWithSidebar = '''
<html><head><title>刀剑神域 - 轻小说文库</title></head><body>
<div class="sidebar">
  <a href="/novel/7/5678/index.htm">关于我转生变成史莱姆这档事</a>
  <a href="/novel/8/9012/345.htm">进击的巨人</a>
</div>
<div class="main">
  <a href="/novel/99/1234/index.htm">点击阅读</a>
</div>
</body></html>
''';

WenkuBook _book({int id = 1234, int? groupId}) =>
    WenkuBook(id: id, name: '某书', groupId: groupId);

void main() {
  group('详情页 gid 只能由本书 bid 给出', () {
    test('侧栏里别的书的目录链接不会污染 gid', () {
      // 旧实现取整页第一个 /novel/(\d+)/\d+/，会拿到侧栏的 7
      final b = WenkuParser.parseBookInfo(_detailWithSidebar, 1234);
      expect(b.groupId, 99);
    });

    test('页面里没有本书目录链接时 gid 留空（不猜别人的）', () {
      const html = '<html><head><title>某书 - 轻小说文库</title></head>'
          '<body><a href="/novel/7/5678/index.htm">别的书</a></body></html>';
      final b = WenkuParser.parseBookInfo(html, 1234);
      expect(b.groupId, isNull);
    });

    test('目录链接写成相对路径也能认出来', () {
      const html = '<a href="novel/99/1234/index.htm">阅读</a>';
      expect(WenkuParser.parseBookInfo(html, 1234).groupId, 99);
    });

    test('章节链接（非 index.htm）也能给出 gid', () {
      const html = '<a href="/novel/99/1234/1001.htm">第一章</a>';
      expect(WenkuParser.parseBookInfo(html, 1234).groupId, 99);
    });
  });

  group('gid 兜底 = bookId ~/ 1000', () {
    test('groupIdOf 不再拿 bid 顶替 gid', () {
      expect(WenkuRepository.groupIdOf(_book(id: 1523)), 1);
      expect(WenkuRepository.groupIdOf(_book(id: 700)), 1); // 至少为 1
      expect(WenkuRepository.groupIdOf(_book(id: 12345)), 12);
    });

    test('详情页给了 gid 就用详情页的', () {
      expect(WenkuRepository.groupIdOf(_book(id: 1523, groupId: 7)), 7);
    });

    test('书架绑定写进章节 url 的是 gid，不是 bid', () {
      final bound = WenkuBinder.toShelf(
        _book(id: 1523),
        const [WenkuChapter(id: 9001, name: '第一章')],
      );
      expect(bound.chapters.single.url, 'wenku:1523:1:9001');
      // 拿 bid 当 gid 会写成 wenku:1523:1523:9001 → 站点给另一本书
      expect(bound.chapters.single.url, isNot(contains(':1523:1523:')));
    });
  });

  group('搜索 302 后的 bookId 取自最终地址', () {
    test('能从落地地址里取到 bookId', () {
      const url = 'https://www.wenku8.cc/book/1234.htm';
      expect(WenkuRules.bookIdInHref.firstMatch(url)?.group(1), '1234');
    });

    test('结果列表地址里没有 bookId（不会被误判为精确命中）', () {
      const url = 'https://www.wenku8.cc/so.php';
      expect(WenkuRules.bookIdInHref.firstMatch(url), isNull);
    });
  });

  group('页面书号自检', () {
    test('bookIdsIn 收集页面里出现过的所有书号', () {
      expect(WenkuParser.bookIdsIn(_detailWithSidebar), {5678, 9012, 1234});
    });

    test('没有 /novel/ 链接时为空集（不误拦登录页）', () {
      expect(WenkuParser.bookIdsIn('<html><body>登录</body></html>'), isEmpty);
    });
  });

  group('登录页不能当结果页解析', () {
    /// 站点未登录时把请求 302 到 login.php，且返回 HTTP 200：
    /// 不拦就会走「整页取书链接」兜底，把登录页的推荐位当成搜索结果。
    const loginHtml = '''
<html><body>
<form id="frmlogin" action="login.php?do=submit" method="post">
<input type="password" name="password">
</form></body></html>
''';

    test('被导向 login.php 时抛「需要登录」而不是返回书目', () {
      expect(
        () => WenkuRepository.guardLogin(
          'https://www.wenku8.cc/login.php?jumpurl=x',
          '<html>hi</html>',
        ),
        throwsA(
          isA<WenkuException>().having(
            (e) => e.kind,
            'kind',
            WenkuErrorKind.notLoggedIn,
          ),
        ),
      );
    });

    test('登录表单本身就是登录页（地址没变也要拦）', () {
      expect(
        () => WenkuRepository.guardLogin('https://www.wenku8.cc/so.php', loginHtml),
        throwsA(isA<WenkuException>()),
      );
    });

    test('正常正文页不拦', () {
      expect(
        () => WenkuRepository.guardLogin(
          'https://www.wenku8.cc/novel/1/1234/1001.htm',
          '<div id="content">正文</div>',
        ),
        returnsNormally,
      );
    });
  });
}
