/// Unpaywall / Anna's Archive 的纯解析单测（不联网）。
///
/// 这两块最容易被「看起来能跑」骗过去：
///  · Unpaywall 的 `url` 是**落地页**，拿它当 PDF 下会得到一张 HTML；
///  · Anna's 的 DDoS-Guard 挑战页只有 902 字节，短不等于「搜到 0 条」。
/// 所以断言都钉在「什么时候必须返回 null / 空」上，而不是「能解析出东西」。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/anna_source.dart';
import 'package:moyue_reader/lit/unpaywall_source.dart';

void main() {
  group('Unpaywall · DOI 提取', () {
    test('裸 DOI', () {
      expect(UnpaywallSource.doiOf('10.1038/nature12373'), '10.1038/nature12373');
    });

    test('doi.org 链接', () {
      expect(
        UnpaywallSource.doiOf('https://doi.org/10.1016/j.cell.2020.01.001'),
        '10.1016/j.cell.2020.01.001',
      );
    });

    test('句子里的 DOI，去掉尾随标点', () {
      expect(
        UnpaywallSource.doiOf('见 10.1000/xyz123, 里面有'),
        '10.1000/xyz123',
      );
    });

    test('括号包裹的 DOI 去掉右括号', () {
      expect(
        UnpaywallSource.doiOf('(10.1000/xyz-456)'),
        '10.1000/xyz-456',
      );
    });

    test('没有 DOI 返回 null', () {
      expect(UnpaywallSource.doiOf('三体 刘慈欣'), isNull);
      expect(UnpaywallSource.doiOf(''), isNull);
      // "10." 后面不跟合法前缀，不算
      expect(UnpaywallSource.doiOf('10.abc'), isNull);
    });
  });

  group('Unpaywall · OA 解析', () {
    const doi = '10.1234/abc';

    test('is_oa=false 即使给了 url_for_pdf 也返回 null', () {
      const body = '''
{"is_oa":false,"title":"X","doi_url":"https://doi.org/10.1234/abc",
 "best_oa_location":{"url_for_pdf":"https://x.com/a.pdf"}}
''';
      expect(UnpaywallSource.parse(body, doi), isNull);
    });

    test('只有 url 没有 url_for_pdf → null（url 是落地页，不是文件）', () {
      const body = '''
{"is_oa":true,"title":"X",
 "best_oa_location":{"url":"https://pmc.ncbi.nlm.nih.gov/articles/PMC1/"}}
''';
      expect(UnpaywallSource.parse(body, doi), isNull);
    });

    test('best_oa_location 优先', () {
      const body = '''
{"is_oa":true,"title":"Paper","year":2021,
 "doi_url":"https://doi.org/10.1234/abc",
 "journal_name":"Cell",
 "z_authors":[{"given":"Ada","family":"Lovelace"},{"family":"Turing"}],
 "best_oa_location":{"url_for_pdf":"https://a.com/best.pdf"},
 "oa_locations":[{"url_for_pdf":"https://a.com/second.pdf"}]}
''';
      final hit = UnpaywallSource.parse(body, doi)!;
      expect(hit.source, 'unpaywall');
      expect(hit.id, doi);
      expect(hit.directUrl, 'https://a.com/best.pdf');
      expect(hit.ext, 'pdf');
      expect(hit.title, 'Paper');
      expect(hit.year, '2021');
      expect(hit.publisher, 'Cell');
      expect(hit.author, 'Ada Lovelace, Turing');
    });

    test('best 没有 PDF 时退到 oa_locations，跳过只有 url 的条目', () {
      const body = '''
{"is_oa":true,"title":"Paper",
 "best_oa_location":{"url":"https://landing"},
 "oa_locations":[
   {"url":"https://landing2"},
   {"url_for_pdf":"https://a.com/third.pdf"}
 ]}
''';
      expect(
        UnpaywallSource.parse(body, doi)!.directUrl,
        'https://a.com/third.pdf',
      );
    });

    test('ftp:// 被拒（下载器处理不了）', () {
      const body = '''
{"is_oa":true,"title":"Paper",
 "best_oa_location":{"url_for_pdf":"ftp://ftp.example.com/a.pdf"}}
''';
      expect(UnpaywallSource.parse(body, doi), isNull);
    });

    test('协议相对地址被拒', () {
      expect(
        UnpaywallSource.bestPdfUrl(const {
          'best_oa_location': {'url_for_pdf': '//cdn.example.com/a.pdf'},
        }),
        isNull,
      );
    });

    test('非 JSON / 空串不抛，返回 null', () {
      expect(UnpaywallSource.parse('<html>502</html>', doi), isNull);
      expect(UnpaywallSource.parse('', doi), isNull);
      expect(UnpaywallSource.parse('null', doi), isNull);
    });

    test('标题缺失时用 DOI 兜底，不产出空标题', () {
      const body = '''
{"is_oa":true,"title":"  ",
 "best_oa_location":{"url_for_pdf":"https://a.com/x.pdf"}}
''';
      expect(UnpaywallSource.parse(body, doi)!.title, doi);
    });

    test('作者：只给 raw_author_name 也要拼出来（实测 /v2 就是这样）', () {
      const body = '''
{"is_oa":true,"title":"Paper",
 "z_authors":[
   {"author_position":"first","raw_author_name":"G. Kucsko"},
   {"author_position":"middle","raw_author_name":"P. C. Maurer"}
 ],
 "best_oa_location":{"url_for_pdf":"https://a.com/x.pdf"}}
''';
      // 只读 given/family 的话这里是空串 —— 真实接口不给那两个字段
      expect(
        UnpaywallSource.parse(body, doi)!.author,
        'G. Kucsko, P. C. Maurer',
      );
    });

    test('作者列表里混字符串也不崩', () {
      const body = '''
{"is_oa":true,"title":"Paper","z_authors":["Someone",{"name":"Other"}],
 "best_oa_location":{"url_for_pdf":"https://a.com/x.pdf"}}
''';
      expect(UnpaywallSource.parse(body, doi)!.author, 'Someone, Other');
    });

    test('emailOf：空用默认，非空用用户填的', () {
      expect(UnpaywallSource.emailOf(null), UnpaywallSource.defaultEmail);
      expect(UnpaywallSource.emailOf('   '), UnpaywallSource.defaultEmail);
      expect(UnpaywallSource.emailOf(' me@x.com '), 'me@x.com');
    });
  });

  group("Anna's Archive · 结果页与拦截页", () {
    const host = 'https://annas-archive.gl';

    test('解析 /md5/ 链接，按 md5 去重', () {
      const page = '''
<html><body>
<a href="/md5/0123456789abcdef0123456789abcdef"><h3>Dickens 全集</h3> epub 12MB</a>
<a href="/md5/0123456789abcdef0123456789abcdef"><h3>Dickens 全集</h3> epub</a>
<a href="/md5/fedcba9876543210fedcba9876543210"><h3>Great Expectations</h3> pdf</a>
<a href="/search?q=x">不是结果</a>
</body></html>
''';
      final hits = AnnaSource.parseResults(page, host);
      expect(hits.length, 2);
      expect(hits[0].id, '0123456789abcdef0123456789abcdef');
      expect(hits[0].title, 'Dickens 全集');
      expect(hits[0].ext, 'epub');
      expect(
        hits[0].detailUrl,
        '$host/md5/0123456789abcdef0123456789abcdef',
      );
      expect(hits[1].ext, 'pdf');
    });

    test('DDoS-Guard 挑战页必须判成「被拦」，不能当成 0 条结果', () {
      const challenge = '''
<!doctype html><html><head><title>DDoS-Guard</title><meta charset="utf-8"/>
<link rel="stylesheet" href="/.well-known/ddos-guard/js-challenge/index.css"/>
<script src="https://check.ddos-guard.net/check.js"></script></head>
<body data-ddg-origin="true"><h1>Checking your browser before accessing</h1></body></html>
''';
      expect(AnnaSource.isBlockedPage(challenge), isTrue);
    });

    test('Cloudflare 质询页也判成被拦', () {
      expect(
        AnnaSource.isBlockedPage(
          '<html><head><title>Just a moment...</title></head><body></body></html>',
        ),
        isTrue,
      );
    });

    test('正常结果页不误判', () {
      final normal = '<html><body>${'x' * 5000}'
          '<a href="/md5/0123456789abcdef0123456789abcdef"><h3>T</h3> epub</a>'
          '</body></html>';
      expect(AnnaSource.isBlockedPage(normal), isFalse);
      expect(AnnaSource.parseResults(normal, host).length, 1);
    });

    test('镜像表里 .gl 排第一（唯一实测回话的）', () {
      expect(AnnaSource.hosts.first, 'https://annas-archive.gl');
      // 已下线的三个不能再出现在表里
      expect(AnnaSource.hosts, isNot(contains('https://annas-archive.org')));
      expect(AnnaSource.hosts, isNot(contains('https://annas-archive.se')));
      expect(AnnaSource.hosts, isNot(contains('https://annas-archive.li')));
    });
  });
}
