import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/offline.dart';

/// 下载进度的通知节流。
///
/// 缓存音频时每合成一句就报一次进度，一本七百章的书能有上万次回调。
/// 每次 `notifyListeners()` 都会把下载浮层整块重建 —— 不节流的话，
/// 「后台在缓存音频」就等于「界面每秒重排上百次」。
/// 但阶段切换 / 完成 / 出错必须立刻发，否则界面会停在旧阶段上等心跳。
void main() {
  final t0 = DateTime(2026, 11, 30, 12);

  test('第一次一定发', () {
    expect(
      shouldNotifyProgress(
        now: t0,
        lastAt: null,
        phase: '下载正文',
        lastPhase: null,
        urgent: false,
      ),
      isTrue,
    );
  });

  test('同一阶段内 100ms 里的细粒度进度被合并', () {
    expect(
      shouldNotifyProgress(
        now: t0.add(const Duration(milliseconds: 30)),
        lastAt: t0,
        phase: '缓存音频',
        lastPhase: '缓存音频',
        urgent: false,
      ),
      isFalse,
    );
    expect(
      shouldNotifyProgress(
        now: t0.add(const Duration(milliseconds: 99)),
        lastAt: t0,
        phase: '缓存音频',
        lastPhase: '缓存音频',
        urgent: false,
      ),
      isFalse,
    );
  });

  test('过了 100ms 就放行', () {
    expect(
      shouldNotifyProgress(
        now: t0.add(const Duration(milliseconds: 100)),
        lastAt: t0,
        phase: '缓存音频',
        lastPhase: '缓存音频',
        urgent: false,
      ),
      isTrue,
    );
  });

  test('阶段变了立刻发（哪怕只过了 1ms）', () {
    expect(
      shouldNotifyProgress(
        now: t0.add(const Duration(milliseconds: 1)),
        lastAt: t0,
        phase: '导出 TXT',
        lastPhase: '下载正文',
        urgent: false,
      ),
      isTrue,
    );
  });

  test('完成 / 出错是紧急通知，不受节流影响', () {
    for (final urgent in [true]) {
      expect(
        shouldNotifyProgress(
          now: t0.add(const Duration(milliseconds: 1)),
          lastAt: t0,
          phase: '下载正文',
          lastPhase: '下载正文',
          urgent: urgent,
        ),
        isTrue,
      );
    }
  });
}
