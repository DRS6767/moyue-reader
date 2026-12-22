/// AI 助手 · 写作专家预设（旧 AI 写作模块迁入）回归。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/assistant.dart';

void main() {
  test('10 套写作提示词全部在，且 id 唯一', () {
    expect(kWritingPresets.length, 10);
    final ids = kWritingPresets.map((p) => p.id).toSet();
    expect(ids.length, 10);
    for (final id in [
      'character',
      'plot',
      'outline',
      'writer',
      'editor',
      'style',
      'continue',
      'synopsis',
      'analyze',
      'name',
    ]) {
      expect(ids, contains(id), reason: '旧 AI 写作的 $id 能力必须保留');
    }
  });

  test('每套预设都有完整 system 指令与示例问法', () {
    for (final p in kWritingPresets) {
      expect(p.name.isNotEmpty, isTrue);
      expect(p.desc.isNotEmpty, isTrue);
      expect(p.system.length, greaterThan(80));
      expect(p.hint.isNotEmpty, isTrue);
      expect(presetById(p.id), same(p));
    }
  });

  test('未知 id 返回 null', () {
    expect(presetById('nope'), isNull);
  });
}
