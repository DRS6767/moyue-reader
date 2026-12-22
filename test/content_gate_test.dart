/// 探索页准入闸的三条判据回归：正规平台白名单、成人内容信号、推荐池准入。
///
/// 【为什么钉得这么死】
/// 探索页以前从 62 条 `sources_live.json` 源里随机取样，其中 58 条是 biquge
/// 镜像 / 纯 IP / `.info` 野域名。用户的原话是「识别哪些的 18 禁的，不要出现
/// 在推荐页中……推荐你干脆只能推正规平台的书」。这三条判据一松，页面上就会
/// 重新冒出盗版采集站和成人向标题，而界面本身不会报错 —— 只能靠这里钉住。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/recommend/content_gate.dart';

/// 造一条最小可用的书（默认是合法组合：正规源 + 有封面 + 正常书名）。
Book _book({
  String name = '凡人修仙传',
  String author = '',
  String cover = 'https://img.example/c.jpg',
  String intro = '',
  String kind = '',
  String sourceUrl = 'https://fanqienovel.com',
  String sourceName = '番茄',
}) => Book(
  name: name,
  author: author,
  coverUrl: cover,
  intro: intro,
  kind: kind,
  bookUrl: '$sourceUrl/book/1',
  sourceUrl: sourceUrl,
  sourceName: sourceName,
);

void main() {
  group('isLegitPlatform：正规平台白名单', () {
    test('番茄 / 七猫 / 起点 / QQ阅读 / 刺猬猫 / SF 都算正规', () {
      expect(isLegitPlatform('https://fanqienovel.com'), isTrue);
      expect(isLegitPlatform('https://www.qimao.com'), isTrue);
      expect(isLegitPlatform('https://m.qidian.com'), isTrue);
      expect(isLegitPlatform('https://book.qq.com'), isTrue);
      expect(isLegitPlatform('https://www.ciweimao.com'), isTrue);
      expect(isLegitPlatform('https://s.sfacg.com'), isTrue);
    });

    test('其余白名单站（飞卢 / 轻小说 / 文库 / 17K / 次元姬…）也算正规', () {
      expect(isLegitPlatform('https://b.faloo.com'), isTrue);
      expect(isLegitPlatform('https://www.linovel.net'), isTrue);
      expect(isLegitPlatform('https://www.wenku8.net'), isTrue);
      expect(isLegitPlatform('https://search.17k.com'), isTrue);
      expect(isLegitPlatform('https://m.ciyuanji.com'), isTrue);
      expect(isLegitPlatform('https://www.aaatxt.com'), isTrue);
      expect(isLegitPlatform('https://www.esjzone.one'), isTrue);
      expect(isLegitPlatform('https://www.kadokado.com.tw'), isTrue);
    });

    test('子域与带 query 的地址也要认（企鹅阅读 / 爱奇艺文学）', () {
      expect(isLegitPlatform('https://ubook.reader.qq.com/?g_f=4000001'), isTrue);
      expect(isLegitPlatform('https://wenxue.iqiyi.com'), isTrue);
      expect(isLegitPlatform('https://www.17k.com/book/1'), isTrue);
    });

    test('盗版采集站一律 false（真实存在的 host）', () {
      expect(isLegitPlatform('http://23.225.143.232'), isFalse);
      expect(isLegitPlatform('http://www.16kbook.net'), isFalse);
      expect(isLegitPlatform('http://www.xs5200.com/'), isFalse);
      expect(isLegitPlatform('https://www.biqu5200.com'), isFalse);
      expect(isLegitPlatform('http://www.aixiashu.la'), isFalse);
      expect(isLegitPlatform('https://biquge345.com'), isFalse);
      expect(isLegitPlatform('http://www.bequ6.info'), isFalse);
    });

    test('空串 / 纯 IP / 白名单的子串伪装都不成立', () {
      expect(isLegitPlatform(''), isFalse);
      expect(isLegitPlatform('   '), isFalse);
      // `contains('fanqie')` 这种写法会把伪装域名也放进来，白名单必须按 host 判。
      expect(isLegitPlatform('https://fanqie-pirate.xyz'), isFalse);
      expect(isLegitPlatform('https://qimao-copy.cc'), isFalse);
    });

    test('改名兜底：名字含正规站名且 URL 非空才算', () {
      expect(
        isLegitPlatform('https://my-mirror.example', sourceName: '我的番茄源'),
        isTrue,
      );
      expect(
        isLegitPlatform('https://my-mirror.example', sourceName: '刺猬猫备份'),
        isTrue,
      );
      // 名字像正规、URL 却是空串 → 不能单独成立（随便改名就能绕过）。
      expect(isLegitPlatform('', sourceName: '番茄'), isFalse);
      // 名字与白名单都不沾 → false。
      expect(
        isLegitPlatform('https://biquge345.com', sourceName: '笔趣阁'),
        isFalse,
      );
    });
  });

  group('looksAdultContent：成人信号命中', () {
    test('高置信词表命中即判', () {
      const cases = <String>[
        '18禁禁爱的她',
        '肉文合集',
        '调教游戏',
        '性奴日记',
        '乱伦之家',
      ];
      for (final t in cases) {
        expect(looksAdultContent(name: t), isTrue, reason: '「$t」该被拦下');
      }
    });

    test('简介 / 标签 / 作者栏命中同样算', () {
      expect(looksAdultContent(intro: '本文含成人向情节'), isTrue);
      expect(looksAdultContent(kind: '肉文'), isTrue);
      expect(looksAdultContent(name: '某某', author: '淫雨'), isTrue);
    });

    test('组合模式：处男处子 + 调教 / 总裁 + 强制 / 母子 + 禁忌', () {
      expect(looksAdultContent(name: '处子的调教手册'), isTrue);
      expect(looksAdultContent(name: '总裁强制爱'), isTrue);
      expect(looksAdultContent(name: '母子的禁忌'), isTrue);
      // 组合不齐就不算（宁可不误伤）。
      expect(looksAdultContent(name: '总裁的替嫁新娘'), isFalse);
    });

    test('正常网文名不能被误伤（真实书名）', () {
      const normal = <String>[
        '总裁的替嫁新娘',
        '欲望都市',
        '暧昧不清',
        '娇妻',
        '婚前试爱',
        '宠妃',
        '斗破苍穹',
        '凡人修仙传',
      ];
      for (final t in normal) {
        expect(looksAdultContent(name: t), isFalse, reason: '「$t」不该被拦');
      }
    });

    test('不是书的东西：漫画 / 图集 / 资源 / 下载 / APP 地址页', () {
      expect(looksAdultContent(name: '某某漫画'), isTrue);
      expect(looksAdultContent(kind: '漫画'), isTrue);
      expect(looksAdultContent(name: '本站最新地址发布页'), isTrue);
      expect(looksAdultContent(name: 'APP下载'), isTrue);
      expect(looksAdultContent(name: '客户端'), isTrue);
    });

    test('漫画栏调用时传 checkNonBook:false，只查成人信号', () {
      expect(looksAdultContent(name: '火影漫画', checkNonBook: false), isFalse);
      expect(looksAdultContent(name: '18禁漫画', checkNonBook: false), isTrue);
    });
  });

  group('recommendAllowed：推荐池准入', () {
    test('正规平台 + 有封面 + 正常书名 → 放行', () {
      expect(recommendAllowed(_book()), isTrue);
    });

    test('正规平台但没封面 → 拦下', () {
      expect(recommendAllowed(_book(cover: ' ')), isFalse);
    });

    test('正规平台但没书名 → 拦下', () {
      expect(recommendAllowed(_book(name: '')), isFalse);
    });

    test('盗版采集站的书 → 拦下（即使有封面有名字）', () {
      expect(
        recommendAllowed(
          _book(sourceUrl: 'http://23.225.143.232', sourceName: '自动配源'),
        ),
        isFalse,
      );
      expect(
        recommendAllowed(
          _book(sourceUrl: 'https://www.biqu5200.com', sourceName: '笔趣阁'),
        ),
        isFalse,
      );
    });

    test('正规平台有封面但书名涉黄 → 拦下', () {
      expect(recommendAllowed(_book(name: '18禁禁爱')), isFalse);
    });

    test('书自带的 sourceUrl 为空时，用调用方补的 sourceUrl 兜底', () {
      expect(
        recommendAllowed(_book(sourceUrl: ''), sourceUrl: 'https://www.qimao.com'),
        isTrue,
      );
    });
  });

  group('isUsableCoverUrl：默认占位封面过滤', () {
    test('正常 http(s) 封面通过', () {
      expect(isUsableCoverUrl('https://img.example.com/cover/123.jpg'), isTrue);
      expect(isUsableCoverUrl('http://img.example.com/a.webp?x=1'), isTrue);
    });

    test('空串、data 非图、站标/占位图被拦', () {
      expect(isUsableCoverUrl(' '), isFalse);
      expect(isUsableCoverUrl('/images/nocover.png'), isFalse);
      expect(isUsableCoverUrl('https://x.com/static/no-image.jpg'), isFalse);
      expect(isUsableCoverUrl('https://x.com/placeholder.png'), isFalse);
      expect(isUsableCoverUrl('https://x.com/site_logo.png?w=200'), isFalse);
    });
  });
}
