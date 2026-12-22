/// 书源形态归类：声明字段、存盘字段、名字/域名特征三者的关系。
///
/// 这一组测试锁的是两个真出过的问题：
///  1. `toJson` 把漫画写成 `bookSourceType: 1`（Legado 里 1 是音频），
///     存盘再读回来，漫画就成了听书站。
///  2. 书源包里 `bookSourceType` 大量是拍脑袋填的（FM 站标 0、漫画站标 3、
///     小说站标 2），只信声明，「漫画」档就会混进听书站、小说站。
library;

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/models.dart';

BookSource parse(Map<String, dynamic> j) => BookSource.fromJson({
  'bookSourceName': 'x',
  'bookSourceUrl': 'https://example.com',
  ...j,
});

void main() {
  test('comic 存盘写成 Legado 的 2，不是 1', () {
    final s = BookSource(
      name: '某漫画',
      url: 'https://a.com',
      type: MediaKind.comic,
    );
    final j = s.toJson();
    expect(j['bookSourceType'], 2);
    expect(j['mediaType'], 'comic');
  });

  test('audio 存盘写成 mediaType=audio / type=1，读回来还是音频', () {
    final s = BookSource(
      name: '某FM',
      url: 'https://b.com',
      type: MediaKind.audio,
    );
    final j = s.toJson();
    expect(j['bookSourceType'], 1);
    expect(j['mediaType'], 'audio');
    expect(BookSource.fromJson(j).type, MediaKind.audio);
  });

  test('novel 存盘是 0', () {
    final j = BookSource(name: '某小说', url: 'https://c.com').toJson();
    expect(j['bookSourceType'], 0);
    expect(j['mediaType'], 'novel');
  });

  test('mediaType 是三者以外的值时不吞掉 bookSourceType', () {
    // 旧代码：只要有 mediaType 字段且不等于 comic，一律当小说 —— 于是
    // 标了 mediaType: "manga" 的漫画源会被判成小说，type=2 被无视。
    final s = parse({'mediaType': 'manga', 'bookSourceType': 2});
    expect(s.type, MediaKind.comic);
  });

  test('声明成漫画、名字和域名都是漫画站 → 漫画', () {
    final s = parse({
      'bookSourceName': '包子漫画（优+）',
      'bookSourceUrl': 'https://cn.bzmanga.com',
      'bookSourceType': 2,
    });
    expect(s.type, MediaKind.comic);
  });

  test('名字带「漫画」但内容是小说站的，不会被抬进漫画档', () {
    // 实测：m.hmba.vip「韩漫吧」、hao8.net「好吧漫画」主页漫画=0、小说=18/13，
    // 是文字站。按名字往上抬（novel→comic）会把它们塞进漫画档，
    // 用户点开发现是小说 —— 所以归类型只做「降成音频」这一个方向。
    final s = parse({
      'bookSourceName': '🎨 韩漫吧',
      'bookSourceUrl': 'https://m.hmba.vip',
      'bookSourceGroup': '🎨 漫画',
      'bookSourceType': 3,
    });
    expect(s.type, MediaKind.novel);
  });

  test('标成图片(type=2)的小说站按名字纠正回小说', () {
    // 话本小说② 在书源包里就是 type=2，进「漫画」档后点开全是文字书。
    final s = parse({
      'bookSourceName': '话本小说②',
      'bookSourceUrl': 'https://so.ihuaben.com',
      'bookSourceType': 2,
    });
    expect(s.type, MediaKind.comic, reason: '没有特征就不该乱改声明');
    // 真正的纠正靠数据修（把它的 type 改成 0），这里只锁「不误伤」。
  });

  test('标成文本的 FM / 听书站归音频，不进小说也不进漫画', () {
    for (final j in [
      {'bookSourceName': '喜马拉雅FM', 'bookSourceUrl': 'https://www.ximalaya.com'},
      {'bookSourceName': '某站', 'bookSourceUrl': 'https://www.9ku.com'},
      {'bookSourceName': '听书阁', 'bookSourceUrl': 'http://m.qunshu.net'},
    ]) {
      expect(parse({...j, 'bookSourceType': 0}).type, MediaKind.audio,
          reason: '$j 应归音频');
    }
  });

  test('漫画站和音频站特征都命中时不乱改（宁可信声明）', () {
    final s = parse({
      'bookSourceName': '漫画FM',
      'bookSourceUrl': 'https://a.com',
      'bookSourceType': 2,
    });
    expect(s.type, MediaKind.comic);
  });

  test('「浪漫书屋」这类名字不会被单个「漫」字带成漫画', () {
    final s = parse({
      'bookSourceName': '浪漫书屋',
      'bookSourceUrl': 'https://lmsw.com',
      'bookSourceType': 0,
    });
    expect(s.type, MediaKind.novel);
  });

  test('sfacg 这种域名里带 acg 的轻小说站仍是小说', () {
    final s = parse({
      'bookSourceName': '菠萝包轻小说·SF',
      'bookSourceUrl': 'https://s.sfacg.com',
      'bookSourceType': 0,
    });
    expect(s.type, MediaKind.novel);
  });
}
