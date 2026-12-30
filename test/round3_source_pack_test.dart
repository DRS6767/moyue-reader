/// 2026-12-29 Round3 多智能体实网验收源：锁定 5 条新源规则与二进制索引。
library;
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import '../lib/data/source_bin.dart';
void main() {
  test('内置索引保留5条Round3实网验收源，未通过的灵书坊不启用', () {
    final decoded = decodeSourcesBin(File('assets/sources_bin.bin').readAsBytesSync());
    expect(decoded, isNotNull);
    const expected = <String, String>{
      'http://www.kbshu.com': 'e小说网（kbshu）',
      'https://www.bqquge.org': '笔趣阁·笔下之趣（bqquge）',
      'https://www.biqukong.com': '笔趣阁小说网（biqukong）',
      'http://www.biqugeyy.cc': '笔趣阁·biqugeyy（实测）',
      'http://www.tdwxbook.com': '天地书屋',
    };
    final found = decoded!.where((s) => expected.containsKey(s.url)).toList();
    expect(found.length, expected.length, reason: '5条实测源应各保留一条');
    final byUrl = {for (final s in found) s.url: s};
    for (final e in expected.entries) {
      final s = byUrl[e.key];
      expect(s, isNotNull, reason: '内置索引缺少 \${e.key}');
      expect(s!.name, e.value);
      expect(s.enabled, isTrue);
      expect(s.group, contains('实测新增'));
    }
    expect(byUrl['http://www.kbshu.com']!.ruleToc['chapterList'], 'div.book_list2 ul li');
    expect(byUrl['http://www.kbshu.com']!.ruleContent['nextContentUrl'], 'a#next1[href*="_"]@href');
    expect(byUrl['https://www.biqukong.com']!.ruleContent['content'], 'article.font_max@html');
    expect(byUrl['https://www.bqquge.org']!.ruleContent['content'], 'div.con p@html');
    expect(byUrl['https://www.bqquge.org']!.cleanTxt, contains('本章完'));
    expect(byUrl['http://www.biqugeyy.cc']!.searchPreUrl, 'http://www.biqugeyy.cc/');
    expect(byUrl['http://www.biqugeyy.cc']!.searchUrl, contains('POST'));
    expect(byUrl['http://www.tdwxbook.com']!.ruleToc['chapterList'], 'div.book_list.book_list2 li.col-md-3 > a');
    expect(byUrl['http://www.tdwxbook.com']!.ruleContent['content'], 'article.font_max@html');
    expect(decoded.where((s) => s.url.contains('lingshufang.com') && s.enabled).isEmpty, isTrue,
        reason: '灵书坊实网连接失败，不得启用');
    final pack = File('assets/sources_pack.json').readAsStringSync();
    expect(pack.contains('lingshufang.com'), isFalse);
  });
}
