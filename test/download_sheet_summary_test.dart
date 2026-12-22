import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/offline.dart';
import 'package:moyue_reader/ui/download_sheet.dart';

OfflineProgress _progress({
  required String phase,
  String? error,
  int skipped = 0,
}) => OfflineProgress(
  title: '测试书',
  chapter: 3,
  chapters: 5,
  doneInChapter: 0,
  totalInChapter: 0,
  phase: phase,
  finished: true,
  error: error,
  skipped: skipped,
);

void main() {
  group('下载完成态文案', () {
    test('成功时按实际缓存目标数显示', () {
      final text = downloadCompletionMessage(
        progress: _progress(phase: '完成'),
        targetTotal: 5,
        cachedTargets: 5,
      );
      expect(text, '已下载 5/5 章');
      expect(downloadProgressFailed(_progress(phase: '完成')), isFalse);
    });

    test('部分章节失败时明确显示未完成数量', () {
      final text = downloadCompletionMessage(
        progress: _progress(phase: '完成', skipped: 2),
        targetTotal: 5,
        cachedTargets: 3,
      );
      expect(text, '已下载 3/5 章，2 章未完成');
    });

    test('取消不把未轮到的章节虚报成已缓存', () {
      final cancelled = _progress(phase: '已取消', skipped: 1);
      final text = downloadCompletionMessage(
        progress: cancelled,
        targetTotal: 5,
        cachedTargets: 2,
      );
      expect(text, '已取消下载，当前已下载 2/5 章');
      expect(text, isNot(contains('4 章')));
      expect(downloadProgressCancelled(cancelled), isTrue);
    });

    test('通用任务失败不会被显示成缓存成功', () {
      final failed = _progress(phase: '失败', error: '磁盘写满了');
      expect(downloadProgressFailed(failed), isTrue);
      expect(
        downloadCompletionMessage(
          progress: failed,
          targetTotal: 5,
          cachedTargets: 1,
        ),
        '下载失败：磁盘写满了',
      );
    });

    test('需要登录保留明确的中断原因', () {
      final auth = _progress(phase: '需要登录', error: '章节需要购买');
      expect(downloadProgressFailed(auth), isFalse);
      expect(
        downloadCompletionMessage(
          progress: auth,
          targetTotal: 5,
          cachedTargets: 1,
        ),
        '下载中断：章节需要购买',
      );
    });

    test('没有目标章节时给出稳定兜底', () {
      expect(
        downloadCompletionMessage(
          progress: null,
          targetTotal: 0,
          cachedTargets: 0,
        ),
        '没有可下载的章节',
      );
    });
  });
}
