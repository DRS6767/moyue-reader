import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/book_detail.dart';
import 'package:moyue_reader/core/source_line.dart';

void main() {
  group('来源行（书的首段）', () {
    test('组行：名字 + 地址', () {
      expect(
        sourceLineOf(sourceName: '某某阁', url: 'https://a.com/book/1/'),
        '本书抓取自 某某阁 https://a.com/book/1/',
      );
    });

    test('组行：没名字只留地址；没地址什么都不写', () {
      expect(
        sourceLineOf(sourceName: '  ', url: 'https://a.com/b/1/'),
        '本书抓取自 https://a.com/b/1/',
      );
      expect(sourceLineOf(sourceName: '某站', url: '  '), '');
    });

    test('只认开头三行，正文中间同名的一行算剧情', () {
      const body = '开头正文\n本书抓取自 某站 https://a.com/1/\n后面正文';
      expect(startsWithSourceLine(body), isFalse);
      expect(stripSourceLines(body), body);
    });

    test('剥掉旧的来源行（重抓不叠行）', () {
      const old = '本书抓取自 旧站 https://old.com/1/\n\n第一章 正文\n后面';
      expect(startsWithSourceLine(old), isTrue);
      expect(stripSourceLines(old), '第一章 正文\n后面');
    });

    test('换来源时替换，不叠加', () {
      const old = '本书抓取自 旧站 https://old.com/1/\n\n正文';
      final next = withSourceLine(old, '本书抓取自 新站 https://new.com/1/');
      expect(next.split('\n').where((l) => l.startsWith(kSourceLinePrefix)).length, 1);
      expect(next.contains('new.com'), isTrue);
      expect(next.contains('old.com'), isFalse);
    });

    test('幂等：同一行写两次结果一样', () {
      const line = '本书抓取自 某站 https://a.com/1/';
      final once = withSourceLine('正文', line);
      final twice = withSourceLine(once, line);
      expect(twice, once);
    });

    test('空正文只留来源行', () {
      expect(
        withSourceLine('', '本书抓取自 某站 https://a.com/1/'),
        '本书抓取自 某站 https://a.com/1/',
      );
    });
  });

  group('目录页 → 详情页', () {
    test('剥掉目录文件名', () {
      expect(
        detailUrlFrom('https://a.com/book/123/index.html'),
        'https://a.com/book/123/',
      );
      expect(
        detailUrlFrom('https://a.com/book/123/list.php'),
        'https://a.com/book/123/',
      );
      expect(
        detailUrlFrom('https://a.com/book/123/all.html'),
        'https://a.com/book/123/',
      );
    });

    test('剥掉目录段名', () {
      expect(
        detailUrlFrom('https://a.com/book/123/mulu'),
        'https://a.com/book/123/',
      );
      expect(
        detailUrlFrom('https://a.com/novel/9/chapters'),
        'https://a.com/novel/9/',
      );
    });

    test('已经是详情页就原样返回', () {
      const u = 'https://a.com/book/123/';
      expect(detailUrlFrom(u), u);
    });

    test('剥完就空了 → 不动（宁可给目录页也不能给 404）', () {
      expect(detailUrlFrom('https://a.com/index.html'), 'https://a.com/index.html');
      expect(detailUrlFrom('https://a.com/'), 'https://a.com/');
    });

    test('普通章节页 / 非目录文件名不动', () {
      const u = 'https://a.com/book/123/45678.html';
      expect(detailUrlFrom(u), u);
    });

    test('保留端口与 query 之前的路径', () {
      expect(
        detailUrlFrom('https://a.com:8443/b/7/index.htm'),
        'https://a.com:8443/b/7/',
      );
    });

    test('空串 / 非绝对地址原样返回', () {
      expect(detailUrlFrom(''), '');
      expect(detailUrlFrom('/book/1/index.html'), '/book/1/index.html');
    });
  });
}