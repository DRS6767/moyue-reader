// 设置迁移测试：v2 起默认「系统语音 + 左右翻页」，老配置只迁一次。
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';

void main() {
  group('ReaderSettings 迁移', () {
    test('全新安装：默认系统语音、左右翻页', () {
      final s = ReaderSettings.fromJson({});
      expect(s.ttsSource, 'system');
      expect(s.pageMode, 1);
    });

    test('老配置（无 settingsVersion）：edge/滚动模式迁到新默认', () {
      final s = ReaderSettings.fromJson({
        'fontSize': 20,
        'pageMode': 0,
        'ttsSource': 'edge',
      });
      expect(s.fontSize, 20);
      expect(s.pageMode, 1);
      expect(s.ttsSource, 'system');
    });

    test('v2 配置里用户显式选的值原样保留', () {
      final s = ReaderSettings.fromJson({
        'settingsVersion': 2,
        'pageMode': 0,
        'ttsSource': 'edge',
      });
      expect(s.pageMode, 0);
      expect(s.ttsSource, 'edge');
    });

    test('序列化带上版本号，二次加载不再迁移', () {
      final first = ReaderSettings();
      final j = first.toJson();
      expect(j['settingsVersion'], ReaderSettings.currentVersion);

      final second = ReaderSettings.fromJson(j);
      expect(second.pageMode, first.pageMode);
      expect(second.ttsSource, first.ttsSource);
    });

    test('平板双页默认跟随设备（twoPage 为 null）', () {
      final s = ReaderSettings.fromJson({});
      expect(s.twoPage, isNull);
    });

    test('用户选过单页后，false 能原样存回来', () {
      final s = ReaderSettings(
        twoPage: false,
        advancedGlass: true,
        jsRulesEnabled: false,
      );
      final back = ReaderSettings.fromJson(s.toJson());
      expect(back.twoPage, isFalse);
      expect(back.advancedGlass, isTrue);
      expect(back.jsRulesEnabled, isFalse);
    });
  });
}
