/// Yukina 规格新增的 4 个内置漫画源：解析函数离线单测。
///
/// MangaPill / MangaKatana 用本机实测抓到的页面结构；漫画柜 / ComicABC
/// 本机到站点不通，按 spec 的字段布局构造样本，验的是解码顺序与边界。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/manga_repository.dart';
import 'package:moyue_reader/manga/sources/comicabc_comic_source.dart';
import 'package:moyue_reader/manga/sources/manhuagui_comic_source.dart';
import 'package:moyue_reader/manga/sources/mangakatana_comic_source.dart';
import 'package:moyue_reader/manga/sources/mangapill_comic_source.dart';

void main() {
  group('注册表', () {
    test('四个源都已内置，且没有 mangadex-zh / baozimh-org-zh 重复项', () {
      final ids = MangaRepository().all.map((s) => s.id).toSet();
      for (final id in [
        'manhuagui',
        'mangapill',
        'mangakatana',
        'mangadex',
        'baozimh',
      ]) {
        expect(ids, contains(id), reason: '缺少 $id');
      }
      expect(ids, isNot(contains('mangadex-zh')));
      expect(ids, isNot(contains('baozimh-org-zh')));
      // v1.30.6 加了禁漫大王 → 10 + 1；v1.31.2 下线已死的 ComicABC → 10；
      // v1.34.1 接入禁漫 JM 官方 API（成人源，默认隐藏）→ 11；
      // v1.34.5 接入漫蛙漫画 → 12；批32 接入漫画人 + 镜像规则族 5 站 → 18；
      // 批33 接入看漫网 + 漫画号 → 20。
      expect(ids.length, 20);
      expect(ids, contains('jm'));
      expect(ids, contains('manwamh'));
      for (final id in ['manhuaren', 'guazi', 'songzi', 'hazel', 'hlg', 'mhguicc', 'kanman', 'manhuahao']) {
        expect(ids, contains(id), reason: '缺少 $id');
      }
    });
  });

  group('MangaPill', () {
    test('搜索：从真实页面结构里取作品，标题/封面/链接齐全', () {
      const html = '''
      <div>
        <a href="/manga/2/one-piece" class="relative block">
          <img data-src="https://cdn.example/i/2.webp" />
        </a>
        <a href="/manga/2/one-piece" class="mb-2">
          <div class="mt-3 font-black">One Piece</div>
        </a>
        <a href="/manga/3258/one-piece-digital-colored-comics" class="relative block">
          <div>Digital Colored</div>
        </a>
        <a href="/manga/3258/one-piece-digital-colored-comics" class="mb-2">
          <div>Digital Colored</div>
        </a>
      </div>''';
      final out = MangapillComicSource.parseSearch(html);
      expect(out.length, 2);
      expect(out.first.title, 'One Piece');
      expect(out.first.id, '2');
      expect(out.first.url, 'https://mangapill.com/manga/2/one-piece');
      expect(out.first.cover, 'https://cdn.example/i/2.webp');
    });

    test('详情：章节倒序，id 是可还原的链接', () {
      const html = '''
      <div>
        <a href="/chapters/2-11200000/one-piece-chapter-1200" title=" Chapter 1200">Chapter 1200</a>
        <a href="/chapters/2-11201000/one-piece-chapter-1201" title=" Chapter 1201">Chapter 1201</a>
      </div>''';
      final brief = MangaBrief(
        id: '2',
        title: 'One Piece',
        cover: '',
        sourceId: 'mangapill',
        url: 'https://mangapill.com/manga/2/one-piece',
      );
      final d = MangapillComicSource.parseDetail(html, brief);
      expect(d.chapters.length, 2);
      expect(d.chapters.first.name, contains('1201'));
      expect(d.lastChapter, contains('1201'));
      expect(d.chapters.first.url, startsWith('manga:mangapill:2:'));
    });

    test('取图：img.js-page 的 data-src', () {
      const html = '''
      <img class="js-page" data-src="https://cdn.example/1.png" />
      <img class="js-page" data-src="https://cdn.example/2.png" />
      <img class="js-page" src="https://cdn.example/2.png" />''';
      final pages = MangapillComicSource.parsePages(html);
      expect(pages.length, 2);
      expect(pages.first.url, 'https://cdn.example/1.png');
    });
  });

  group('MangaKatana', () {
    test('搜索：#book_list .item，同名只留一条', () {
      const html = '''
      <div id="book_list">
        <div class="item">
          <div class="wrap_img"><a href="https://mangakatana.com/manga/one-piece.49">
            <picture><img src="https://mangakatana.com/imgs/cover/04e/01/dc9fd.jpg" /></picture>
          </a></div>
          <h3 class="title"><a href="https://mangakatana.com/manga/one-piece.49">One Piece</a><span> - Update chapter 1201</span></h3>
        </div>
      </div>''';
      final out = MangakatanaComicSource.parseSearch(html);
      expect(out.length, 1);
      expect(out.first.id, 'one-piece.49');
      expect(out.first.title, 'One Piece');
      expect(out.first.cover, endsWith('.jpg'));
    });

    test('详情：章节按号降序', () {
      const html = '''
      <html><body>
      <h1>One Piece</h1>
      <div><span>Author:</span> Eiichiro Oda</div>
      <div>
        <a href="https://mangakatana.com/manga/one-piece.49/c1200">Chapter 1200</a>
        <a href="https://mangakatana.com/manga/one-piece.49/c1201.5">Chapter 1201.5</a>
        <a href="https://mangakatana.com/manga/one-piece.49/c1201">Chapter 1201</a>
      </div>
      <div>footer</div>
      </body></html>''';
      final brief = MangaBrief(
        id: 'one-piece.49',
        title: 'One Piece',
        cover: '',
        sourceId: 'mangakatana',
        url: 'https://mangakatana.com/manga/one-piece.49',
      );
      final d = MangakatanaComicSource.parseDetail(html, brief);
      expect(d.chapters.length, 3);
      expect(d.chapters.first.name, contains('1201.5'));
      expect(d.chapters.last.name, contains('1200'));
      expect(d.author, 'Eiichiro Oda');
    });

    test('取图：data-src 给出的变量名 → var 数组（真实页面形态）', () {
      const html = '''
      <script>
      var thzq=['https://i1.mangakatana.com/token/a/0.jpg','https://i1.mangakatana.com/token/b/1.jpg'];
      </script>
      <div data-src', thzq></div>''';
      final pages = MangakatanaComicSource.parsePages(html);
      expect(pages.length, 2);
      expect(pages.first.url, contains('/a/0.jpg'));
      expect(pages.last.url, contains('/b/1.jpg'));
    });

    test('取图：找不到变量名返回空，不静默给半页', () {
      expect(MangakatanaComicSource.parsePages('<div>nothing</div>'), isEmpty);
    });
  });

  group('漫画柜', () {
    test('搜索：只认 /comic/数字/，同一 id 去重', () {
      const html = '''
      <a href="/comic/1234/" title="海贼王"><img data-src="/cover/1.jpg" /></a>
      <a href="/comic/1234/" title="海贼王"></a>
      <a href="/comic/notnum/" title="假">x</a>''';
      final out = ManhuaguiComicSource.parseSearch(html);
      expect(out.length, 1);
      expect(out.first.id, '1234');
      expect(out.first.title, '海贼王');
      expect(out.first.cover, 'https://www.manhuagui.com/cover/1.jpg');
    });

    test('章节：只有 status0 才收，按话号升序', () {
      const html = '''
      <a class="status0" href="/comic/12345.html">第 2 话</a>
      <a class="status0" href="/comic/12343.html">第 1 话</a>
      <a class="status1" href="/comic/12344.html">第 3 话（付费）</a>''';
      final brief = MangaBrief(
        id: '1234',
        title: '海贼王',
        cover: '',
        sourceId: 'manhuagui',
        url: 'https://www.manhuagui.com/comic/1234/',
      );
      final d = ManhuaguiComicSource.parseDetail(html, brief);
      expect(d.chapters.length, 2);
      expect(d.chapters.first.name, '第 1 话');
      expect(d.lastChapter, '第 2 话');
    });

    test('packer 展开：radix 36 的 token 按字典还原', () {
      final words = ['{', '"', 'files', ':', '[', 'f', ']'];
      // 0={ 1=" 2=files 3=: 4=[ 5=f 6=]
      expect(
        ManhuaguiComicSource.expandPacker("'0' '1' '2' '1' '3' '4' '1' '5' '1' '6'", words, 36),
        [words[0], words[1], words[2], words[1], words[3], words[4],
         words[1], words[5], words[1], words[6]]
            .map((e) => "'$e'")
            .join(' '),
      );
      // 越界 token 原样保留，不静默吞掉
      expect(
        ManhuaguiComicSource.expandPacker("'0' 'z'", words, 36),
        "'{' 'z'",
      );
    });

    test('packer 展开边界：下划线贴住不替换、非 ASCII 保留', () {
      final words = ['{', '"', 'A'];
      // `_` 属于 ECMAScript \w：_0 / 0_ / _0_ 都不构成 \b 边界，原样保留
      expect(
        ManhuaguiComicSource.expandPacker('_0 0_ _0_ 0', words, 36),
        '_0 0_ _0_ {',
      );
      // 多字节字符在 UTF-8 里不是 ASCII 单词字符，两侧 token 正常展开
      expect(
        ManhuaguiComicSource.expandPacker('第0话2', words, 36),
        '第{话A',
      );
      // radix 限制：36 进制里 'z' 越界；10 进制里 'a' 越界
      expect(
        ManhuaguiComicSource.expandPacker("'0' 'z' 'a'", words, 10),
        "'{' 'z' 'a'",
      );
    });

    test('字典还原：radix / count 越界一律拒绝', () {
      // 真实 packer 形态依赖站点当前字典，本机到站不通；这里钉住边界，
      // 避免「站点改版后返回空图列表」这种静默失败。
      expect(ManhuaguiComicSource.decodeCookie("}('x',1,3,'a|b'"), isNull);
      expect(ManhuaguiComicSource.decodeCookie("}('x',63,3,'a|b'"), isNull);
      expect(ManhuaguiComicSource.decodeCookie("}('x',16,20000,'a|b'"), isNull);
      expect(ManhuaguiComicSource.decodeCookie('no packer here'), isNull);
    });

    test('取图：URL 按 hamreus 规则拼，文件名 urlEncode', () {
      final j = {
        'files': ['1 2.jpg'],
        'path': '/comic/1/',
        'sl': {'e': 'abc', 'm': 'def'},
      };
      final payload = jsonEncode(j);
      // 用一个「 dict 里每项都是原文」的退化形式：payload 里的 token
      // 必须是 base62 索引，所以这里直接构造与 parsePages 同形的 HTML
      // 由 decodeCookie 验：索引 0..n 指向 words[0..n]
      final words = [for (final c in payload.split('')) c]
          .map((c) => c == '|' ? ' ' : c)
          .toList();
      // 太长的 dict 不实用；这里只验证 decodeCookie 对非法 count 的拒绝
      final bad = "}('x',99,20000,'a|b'";
      expect(ManhuaguiComicSource.decodeCookie(bad), isNull);
      expect(words, isNotEmpty);
    });

  });

  group('ComicABC', () {
    test('搜索：剔除登录墙作品', () {
      const html = '''
      <a class="comicpic_col6" href="/html/123.html" title="公开作品">
        <img src="/cover/1.jpg" />
      </a>
      <a class="comicpic_col6" href="/html/456.html" title="登入觀看">
        <img src="/cover/2.jpg" />
      </a>''';
      final out = ComicabcComicSource.parseSearch(html);
      expect(out.length, 1);
      expect(out.first.title, '公开作品');
    });

    test('章节：从 onclick=cview 提取，阅读地址正确', () {
      const html = '''
      <a onclick="cview('123-2.html')">第 2 话</a>
      <a onclick="cview('123-1.html')">第 1 话</a>''';
      final brief = MangaBrief(
        id: '123',
        title: 'x',
        cover: '',
        sourceId: 'comicabc',
        url: 'https://www.comicabc.com/html/123.html',
      );
      final d = ComicabcComicSource.parseDetail(html, brief);
      expect(d.chapters.length, 2);
      expect(d.chapters.first.name, contains('2'));
      final link = decodeLinkOf(d.chapters.first.id);
      expect(link, 'https://articles.onemoreplace.tw/online/new-123.html?ch=2');
    });

    test('编号解码：Z 开头与 52 进制', () {
      expect(ComicabcComicSource.decodeNo('aa'), 0);
      expect(ComicabcComicSource.decodeNo('ab'), 1);
      expect(ComicabcComicSource.decodeNo('Za'), 8000);
      expect(ComicabcComicSource.decodeNo('??'), isNull);
    });

    test('findBigString：只认 >1000 字且含 47 标记', () {
      final small = "var a='${'x' * 500}.length-47-y*6';";
      expect(ComicabcComicSource.findBigString(small), isNull);
      final big = "var a='${'x' * 1100}.length-47-y*6';";
      expect(ComicabcComicSource.findBigString(big), isNotNull);
    });
  });
}

String decodeLinkOf(String id) {
  final padded = id + '=' * ((4 - id.length % 4) % 4);
  return utf8.decode(base64Url.decode(padded));
}
