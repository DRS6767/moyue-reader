/// 批33 看漫网 + 漫画号离线回归：搜索/详情/章节 JSON、HTML 解析与 AES 参数解密。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/manga_repository.dart';
import 'package:moyue_reader/manga/sources/manhuaren_comic_source.dart';
import 'package:moyue_reader/manga/sources/kanman_comic_source.dart';
import 'package:moyue_reader/manga/sources/manhuahao_comic_source.dart';

void main() {
  group('看漫网 kanman', () {
    test('搜索 JSON：字段/封面升级 https/状态过滤', () {
      const body = '''
      {"status":0,"data":[
        {"comic_id":17745,"comic_name":"凤逆天下","comic_author":"飒飒动漫","cover_img":"http://image.yqmh.com/mh/17745_3_4.jpg","last_chapter_name":"第592话 亲手斩断8"},
        {"comic_id":17745,"comic_name":"重复","cover_img":"http://x/y.jpg"},
        {"comic_id":0,"comic_name":"无 id"}
      ]}
      ''';
      final list = parseKanmanSearchJson(body);
      expect(list, hasLength(1));
      expect(list.first.id, '17745');
      expect(list.first.title, '凤逆天下');
      expect(list.first.cover, 'https://image.yqmh.com/mh/17745_3_4.jpg');
      expect(list.first.url, 'https://www.kanman.com/17745/');
      expect(list.first.latest, '第592话 亲手斩断8');
      expect(list.first.sourceId, 'kanman');
      expect(parseKanmanSearchJson('{"status":1,"data":[]}'), isEmpty);
    });

    test('详情 HTML：meta 字段、封面 data-src、章节去重保序', () {
      const html = '''
      <html><head>
      <meta property="og:novel:book_name" content="凤逆天下">
      <meta property="og:novel:author" content="飒飒动漫">
      <meta property="og:novel:status" content="连载">
      <meta property="og:novel:category" content="冒险,神魔">
      </head><body>
        <div class="frontcover-container">
          <img class="frontcover" src="//resource.mhxk.com/space.gif" data-src="//image.yqmh.com/mh/17745_2_1.jpg">
        </div>
        <div class="introduce"><div class="desc-box"><div class="content">  简介正文  </div></div></div>
        <a href="/17745/1004.html"><div class="img"></div>第1话 神秘的黑玉1</a>
        <a href="/17745/2007.html">第2话</a>
        <a href="/17745/2007.html">重复</a>
        <a href="/17746/2007.html">别的作品</a>
        <a href="/17745/cover.html">非章节</a>
      </body></html>
      ''';
      const brief = MangaBrief(id: '17745', title: '旧标题', cover: '', sourceId: 'kanman', url: 'https://www.kanman.com/17745/');
      final d = parseKanmanDetailHtml(html, brief);
      expect(d.title, '凤逆天下');
      expect(d.author, '飒飒动漫');
      expect(d.status, '连载');
      expect(d.categories, '冒险,神魔');
      expect(d.intro, '简介正文');
      expect(d.cover, 'https://image.yqmh.com/mh/17745_2_1.jpg');
      expect(d.chapters, hasLength(2));
      expect(d.chapters[0].name, '第1话 神秘的黑玉1');
      expect(d.chapters[0].url, 'https://www.kanman.com/17745/1004.html');
      expect(d.chapters[1].name, '第2话');
      expect(d.chapters[1].index, 1);
      expect(d.lastChapter, '第2话');
    });

    test('章节图 JSON：chapter_img_list 过滤空值与非 http', () {
      const body = '''
      {"status":0,"data":{"current_chapter":{"chapter_img_list":["https://a/1.jpg","","//b/2.jpg","https://c/3.jpg"]}}}
      ''';
      final pages = parseKanmanChapterJson(body);
      expect(pages.map((p) => p.url).toList(), ['https://a/1.jpg', 'https://c/3.jpg']);
      expect(parseKanmanChapterJson('{"status":0,"data":{}}'), isEmpty);
    });

    test('已注册且可见', () {
      final repo = MangaRepository();
      expect(repo.sources.containsKey('kanman'), isTrue);
      expect(repo.visibleSources.any((s) => s.id == 'kanman'), isTrue);
      final s = repo.sources['kanman']!;
      expect(s.name, '看漫网');
      expect(s.baseUrl, 'https://www.kanman.com');
    });
  });

  group('漫画人目录修正', () {
    test('站点最新在前的目录翻转为第1话在前，index 重排', () {
      const html = '''
      <html><body>
        <div class="detail-main-info-title">魔法少女</div>
        <div class="detail-main-cover"><img src="https://img.example/c.jpg"></div>
        <a class="chapteritem" href="/m222/">第2话</a>
        <a class="chapteritem" href="/m111/">第1话</a>
      </body></html>
      ''';
      const brief = MangaBrief(id: 'mofashaonv', title: '魔法少女', cover: '', sourceId: 'manhuaren', url: 'https://www.manhuaren.com/manhua-mofashaonv/');
      final d = ManhuarenComicSource.parseDetail(html, brief);
      expect(d.chapters, hasLength(2));
      expect(d.chapters[0].name, '第1话');
      expect(d.chapters[0].id, '111');
      expect(d.chapters[0].index, 0);
      expect(d.chapters[1].name, '第2话');
      expect(d.chapters[1].index, 1);
      expect(d.lastChapter, '第2话');
    });

    test('packer base62：大写 token、级联展开与整词边界', () {
      final k = List<String>.filled(37, '');
      k[0] = '甲';
      k[36] = '0';
      final script = "}('0 A A0 _A A_ 第A话',62,37,'${k.join('|')}'.split('|')";
      expect(
        ManhuarenComicSource.unpackPacker(script, base: 62),
        '甲 甲 A0 _A A_ 第甲话',
      );
      expect(
        ManhuarenComicSource.unpackPacker(script, base: 36),
        '甲 A A0 _A A_ 第A话',
      );
    });
  });

  group('漫画号 manhuahao', () {
    test('搜索 HTML：article.comic-card 字段解析与去重', () {
      const html = '''
      <div class="comic-grid">
        <article class="comic-card">
          <a class="comic-cover" href="/haizeiwang-3gn5G" title="海贼王">
            <img src="https://img.manhuahao.com/cover/haizeiwang-3gn5G.webp" alt="海贼王">
          </a>
          <h3><a href="/haizeiwang-3gn5G">海贼王</a></h3>
          <p>更新至：第1201话</p>
        </article>
        <article class="comic-card">
          <a class="comic-cover" href="/haizeiwang-3gn5G"><img src="https://img.manhuahao.com/cover/x.webp"></a>
          <h3><a href="/haizeiwang-3gn5G">重复</a></h3>
        </article>
      </div>
      ''';
      final list = parseManhuahaoSearchHtml(html);
      expect(list, hasLength(1));
      expect(list.first.id, 'haizeiwang-3gn5G');
      expect(list.first.title, '海贼王');
      expect(list.first.url, 'https://www.manhuahao.com/haizeiwang-3gn5G');
      expect(list.first.latest, '第1201话');
      expect(list.first.cover, 'https://img.manhuahao.com/cover/haizeiwang-3gn5G.webp');
      expect(list.first.sourceId, 'manhuahao');
    });

    test('详情 HTML：dl 作者/状态、简介、章节按数字升序', () {
      const html = '''
      <html><body>
        <h1>海贼王</h1>
        <div class="detail-cover"><img src="https://img.manhuahao.com/cover/haizeiwang-3gn5G.webp"></div>
        <dl>
          <div><dt>作者</dt><dd>尾田荣一郎</dd></div>
          <div><dt>状态</dt><dd>连载中</dd></div>
        </dl>
        <div class="comic-content"> 少年路飞出海 </div>
        <div class="chapter-grid" data-chapter-list>
          <a href="/haizeiwang-3gn5G/10.html">第10话</a>
          <a href="/haizeiwang-3gn5G/2.html">第2话</a>
          <a href="/haizeiwang-3gn5G/2.html">重复</a>
          <a href="/other/3.html">别的作品</a>
        </div>
      </body></html>
      ''';
      const brief = MangaBrief(id: 'haizeiwang-3gn5G', title: '海贼王', cover: '', sourceId: 'manhuahao', url: 'https://www.manhuahao.com/haizeiwang-3gn5G');
      final d = parseManhuahaoDetailHtml(html, brief);
      expect(d.author, '尾田荣一郎');
      expect(d.status, '连载中');
      expect(d.intro, '少年路飞出海');
      expect(d.chapters, hasLength(2));
      expect(d.chapters[0].name, '第2话');
      expect(d.chapters[1].name, '第10话');
      expect(d.chapters[0].url, 'https://www.manhuahao.com/haizeiwang-3gn5G/2.html');
      expect(d.chapters[0].index, 0);
      expect(d.lastChapter, '第10话');
    });

    test('JS 反转义与 params 提取', () {
      expect(jsUnescape(r'a\u002bb\/c'), 'a+b/c');
      expect(jsUnescape(r'\x41\n\\'), 'A\n\\');
      const html = r"""<script>var config = {index_url: '/'}, params = 'AA+B/C';</script>""";
      expect(extractManhuahaoParams(html), r'AA+B/C');
      expect(extractManhuahaoParams('no params here'), isNull);
      expect(extractManhuahaoParams('params = ;'), isNull);
    });

    test('AES 解密章节参数并拼图源；host 校验失败抛错', () {
      const enc =
          r'AAECAwQFBgcICQoLDA0ODwuZbjwJjf9Rn7nFjeq/u+oVeiyF75rhhdG6zL1a6nbAFDXH3jYRzdyuZ3zxvvBMfq+XnSzSBYi0lXQW064dRbLZm3TQIPcpJnrAfYhdo02Np8iWQgWKEOyJwUlAj/PCsz6OKed0nn3jG1seELBAeF5G9Stb5DuXRT6Ie0F8WpAd';
      final pages = decodeManhuahaoChapterImages(enc);
      expect(pages.map((p) => p.url).toList(), [
        'https://s3-sign.gimg.top/a.jpg',
        'https://s3-sign.gimg.top/b_c.jpg',
      ]);
      expect(
        () => decodeManhuahaoChapterImages(enc, expectedHost: 'evil.example'),
        throwsFormatException,
      );
      expect(() => decodeManhuahaoChapterImages('%%%'), throwsFormatException);
    });

    test('已注册且可见、无 Referer 图片头', () {
      final repo = MangaRepository();
      expect(repo.sources.containsKey('manhuahao'), isTrue);
      expect(repo.visibleSources.any((s) => s.id == 'manhuahao'), isTrue);
      final s = repo.sources['manhuahao']!;
      expect(s.name, '漫画号');
      expect(s.baseUrl, 'https://www.manhuahao.com');
      final h = s.imageHeaders('https://s3-sign.gimg.top/a.jpg');
      expect(h.containsKey('Referer'), isFalse);
      expect(h['User-Agent'], isNotEmpty);
    });
  });
}
