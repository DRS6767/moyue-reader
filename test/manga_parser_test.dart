/// 漫画图源解析器的离线回归测试。
///
/// 全部是纯函数测试，不联网、不需要模拟器；站点改版导致规则失效时，
/// 先跑 `flutter test test/manga_parser_test.dart` 定位是哪一段解析挂了。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/manga_binder.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/manga_repository.dart';
import 'package:moyue_reader/manga/manga_source.dart';
import 'package:moyue_reader/manga/sources/kuaikan_comic_source.dart';
import 'package:moyue_reader/manga/sources/qq_comic_source.dart';

/// 从腾讯动漫搜索页摘出的真实结构片段（已脱敏，仅保留标签形态）
const _searchSample = '''
<ul>
<li>
  <a href="/Comic/comicInfo/id/643717" title="饭制海贼王" class="mod_book_cover db" target="_blank">
    <img src='//gtimgcdn.ac.qq.com/images/blank.gif' data-original='https://manhua.acimg.cn/vertical/0/28_01_14_a.jpg/420' class='img100x133 lazy' />
    <div class="mod_book_detail"><h3 class="mod_book_update fw">更新至13话</h3></div>
  </a>
  <h4 class="mod_book_name"><a href="/Comic/comicInfo/id/643717">饭制海贼王</a></h4>
</li>
<li>
  <a href="/Comic/comicInfo/id/505430" title="航海王" class="mod_book_cover db" target="_blank">
    <img src='//gtimgcdn.ac.qq.com/images/blank.gif' data-original='//manhua.acimg.cn/vertical/0/17_16_48_b.jpg/420' class='img100x133 lazy' />
    <div class="mod_book_detail"><h3 class="mod_book_update fw">更新至1198话</h3></div>
  </a>
  <h4 class="mod_book_name"><a href="/Comic/comicInfo/id/505430">航海王</a></h4>
</li>
</ul>
''';

/// 详情页结构片段：元信息 + 全部章节列表
const _detailSample = '''
<meta name="Keywords" content="航海王,航海王漫画,航海王在线阅读,航海王免费,战斗漫画,腾讯动漫" />
<div class="works-intro-wr">
  <div class="works-cover ui-left">
    <a href="/ComicView/index/id/505430/cid/1" title="航海王">
      <img src="//manhua.acimg.cn/vertical/0/17_16_48_c.jpg/420" alt="航海王" />
    </a>
    <label class="works-intro-status">连载中</label>
  </div>
  <div class="works-intro-text">
    <h1 class="works-intro-title ui-left"><strong>航海王</strong></h1>
    <p class="works-intro-digi"><span class="first">作者：<em style="max-width: 168px;">尾田荣一郎&nbsp;</span></p>
    <p class="works-intro-short ui-text-gray9">寻找传说中的大秘宝 ONE PIECE 的海贼冒险故事。</p>
  </div>
</div>
<ol class="chapter-page-new works-chapter-list">
  <li><a title="航海王：第1198话" href="/ComicView/index/id/505430/cid/156863">最新话</a></li>
</ol>
<ol class="chapter-page-all works-chapter-list">
  <li><span class='works-chapter-item'>
    <a target="_blank" title="航海王：第1话 ROMANCE DAWN" href="/ComicView/index/id/505430/cid/1">第1话</a>
  </span></li>
  <li><span class='works-chapter-item'>
    <a target="_blank" title="航海王：第2话 戴草帽的路飞" href="/ComicView/index/id/505430/cid/2">第2话</a>
  </span></li>
</ol>
''';

/// 站点 nonce 脚本（两个 eval 在浏览器里恒为 0 和 3）
const _nonceScript = '''
<script>
window["non"+"ce"] = "234042402d93101cf" + (+eval("1 - !!document.children")).toString() + "23af" + (+eval("'123'.substring(2)")).toString() + "1549e0c95";
</script>
''';

/// 站点另一套模板：key 换拼法、eval 换表达式，还多放一个干扰 nonce。
const _nonceScript2 = '''
<script>window["no" + "nce"] = '' + 'eea49e8438636c3d3ac80b47bfa19e61';</script>
<script>
window["n"+"once"] = "d6bf899a0700a" + (+eval("5-1+1")).toString() + "5d1a1e4d" + (+eval("5-1+1")).toString() + "d589f" + (+eval("parseInt(7/3)")).toString() + "18b";
</script>
''';

/// 按站点算法「加密」一段 JSON，用来验证 [decodeChapterData] 的逆运算。
String _obfuscate(Map<String, dynamic> obj, String nonce) {
  // 站点真实 DATA 有上万字符，nonce 里的删除位置（最大 255）永远在范围内。
  // 测试样本也塞一段填充，避免短字符串把「locate 越界」误判成解析器 bug。
  final payload = {...obj, '_pad': 'x' * 400};
  final clean = base64.encode(utf8.encode(jsonEncode(payload))).replaceAll('=', '');
  final chars = clean.split('');
  for (final pair in QqRules.noncePair.allMatches(nonce)) {
    final p = pair.group(0)!;
    final locate = (int.tryParse(QqRules.leadingDigits.firstMatch(p)!.group(0)!) ?? 0) & 255;
    final junk = p.replaceAll(RegExp(r'\d+'), '');
    // 站点插入的是「字母本身」，位置按 &255；测试里保持等价即可
    chars.insertAll(locate.clamp(0, chars.length), junk.split(''));
  }
  return chars.join();
}

void main() {
  group('腾讯动漫 · 搜索解析', () {
    test('能抽出 id / 标题 / 封面 / 最新话', () {
      final list = parseSearchResults(_searchSample);
      expect(list.length, 2);
      expect(list[0].id, '643717');
      expect(list[0].title, '饭制海贼王');
      expect(list[0].latest, '更新至13话');
      expect(list[0].sourceId, 'qq');
      expect(list[1].cover, startsWith('https://manhua.acimg.cn/'));
    });

    test('重复结果去重、缺 id 的卡片跳过', () {
      final list = parseSearchResults('$_searchSample$_searchSample');
      expect(list.length, 2);
      expect(parseSearchResults('<li><p>无关</p></li>'), isEmpty);
    });
  });

  group('腾讯动漫 · 详情与目录', () {
    test('元信息与章节列表', () {
      final d = parseDetail(_detailSample, '505430');
      expect(d.title, '航海王');
      expect(d.author, '尾田荣一郎');
      expect(d.status, '连载中');
      expect(d.cover, startsWith('https://'));
      expect(d.intro, contains('ONE PIECE'));
      expect(d.categories, contains('战斗漫画'));
      expect(d.categories, isNot(contains('在线阅读')));
      expect(d.chapters.length, 2, reason: '只取 all 列表，不能把「最新话」也算进去');
      expect(d.chapters.first.id, '1');
      expect(d.chapters.first.name, '第1话 ROMANCE DAWN');
      expect(d.chapters.first.url, 'manga:qq:505430:1');
      expect(d.lastChapter, '第2话 戴草帽的路飞');
    });

    test('页面结构变了要给明确异常', () {
      expect(
        () => parseDetail('<html><body>404</body></html>', '1'),
        throwsA(isA<MangaException>()),
      );
    });
  });

  group('腾讯动漫 · 章节 DATA 解码', () {
    const nonce = '234042402d93101cf023af31549e0c95';

    test('从页面脚本还原 nonce（含多套模板与干扰项）', () {
      expect(extractNonce(_nonceScript), nonce);
      expect(extractNonce('<html></html>'), '');
      final ns = extractNonces(_nonceScript2);
      expect(ns.length, 2);
      // 后出现的那个才是站点真正用于解码的，排在前面
      expect(ns.first, 'd6bf899a0700a55d1a1e4d5d589f218b');
      expect(ns.last, 'eea49e8438636c3d3ac80b47bfa19e61');
    });

    test('多个 nonce 候选时自动挑出能解码的那个', () {
      const good = 'd6bf899a0700a55d1a1e4d5d589f218b';
      final encoded = _obfuscate({'picture': []}, good);
      final decoded = decodeChapterAuto(encoded, [
        'eea49e8438636c3d3ac80b47bfa19e61',
        good,
      ]);
      expect(decoded['picture'], isA<List>());
      expect(
        () => decodeChapterAuto(encoded, ['not-a-nonce']),
        throwsA(isA<MangaException>()),
      );
    });

    test('DATA 自带 = 填充时也能解码', () {
      final encoded = _obfuscate({'picture': []}, nonce) + '==';
      final decoded = decodeChapterData(encoded, nonce);
      expect(decoded['picture'], isA<List>());
    });

    test('按 nonce 删除垃圾字符后能还原 JSON 与图片列表', () {
      final obj = {
        'comic': {'id': 643717, 'title': '饭制海贼王'},
        'chapter': {'cid': 1, 'cTitle': '四皇的首次合作', 'prevCid': 0, 'nextCid': 2},
        'picture': [
          {
            'pid': '15311',
            'width': 1200,
            'height': 1651,
            'url': 'https://manhua.acimg.cn/manhua_detail/0/a.jpg/0',
          },
          {'pid': '15312', 'width': 1200, 'height': 872, 'url': 'https://manhua.acimg.cn/b.jpg/0'},
        ],
      };
      final encoded = _obfuscate(obj, nonce);
      final decoded = decodeChapterData(encoded, nonce);
      expect(decoded['chapter']['cTitle'], '四皇的首次合作');
      expect(decoded['chapter']['nextCid'], 2);
      final pages = parsePages(decoded);
      expect(pages.length, 2);
      expect(pages.first.url, 'https://manhua.acimg.cn/manhua_detail/0/a.jpg/0');
      expect(pages.first.width, 1200);
      expect(pages.first.aspect, closeTo(1200 / 1651, 0.001));
    });

    test('数据缺失时抛可读异常', () {
      expect(
        () => decodeChapterData('', nonce),
        throwsA(isA<MangaException>()),
      );
      expect(
        () => decodeChapterData('@@@@', 'x'),
        throwsA(isA<MangaException>()),
      );
    });

    test('多个 nonce 删除对、超长数字与 base64 外垃圾都能处理', () {
      final obj = {
        'chapter': {'cTitle': '多对 nonce', 'nextCid': 0},
        'picture': [
          for (var i = 0; i < 30; i++)
            {
              'pid': '$i',
              'width': 900,
              'height': 1200,
              'url': 'https://manhua.acimg.cn/p_$i.jpg/0',
            },
        ],
      };
      const multi = '20AA|150bb|99999999999999999999cc';
      final encoded = _obfuscate(obj, multi);
      final decoded = decodeChapterData('$encoded!!\n#', multi);
      expect(decoded['chapter']['cTitle'], '多对 nonce');
      expect(parsePages(decoded).length, 30);
    });
  });

  group('通用能力', () {
    test('图片代理两种写法', () {
      const u = 'https://img.example/a.jpg';
      expect(MangaSource.applyProxy(u, ''), u);
      final a = MangaSource.applyProxy(u, 'https://p.example/i?url=');
      expect(a, contains('url=https%3A%2F%2Fimg.example%2Fa.jpg'));
      final b = MangaSource.applyProxy(u, 'https://p.example/i?x=1&url={url}');
      expect(b, contains('x=1'));
      expect(b, contains('https%3A%2F%2Fimg.example%2Fa.jpg'));
      expect(b, isNot(contains('{url}')));
    });

    test('绝对地址归一化', () {
      expect(absoluteUrl('https://ac.qq.com', '//img.example/a.jpg'),
          'https://img.example/a.jpg');
      expect(absoluteUrl('https://ac.qq.com', 'http://img.example/a.jpg'),
          'https://img.example/a.jpg');
      expect(absoluteUrl('https://ac.qq.com', '/Comic/1'),
          'https://ac.qq.com/Comic/1');
    });

    test('虚拟章节地址能被仓库识别', () {
      final p = MangaRepository.parseChapterUrl('manga:qq:505430:156863');
      expect(p, isNotNull);
      expect(p!.sourceId, 'qq');
      expect(p.comicId, '505430');
      expect(p.cid, '156863');
      expect(MangaRepository.parseChapterUrl('https://x/y'), isNull);
      expect(MangaRepository.isMangaChapter('manga:qq:1:2'), isTrue);
    });

    test('绑定层产出的是漫画 Book，能被书架正确路由', () {
      final d = parseDetail(_detailSample, '505430');
      final src = QqComicSource();
      final book = MangaBinder.toBook(d, src);
      expect(book.isComic, isTrue);
      expect(book.sourceUrl, 'https://ac.qq.com');
      expect(book.name, '航海王');
      expect(MangaBinder.toChapters(d).first.url, startsWith('manga:'));
      expect(MangaBinder.toShelf(d, src).chapters.length, 2);
      expect(MangaBinder.bookSource(src).type.name, 'comic');
      // 多图源后不同源必须拿到不同的 Referer，不能再用写死的 ac.qq.com
      expect(
        MangaBinder.bookSource(KuaikanComicSource()).url,
        'https://www.kuaikanmanhua.com',
      );
    });
  });
}
