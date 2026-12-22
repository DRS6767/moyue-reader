/// 书源排池顺序测试：用户要的是「排序，优先那些网站」。
///
/// 事故形态（本轮之前真实存在）：搜索池只按「官方源权重 + 历史健康分」排。
/// 从没搜过的源健康分是 0，跟「刚失败一次」的源混在一起；而一个 141ms 就能
/// 返回搜索页、规则齐全的活站，和一个连 DNS 都解析不出来的死站，在池子里
/// 并列同一档 —— 20 秒预算先花在谁身上全凭资产里的书写顺序。
///
/// 这组用例把 [SourceRepo.poolWeightOf] 的档位钉死：任何时候改动它，
/// 只要「已探活的快站必须压过没探过的源、更必须压过 4xx/连不上的源」这条
/// 不成立，测试立刻红。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/source_repo.dart';

int _w(
  String url, {
  int health = 0,
  required int rank,
  int ms = 0,
}) => SourceRepo.poolWeightOf(
  url,
  healthScore: health,
  rank: rank,
  probeMs: ms,
);

const _plain = 'https://example.com';

void main() {
  group('实测等级决定先后', () {
    test('rank 0（2xx + 规则齐全 + 141ms）压过 rank 1（页面偏瘦）', () {
      final fast = _w(_plain, rank: 0, ms: 141);
      final thin = _w(_plain, rank: 1, ms: 141);
      expect(fast, greaterThan(thin));
    });

    test('rank 1 压过没探过的源（不猜，但已验证的优先）', () {
      expect(
        _w(_plain, rank: 1),
        greaterThan(_w(_plain, rank: SourceRepo.kRankUnknown)),
      );
    });

    test('没探过的源压过 4xx（站死 / 要登录）', () {
      expect(
        _w(_plain, rank: SourceRepo.kRankUnknown),
        greaterThan(_w(_plain, rank: 3)),
      );
    });

    test('4xx 压过连不上（至少它还在，只是拒绝了我们）', () {
      expect(_w(_plain, rank: 3), greaterThan(_w(_plain, rank: 4)));
    });

    test('rank 差一档的差距，比健康分满分与最低分的差距还大', () {
      // 健康分 -40 ~ +36，折成 0~760；一档 rank 是 10000。
      // 若这条不成立，「常年失败的慢源」会盖过「刚探活的站」。
      final deadButHealthy = _w(_plain, health: 36, rank: 3);
      final aliveButUntested = _w(_plain, health: -40, rank: 0);
      expect(aliveButUntested, greaterThan(deadButHealthy));
    });
  });

  group('官方源永远是第一位', () {
    test('番茄即使 rank 4（暂时连不上）也压过 rank 0 的第三方站', () {
      final fanqie = _w(SourceRepo.fanqieSourceUrl, rank: 4);
      final third = _w(_plain, rank: 0, ms: 141);
      expect(fanqie, greaterThan(third));
    });
  });

  group('同等级比速度', () {
    test('141ms 的源压过 3.2s 的源', () {
      final fast = _w(_plain, rank: 0, ms: 141);
      final slow = _w(_plain, rank: 0, ms: 3200);
      expect(fast, greaterThan(slow));
    });

    test('没有实测毫秒数时给中间值，不当作「0ms 最快」', () {
      final noProbe = _w(_plain, rank: 0);
      final fast = _w(_plain, rank: 0, ms: 141);
      final slow = _w(_plain, rank: 0, ms: 3200);
      expect(fast, greaterThan(noProbe));
      expect(noProbe, greaterThan(slow));
    });
  });

  group('分级资产', () {
    test('探过的源等级落在 0~4，没探过的一律 kRankUnknown', () {
      final repo = SourceRepo();
      // 资产没加载时（纯单元测试环境）全部是 unknown —— 这是降级路径，
      // 不能因此 crash 或返回负数。
      expect(repo.rankOf('https://never.probed.example'), SourceRepo.kRankUnknown);
      expect(repo.probeMsOf('https://never.probed.example'), 0);
    });

    test('kRankUnknown 夹在 1 与 3 之间（不是 0，也不是 4）', () {
      expect(SourceRepo.kRankUnknown, greaterThan(1));
      expect(SourceRepo.kRankUnknown, lessThan(3));
    });
  });
}