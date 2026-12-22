/// 抓取侧「6 卷 700 章 → 交给入库前 TXT 里到底有多少章」的离线审计单测。
///
/// 对应 bug：「AI 明明扒取了 700 多章、一共 6 卷，但入库的只有第一卷的内容」。
/// 这里不联网，只用纯函数复现真实形态，证明三件事：
///   1. 分卷展开后**交给拼 TXT 的章节表**是完整的（不是 120 章）；
///   2. 调用点旧判据 `merged.length > before` + `clear()..addAll(merged)`
///      在「所有卷页都 403」时会把目录**清空**（真 bug，已改成
///      [adoptVolumeExpansion]）；
///   3. 替换之后去重集 `seen` 不同步，会让分页页把卷页章节**再收一遍**
///      （720 章变 840 章）。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/assistant/search/toc_reader.dart';
import 'package:moyue_reader/assistant/tools/scrape_tools.dart';
import 'package:moyue_reader/assistant/tools/volume_expand.dart';

TocEntry _e(String title, String url) => TocEntry(title: title, url: url);

const _volumeNames = [
  '第一卷 龙城',
  '第二卷 雪原',
  '第三卷 归途',
  '第四卷 天狼',
  '第五卷 星海',
  '第六卷 终章',
];

String _volUrl(int i) => 'https://x.test/v$i/';

/// 目录页 HTML：只渲染了第一卷的 [n] 章，其余 5 卷下面是空的（滚动加载）。
List<TocEntry> _realShape({int chaptersInFirstVolume = 120}) => [
  _e(_volumeNames[0], _volUrl(1)),
  for (var i = 1; i <= chaptersInFirstVolume; i++)
    _e('第 $i 章', 'https://x.test/v1/$i.html'),
  for (var v = 2; v <= 6; v++) _e(_volumeNames[v - 1], _volUrl(v)),
];

/// 模拟「卷页抓到 120 章」：第 v 卷给 [from]..[from+119]。
List<TocEntry> _volChapters(int v, int from, {int count = 120}) => [
  for (var i = 0; i < count; i++)
    _e('第 ${from + i} 章', 'https://x.test/v$v/${from + i}.html'),
];

Map<String, List<TocEntry>> _allVolumes() => {
  for (var v = 1; v <= 6; v++)
    _volUrl(v): v == 1
        // 第一卷的卷页与目录页现成章节是同一批 URL —— 必须去重、不能变 840。
        ? _volChapters(1, 1)
        : _volChapters(v, (v - 1) * 120 + 1),
};

void main() {
  group('第 1 步 · 抓取侧到 TXT 为止是否完整', () {
    test('6 卷 720 章的真实形态：认作分卷目录、6 卷全展开', () {
      final entries = _realShape();
      final plan = planVolumeExpansion(entries);
      expect(plan.isVolumeToc, isTrue);
      expect(plan.totalVolumes, 6);
      expect(plan.volumesToExpand.length, 6);
      expect(plan.truncated, isFalse);
      // 判据应是「部分卷下面没章节」，不是旧的比例判据（6*2=12 < 126）。
      expect(plan.reason, contains('只渲染了 1/6 卷'));
    });

    test('每卷卷页各 120 章 → 合并结果 == 720 章（不是 120）', () {
      final entries = _realShape();
      final plan = planVolumeExpansion(entries);
      final merged = mergeVolumeExpansion(entries, plan, _allVolumes());
      expect(merged.length, 720);
      expect(merged.first.title, '第 1 章');
      expect(merged.last.title, '第 720 章');
      expect(merged.any((e) => isVolumeTitle(e.title)), isFalse);
      expect(merged.map((e) => e.url).toSet().length, 720); // 无重复
    });

    test('只有第一卷卷页能抓、其余 5 卷 403 → 不丢原有 120 章，并数得出 5 卷失败', () {
      final entries = _realShape();
      final seen = {for (final e in entries) e.url};
      final plan = planVolumeExpansion(entries);
      final onlyFirst = {_volUrl(1): _volChapters(1, 1)};
      final failedVolumes =
          plan.volumesToExpand.where((v) => !onlyFirst.containsKey(v.url)).length;
      expect(failedVolumes, 5);

      final adopted = adoptVolumeExpansion(entries, seen, plan, onlyFirst);
      // 卷页只给回和目录页一样多的 120 章 → 没有「多出章节」→ 不替换、不清空。
      expect(adopted, isFalse);
      expect(entries.length, 126); // 6 个卷名 + 120 章仍在
      expect(entries.where((e) => !isVolumeTitle(e.title)).length, 120);
    });

    test('6 卷卷页全部失败 → 目录必须原样保留（旧的 clear() 会清空它）', () {
      final entries = _realShape();
      final plan = planVolumeExpansion(entries);
      final merged = mergeVolumeExpansion(entries, plan, const {});

      // 【旧判据复现】mergeVolumeExpansion 原样返回同一个表：
      expect(identical(merged, entries), isTrue);
      // 旧闸门比的是「不含卷名的章节数」=120，而 merged.length=126 恒大于它：
      final before = entries.where((e) => !isVolumeTitle(e.title)).length;
      expect(merged.length > before, isTrue); // 于是旧的 clear()+addAll(自己) 会清成空表
      // 逐字复现调用点旧代码（merged 与 entries 是同一个对象）：
      final victim = _realShape();
      final victimMerged = mergeVolumeExpansion(victim, plan, const {});
      expect(identical(victimMerged, victim), isTrue);
      victim
        ..clear()
        ..addAll(victimMerged);
      expect(victim, isEmpty); // ← 真 bug：一本书变成「没认出章节」

      // 【新判据】adoptVolumeExpansion 用 identical 判定，绝不替换：
      final seen = {for (final e in entries) e.url};
      expect(adoptVolumeExpansion(entries, seen, plan, const {}), isFalse);
      expect(entries.length, 126);
      expect(entries.where((e) => !isVolumeTitle(e.title)).length, 120);
    });

    test('替换之后 seen 必须同步，否则分页页会把卷页章节再收一遍（720→840）', () {
      final entries = _realShape();
      final plan = planVolumeExpansion(entries);
      final seen = {for (final e in entries) e.url};
      expect(adoptVolumeExpansion(entries, seen, plan, _allVolumes()), isTrue);
      expect(entries.length, 720);
      expect(seen.length, 720); // 去重集与章节表一致

      // 模拟随后 findTocPages 抓到的分页页：同一批 URL + 一条真新章。
      final batch = [
        for (final e in _allVolumes().values.expand((x) => x)) e,
        _e('第 721 章', 'https://x.test/v7/721.html'),
      ];
      var added = 0;
      for (final e in batch) {
        if (seen.add(e.url)) added++;
      }
      expect(added, 1); // 只有那条真新章进得来，重复卷页章节全部被挡掉
    });

    test('卷名与章名混排（第五卷 207~院长的亲笔信）不会被 isVolumeTitle 吞掉', () {
      const mixed = '第五卷 207~院长的亲笔信';
      expect(isVolumeTitle(mixed), isFalse);
      expect(chapterOrdinal(mixed), 207); // 取卷内序号，不把「五」当章号

      final entries = [
        ..._realShape(),
        _e(mixed, 'https://x.test/v5/207.html'),
      ];
      final plan = planVolumeExpansion(entries);
      // 它不算第 7 卷，只是第 121 章（不会被当卷页去展开）。
      expect(plan.totalVolumes, 6);
      expect(entries.where((e) => !isVolumeTitle(e.title)).length, 121);
    });
  });

  group('第 4 步 · audit_book_chapters 的三种结论文案', () {
    test('完全吻合', () {
      final msg = auditChapterMessage(
        const ChapterAudit(
          sidecarCount: 720,
          shelfCount: 720,
          sidecarFirst: '第 1 章',
          sidecarLast: '第 720 章',
          shelfFirst: '第 1 章',
          shelfLast: '第 720 章',
          sidecarTitle: '打更人',
        ),
      );
      expect(msg, contains('书架 720 章与抓取目录一致'));
      expect(msg, contains('第一章/最后一章都对得上'));
    });

    test('书架少了 → 明说差多少章 + 首末章是否一致 + 两条修法', () {
      final msg = auditChapterMessage(
        const ChapterAudit(
          sidecarCount: 720,
          shelfCount: 120,
          sidecarFirst: '第 1 章',
          sidecarLast: '第 720 章',
          shelfFirst: '第 1 章',
          shelfLast: '第 120 章',
          sidecarTitle: '打更人',
        ),
      );
      expect(msg, contains('书架只有 120 章'));
      expect(msg, contains('少了 600 章'));
      expect(msg, contains('第一章一致=true，末章一致=false'));
      expect(msg, contains('scrape_book'));
    });

    test('书架多了 / 章名对不上 → 明说章节表被换过', () {
      final more = auditChapterMessage(
        const ChapterAudit(
          sidecarCount: 700,
          shelfCount: 760,
          sidecarTitle: '打更人',
          sidecarFirst: '第 1 章',
          shelfFirst: '第 1 章',
        ),
      );
      expect(more, contains('章节表被换过'));

      final sameCount = auditChapterMessage(
        const ChapterAudit(
          sidecarCount: 720,
          shelfCount: 720,
          sidecarFirst: '第 1 章 开端',
          sidecarLast: '第 720 章 终',
          shelfFirst: '序章',
          shelfLast: '正文完',
          sidecarTitle: '打更人',
        ),
      );
      expect(sameCount, contains('章名对不上'));
      expect(sameCount, contains('不是这次抓的那份目录'));
    });

    test('找不到 sidecar → 如实说没抓取记录，并退回只报书架章数', () {
      final msg = auditChapterMessage(
        const ChapterAudit(
          sidecarCount: 0,
          shelfCount: 88,
          sidecarTitle: '打更人',
        ),
      );
      expect(msg, contains('没有《打更人》的抓取记录'));
      expect(msg, contains('书架上这本现在有 88 章'));
    });
  });

  group('第 3 步 · 实站形态（readnovel.com）把章名写成「第X卷 第Y章」', () {
    // 实测：凡人修仙传目录 2714 条链接里 2253 条长这样，一条真卷名链接都没有。
    // 关键形态：**章号远大于卷号**（第三卷从「第一百九十三章」起，全书连续编号）。
    List<TocEntry> realSite({int n = 2253}) => [
      for (var i = 0; i < n; i++)
        _e(
          '第${1 + i ~/ 250}卷 第${193 + i}章 标题${193 + i}',
          'https://www.readnovel.com/chapter/1/${193 + i}',
        ),
    ];

    test('卷内章号混排的标题不被判成卷名，也不会被当成「纯卷名目录」整本展开', () {
      expect(isVolumeTitle('第三卷 第一百九十三章 敌友之分（求月票了）'), isFalse);
      expect(chapterOrdinal('第三卷 第一百九十三章 敌友之分（求月票了）'), 193);
      // 真卷名与「卷号 ≥ 章号」的旧判定维持不变。
      expect(isVolumeTitle('第一卷 七玄门风云'), isTrue);
      expect(isVolumeTitle('第三卷 第三章 相遇'), isTrue);

      final entries = realSite();
      final plan = planVolumeExpansion(entries);
      // 旧判据把 2253 条全当卷 → isVolumeToc=true → 专抓 200 个「卷页」（其实是
      // 正文页）→ 把「上一章/下一章」当目录收回来 → 整本目录作废。
      expect(plan.isVolumeToc, isFalse);
      expect(plan.totalVolumes, 0);
      expect(entries.where((e) => !isVolumeTitle(e.title)).length, 2253);
    });

    test('章序号取卷内章号，不取卷号', () {
      final ords = [
        for (var i = 1; i <= 5; i++) chapterOrdinal('第三卷 第$i章 x'),
      ];
      expect(ords, [1, 2, 3, 4, 5]); // 不是 [3,3,3,3,3]
    });

    test('实站真跑：2253 条混排章名一条都不被判成卷，序号 193..2445 连续', () {
      final entries = realSite();
      expect(entries.where((e) => isVolumeTitle(e.title)).length, 0);
      final ords = [for (final e in entries) chapterOrdinal(e.title)!];
      expect(ords.first, 193);
      expect(ords.last, 193 + 2252);
      // 连续、单调递增 —— normalizeTocOrder 不会把正序翻成倒序。
      for (var i = 1; i < ords.length; i++) {
        expect(ords[i], ords[i - 1] + 1);
      }
    });
  });
}