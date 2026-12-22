import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/source_cookies.dart';

void main() {
  setUp(() async {
    await SourceCookies.clearAll();
  });

  group('站内登录 Cookie', () {
    test('按 host 存，请求同站任意路径都能带出来', () async {
      final n = await SourceCookies.importHeader(
        'https://www.a.com/list/1.html',
        'uid=7; token=abc',
      );
      expect(n, 2);
      expect(SourceCookies.headerFor('https://www.a.com/search?q=1'),
          'uid=7; token=abc');
      expect(SourceCookies.hasLogin('https://www.a.com/x'), isTrue);
    });

    test('图床在别的子域时，回退到父域上存的那份', () async {
      await SourceCookies.importHeader('https://www.a.com/', 'sid=1');
      expect(SourceCookies.headerFor('https://img.a.com/1.jpg'), 'sid=1');
      expect(SourceCookies.headerFor('https://cdn.img.a.com/1.jpg'), 'sid=1');
    });

    test('不相干的站点不会被顶上，避免串号', () async {
      await SourceCookies.importHeader('https://www.a.com/', 'sid=1');
      expect(SourceCookies.headerFor('https://b.com/'), '');
      expect(SourceCookies.hasLogin('https://evil-a.com/'), isFalse);
    });

    test('重复导入覆盖而不是累加（站点会换会话 id）', () async {
      await SourceCookies.importHeader('https://a.com/', 'sid=old');
      await SourceCookies.importHeader('https://a.com/', 'sid=new');
      expect(SourceCookies.headerFor('https://a.com/'), 'sid=new');
    });

    test('空值 / 没有等号的片段被丢掉，不会拼出畸形 Cookie 头', () async {
      final n = await SourceCookies.importHeader(
        'https://a.com/',
        'a=1; ; b=; =3; c=4',
      );
      expect(n, 2);
      expect(SourceCookies.headerFor('https://a.com/'), 'a=1; c=4');
    });

    test('非法地址不写入，也不抛异常', () async {
      expect(await SourceCookies.importHeader('', 'a=1'), 0);
      expect(await SourceCookies.importHeader('not a url', 'a=1'), 0);
      expect(SourceCookies.headerFor(''), '');
    });

    test('页面自动同步的匿名 Cookie 不算「已登录」', () async {
      // 站点一打开首页就下发匿名会话，此时用户还没登录
      await SourceCookies.importHeader('https://a.com/', 'PHPSESSID=anon');
      expect(SourceCookies.hasLogin('https://a.com/'), isTrue);
      expect(SourceCookies.isConfirmed('https://a.com/'), isFalse);
      expect(SourceCookies.canUseSource('https://a.com/'), isFalse);
    });

    test('用户确认登录后才允许直接使用，清除会连确认标记一起清', () async {
      await SourceCookies.importHeader(
        'https://a.com/',
        'uid=7; token=abc',
        confirm: true,
      );
      expect(SourceCookies.canUseSource('https://a.com/list'), isTrue);
      await SourceCookies.clear('https://a.com/');
      expect(SourceCookies.canUseSource('https://a.com/list'), isFalse);
      expect(SourceCookies.isConfirmed('https://a.com/'), isFalse);
      // 确认标记不能出现在「已登录站点」列表里
      expect(SourceCookies.hosts, isNot(contains('__confirmed__')));
    });
  });
}
