import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/offline.dart';

/// 「重试失败章节」用到的失败章筛选逻辑。
///
/// 下载会把单章失败收集进 `OfflineProgress.failedIndexes`，界面据此给出
/// 「重试失败章节（N 章）」。但用户可能在别处补过、或上一次重试已经成功 ——
/// 这些章不该再算进「还需重试」。这个纯函数把「已缓存」的剔掉，保证界面与
/// 数据层用的是同一把尺子。
void main() {
  group('pendingFailedIndexes', () {
    test('剔除已缓存的失败章，只留下真正还缺的', () {
      final out = pendingFailedIndexes(
        failed: [3, 10, 25],
        cached: {10},
      );
      expect(out, [3, 25]);
    });

    test('全部失败章都已补上时返回空（按钮应消失）', () {
      expect(
        pendingFailedIndexes(failed: [1, 2, 3], cached: {1, 2, 3}),
        isEmpty,
      );
    });

    test('去重并升序排列', () {
      final out = pendingFailedIndexes(
        failed: [7, 2, 7, 5, 2, 9],
        cached: const {},
      );
      expect(out, [2, 5, 7, 9]);
    });

    test('没有失败章时返回空', () {
      expect(pendingFailedIndexes(failed: const [], cached: {1, 2}), isEmpty);
    });

    test('已缓存集合里有无关章号不影响结果', () {
      final out = pendingFailedIndexes(
        failed: [4, 8],
        cached: {0, 1, 100, 200},
      );
      expect(out, [4, 8]);
    });
  });
}
