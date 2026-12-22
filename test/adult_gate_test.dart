import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/adult_gate.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_repo.dart';

void main() {
  test('成人书源分类命中常见成人站，不误伤普通大站', () {
    expect(isAdultSourceFields(name: '禁漫(JM)', group: '', url: 'https://www.cdnutc.club'), isTrue);
    expect(isAdultSourceFields(name: '海棠文学', group: '', url: 'https://www.haitangbook.com'), isTrue);
    expect(isAdultSourceFields(name: 'PO18', group: '', url: 'https://po18.example'), isTrue);
    expect(isAdultSourceFields(name: '普通站点', group: '', url: 'https://po18.example'), isTrue);
    expect(isAdultSourceFields(name: '正常源', group: '🔞 专区', url: 'https://x.example'), isTrue);
    for (final n in ['番茄免费小说', '七猫免费小说', '人人书库', '起点中文网', '晋江文学城', '笔趣阁']) {
      expect(isAdultSourceFields(name: n, group: '', url: 'https://www.example.com'), isFalse, reason: n);
    }
  });

  test('SourceRepo 默认隐藏成人源，开关后才进入可见列表与搜索池', () async {
    final repo = SourceRepo();
    final normal = BookSource(
      name: '番茄免费小说',
      url: 'https://fanqie.example',
      searchUrl: 'https://fanqie.example/search?q={{key}}',
    );
    final adult = BookSource(
      name: '禁漫测试源',
      url: 'https://18comic.example',
      searchUrl: 'https://18comic.example/search?q={{key}}',
    );
    expect(adult.isAdult, isTrue);
    expect(normal.isAdult, isFalse);
    repo.registerBuiltin(normal);
    repo.registerBuiltin(adult);
    expect(repo.adultUnlocked, isFalse);
    expect(repo.hiddenAdultCount, 1);
    expect(repo.visibleAll.map((s) => s.url), ['https://fanqie.example']);
    expect(repo.enabled.map((s) => s.url), ['https://fanqie.example']);
    expect(repo.byKind(MediaKind.novel).map((s) => s.url), ['https://fanqie.example']);
    expect(repo.enabledOf(MediaKind.novel).map((s) => s.url), ['https://fanqie.example']);
    expect(repo.all.length, 2);

    await repo.setAdultUnlocked(true);
    expect(repo.adultUnlocked, isTrue);
    expect(repo.hiddenAdultCount, 0);
    expect(repo.visibleAll.length, 2);
    expect(repo.enabled.map((s) => s.url), containsAll(['https://fanqie.example', 'https://18comic.example']));
    expect(repo.byKind(MediaKind.novel).length, 2);

    await repo.setAdultUnlocked(false);
    expect(repo.visibleAll.map((s) => s.url), ['https://fanqie.example']);
    expect(repo.enabledOf(MediaKind.novel).map((s) => s.url), ['https://fanqie.example']);
  });

  test('成人门禁补漏：夜书院 / 欲望社 / PO文阁 / 禁嫚等命中且不误伤', () {
    for (final c in [
      ('禁嫚🎃', 'https://www.060209.com'),
      ('夜书文苑', 'https://www.yeshuyuan.com'),
      ('露露书屋', 'https://www.lulushuwu.com'),
      ('啦啦书屋', 'https://www.lalashuwu.com'),
      ('欲望社🎃#4', 'https://m.yuwangshe.one'),
      ('男友书屋', 'https://www.nanyou15.com'),
      ('📚 基友书屋', 'https://www.gaysay.com'),
      ('🍊 情人游戏', 'https://m.qingrenyouxi.com'),
      ('挥笔书屋', 'https://m.hbpas.org'),
    ]) {
      expect(isAdultSourceFields(name: c.$1, group: '', url: c.$2), isTrue, reason: c.$1);
    }
    expect(isAdultSourceFields(name: '夜天连看', group: '', url: 'http://www.yetianlian.cc'), isFalse);
  });

  test('SourceRepo.adultNovelSources 只在成人开关开启后返回成人文本源', () async {
    final repo = SourceRepo();
    final adult = BookSource(
      name: '夜书院',
      url: 'https://www.yeshuyuan.com',
      searchUrl: 'https://www.yeshuyuan.com/search?q={{key}}',
    );
    repo.registerBuiltin(adult);
    expect(repo.adultNovelSources, isEmpty);
    await repo.setAdultUnlocked(true);
    expect(repo.adultNovelSources.map((s) => s.url), ['https://www.yeshuyuan.com']);
    await repo.setAdultUnlocked(false);
    expect(repo.adultNovelSources, isEmpty);
  });
}
