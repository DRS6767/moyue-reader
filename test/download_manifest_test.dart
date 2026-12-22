import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/download_manifest.dart';

/// 这份清单是附属记录：坏了顶多把「手动下载」认成「顺手缓存」，绝不能
/// 让整张下载清单打不开。所以坏输入的行为要逐条钉住。
void main() {
  group('解析', () {
    test('正常格式', () {
      expect(parseDownloadManifest('{"v":1,"i":[1,2,9]}'), {1, 2, 9});
    });

    test('早期裸数组也认', () {
      expect(parseDownloadManifest('[3,7]'), {3, 7});
    });

    test('空与空白', () {
      expect(parseDownloadManifest(null), isEmpty);
      expect(parseDownloadManifest(''), isEmpty);
      expect(parseDownloadManifest('   '), isEmpty);
    });

    test('坏 JSON / 非预期结构 / 非数字项都不抛', () {
      expect(parseDownloadManifest('{oops'), isEmpty);
      expect(parseDownloadManifest('"字符串"'), isEmpty);
      expect(parseDownloadManifest('42'), isEmpty);
      expect(parseDownloadManifest('{"v":1,"i":["a",null,5]}'), {5});
    });

    test('负数丢掉（页号不会是负的）', () {
      expect(parseDownloadManifest('{"i":[-1,0,4]}'), {0, 4});
    });
  });

  group('编码', () {
    test('排序后写盘，同集合重复写结果稳定', () {
      expect(encodeDownloadManifest({9, 1, 2}), '{"v":1,"i":[1,2,9]}');
      expect(
        encodeDownloadManifest({2, 9, 1}),
        encodeDownloadManifest({1, 2, 9}),
      );
    });

    test('空集合写出来能读回空集合', () {
      expect(parseDownloadManifest(encodeDownloadManifest({})), isEmpty);
    });

    test('往返不丢项', () {
      final s = {0, 1, 17, 4096};
      expect(parseDownloadManifest(encodeDownloadManifest(s)), s);
    });
  });
}
