/// 新增图源的解析层回归：Nuxt SSR 载荷、dm5 packer、纯 HTML 目录，
/// 以及「多图源各自带自己的图片请求头」这一关键修复。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/manga_repository.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/sources/dm5_comic_source.dart';
import 'package:moyue_reader/manga/sources/js_packer.dart';
import 'package:moyue_reader/manga/sources/nuxt_payload.dart';
import 'package:moyue_reader/manga/sources/onekkk_comic_source.dart';

void main() {
  group('NuxtPayload', () {
    // 与快看漫画同构：函数体里是变量引用，真实值在结尾实参列表里。
    const html = '<html><script>window.__NUXT__=(function(a,b,c,d,e,f,g,h){'
        'return {topic:{comics:[{id:f,title:g},{id:e,title:d}]},'
        'chapter:{comic_images:['
        '{url:"https:\u005cu002F\u005cu002Fcdn.test\u005cu002F1.jpg",url1280:h},'
        '{url:"https:\u005cu002F\u005cu002Fcdn.test\u005cu002F2.jpg"}'
        ']}};'
        '}(false,0,true,"第2话",2002,64873,"第1话",'
        '"https:\u005cu002F\u005cu002Fcdn.test\u005cu002F1_big.jpg"))'
        ';</script></html>';

    test('变量映射能还原章节 id 与标题', () {
      final p = NuxtPayload.parse(html);
      expect(p, isNotNull);
      final entries = p!.entries('comics');
      expect(entries.length, 2);
      expect(entries[0].id, '64873');
      expect(entries[0].title, '第1话');
      expect(entries[1].id, '2002');
      expect(entries[1].title, '第2话');
    });

    test('url1280 既支持字面量也支持变量引用，并还原 \\u002F', () {
      final p = NuxtPayload.parse(html)!;
      expect(p.urlValues('comic_images', attr: 'url'), [
        'https://cdn.test/1.jpg',
        'https://cdn.test/2.jpg',
      ]);
      expect(p.urlValues('comic_images', attr: 'url1280'), [
        'https://cdn.test/1_big.jpg',
      ]);
    });

    test('找不到 NUXT 时返回 null，不抛异常', () {
      expect(NuxtPayload.parse('<html>plain</html>'), isNull);
    });
  });

  group('JsPacker（1kkk chapterfun.ashx）', () {
    // 真实站点响应（2026-11-10 抓样），签名已脱敏为固定值。
    const packed = r'''eval(function(p,a,c,k,e,d){e=function(c){return(c<a?"":e(parseInt(c/a)))+((c=c%a)>35?String.fromCharCode(c+29):c.toString(36))};if(!''.replace(/^/,String)){while(c--)d[e(c)]=k[c]||e(c);k=[function(e){return d[e]}];e=function(){return'\\w+'};c=1;};while(c--)if(k[c])p=p.replace(new RegExp('\\b'+e(c)+'\\b','g'),k[c]);return p;}('j 8(){2 5=3;2 7=\'a\';2 6="4://h-k-m-l-g.b.f/e/c/3";2 1=["/n.9","/t.9"];s(2 i=0;i<1.u;i++){p(/^(4?:)?\\/\\//i.o(1[i])){r}1[i]=6+1[i]+\'?5=3&7=a\'}q 1}2 d;d=8();',31,31,'|pvalue|var|578500|https|cid|pix|key|dm5imagefun|jpg|554702946bf503857cda5d84aada4499|cdndm5|40683||41|com|98|manhua1032||function|61|50|174|1_1242|test|if|return|continue|for|2_7839|length'.split('|'),0,{}))''';

    test('能还原出浏览器 eval 后的源码', () {
      final js = JsPacker.unpack(packed);
      expect(js, isNotNull);
      expect(js, contains('var pix="https://manhua1032'));
      expect(js, contains('var pvalue=["/1_1242.jpg","/2_7839.jpg"]'));
    });

    test('拼出带当次签名的绝对图片地址', () {
      final js = JsPacker.unpack(packed)!;
      final urls = JsPacker.imageUrls(js);
      expect(urls.length, 2);
      expect(urls.first, contains('/1_1242.jpg?cid=578500&key='));
      expect(urls.first, contains('554702946bf503857cda5d84aada4499'));
      expect(urls.last, contains('/2_7839.jpg'));
    });

    test('非 packer 文本返回 null', () {
      expect(JsPacker.unpack('hello'), isNull);
    });

    test('多轮替换顺序/下划线边界/中文相邻与旧实现一致', () {
      const dict = '<3>|B|C|A 0 _0 1 3';
      const script =
          "eval(function(p,a,c,k,e,d){...}('3 0 10 _3 3_ 第1话2',36,4,'<3>|B|C|A 0 _0 1 3'.split('|'),0,{}))";
      expect(
        JsPacker.unpack(script),
        'A <3> _0 B 3 <3> 10 _3 3_ 第B话C',
      );
    });
  });

  group('极速漫画静态解析', () {
    test('搜索结果卡', () {
      const html = '<a href="/manhua40683/" title="元尊" style="x">元尊</a>'
          '<a href="/manhua999/" title="别的书">别的书</a>';
      final list = OneKkkComicSource.parseSearch(html);
      expect(list.map((e) => e.id), ['40683', '999']);
      expect(list.first.title, '元尊');
      expect(list.first.sourceId, '1kkk');
    });

    test('目录只取 #chapterlistload 里的章节，并按话 id 去重', () {
      const html = '<div id="chapterlistload"><ul>'
          '<a href="/ch1-578500/" title="周家圣龙（上）">'
          '<a href="/ch1-578589/" title="周家圣龙（下）">'
          '<a href="/ch1-578500/" title="第1回">'
          '</ul></div>'
          '<a href="/ch99-111/" title="推荐位不该进目录">';
      final d = OneKkkComicSource.parseDetail(
        html,
        const MangaBrief(
          id: '40683',
          title: '元尊',
          cover: '',
          sourceId: '1kkk',
          url: 'https://www.1kkk.com/manhua40683/',
        ),
      );
      expect(d.chapters.length, 2);
      expect(d.chapters.first.url, 'manga:1kkk:40683:578500');
      expect(d.chapters.first.name, contains('周家圣龙（上）'));
    });
  });

  group('动漫屋静态解析', () {
    test('搜索结果卡', () {
      const html = '<a href="/manhua-jinjide-bba/" title="进击的BBA">'
          '<a href="/manhua-other/" title="别的书">';
      final list = Dm5ComicSource.parseSearch(html);
      expect(list.map((e) => e.id), ['jinjide-bba', 'other']);
      expect(list.first.title, '进击的BBA');
      expect(list.first.url, 'https://www.dm5.com/manhua-jinjide-bba/');
    });

    test('没搜到时站点塞的推荐不当作搜索结果', () {
      expect(
        Dm5ComicSource.parseSearch(
          '<div class="search_head">很遗憾，您搜索的内容暂时没有找到</div>'
          '<a href="/manhua-recommend/" title="推荐">',
        ),
        isEmpty,
      );
    });

    test('目录只取 #chapterlistload 里的 /m 章节，并按 cid 去重', () {
      const html = '<div id="chapterlistload"><ul>'
          '<a href="/m134620/" title="第1话">第1话（28P）</a>'
          '<a href="/m134621/" title="第2话">第2话</a>'
          '<a href="/m134620/" title="重复">重复</a>'
          '</ul></div>'
          '<a href="/m999999/" title="推荐位">';
      final d = Dm5ComicSource.parseDetail(
        html,
        const MangaBrief(
          id: 'jinjide-bba',
          title: '进击的BBA',
          cover: '',
          sourceId: 'dm5',
          url: 'https://www.dm5.com/manhua-jinjide-bba/',
        ),
      );
      expect(d.chapters.length, 2);
      expect(d.chapters.first.id, '134620');
      expect(d.chapters.first.url, 'manga:dm5:jinjide-bba:134620');
      expect(d.chapters.first.name, '第1话（28P）');
    });
  });

  group('多图源图片请求头', () {
    test('按虚拟章节地址里的源 id 分发，不再共用 ac.qq.com', () {
      final repo = MangaRepository();
      // v1.26.60 新增 4 个 Yukina 源（去掉两个重复的后）：6 + 4 = 10；
      // v1.30.6 再加禁漫大王（POST 搜索）→ 11；v1.31.2 下线 ComicABC → 10；
      // v1.34.1 接入禁漫 JM 官方 API（成人源，默认隐藏）→ 11；
      // 批29 接入漫蛙漫画（POST 搜索 + AES 章节图片参数）→ 12；
      // 批32 接入漫画人 + 镜像站规则族（瓜子/松子/榛果/火龙果/漫画之家）→ 18；
      // 批33 接入看漫网 + 漫画号 → 20。
      expect(repo.sources.length, 20);
      for (final id in ['manhuaren', 'guazi', 'songzi', 'hazel', 'hlg', 'mhguicc', 'kanman', 'manhuahao']) {
        expect(repo.sources.containsKey(id), isTrue, reason: id);
      }
      expect(repo.sources.containsKey('manwamh'), isTrue);
      expect(repo.sources.containsKey('jm'), isTrue);
      expect(repo.visibleSources.map((s) => s.id), isNot(contains('jm')));
      expect(repo.sources.containsKey('baozimh'), isTrue);
      expect(repo.sources.containsKey('dm5'), isTrue);
      expect(repo.sources.containsKey('qq'), isTrue);
      expect(repo.sources.containsKey('kuaikan'), isTrue);
      expect(repo.sources.containsKey('1kkk'), isTrue);
      expect(repo.sources.containsKey('mangadex'), isTrue);
      expect(repo.sources.containsKey('komiic'), isFalse);
      expect(repo.sources.containsKey('copymanga'), isFalse);
      expect(repo.sources.containsKey('dmzj'), isFalse);
      expect(repo.sources.containsKey('jmdw'), isTrue);

      final qq = repo.imageHeadersFor(
        'manga:qq:628970:4',
        'https://manhua.acimg.cn/x.jpg',
      );
      expect(qq['Referer'],
          'https://ac.qq.com/ComicView/index/id/628970/cid/4');

      final kk = repo.imageHeadersFor(
        'manga:kuaikan:1745:64873',
        'https://hs1-p1.v3mh.com/x.jpg',
      );
      expect(kk['Referer'], 'https://www.kuaikanmanhua.com/');

      final md = repo.imageHeadersFor(
        'manga:mangadex:abc:def',
        'https://cmdxd98sb0x3yprd.mangadex.network/x.jpg',
      );
      expect(md['Referer'], isNull, reason: 'MangaDex 节点不能伪造 Referer');
      expect(md['User-Agent'], 'moyue/1.6');

      final one = repo.imageHeadersFor(
        'manga:1kkk:40683:578500',
        'https://manhua1032.cdndm5.com/x.jpg',
      );
      expect(one['Referer'], 'https://www.1kkk.com/');

      final dm5 = repo.imageHeadersFor(
        'manga:dm5:jinjide-bba:134620',
        'https://manhua1021.cdndm5.com/x.jpg',
      );
      expect(dm5['Referer'], 'https://www.dm5.com/');
    });
  });
}
