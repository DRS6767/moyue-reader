/// 封面候选「按序号选」的纯逻辑测试。
///
/// 用户口径是「让 AI 去内置书源搜，给用户选择用第几个，就用那个」——序号是
/// 界面和模型之间唯一的约定，所以这里钉死三件事：序列化带 `n`、反序列化能
/// 读回、越界能识别（返回 null 由调用方报「只有 N 张」）。不联网。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/cover_tools.dart';
import 'package:moyue_reader/assistant/ui/widgets/assistant_widgets.dart';

CoverCandidate _c(String url, int index) =>
    CoverCandidate(url: url, source: '书源$index', index: index);

void main() {
  group('CoverCandidate.toJson', () {
    test('带 n 字段，且序号从 1 开始', () {
      final first = _c('https://a.example/1.jpg', 1);
      final third = _c('https://b.example/3.jpg', 3);
      expect(first.toJson()['n'], 1);
      expect(third.toJson()['n'], 3);
      expect(third.toJson()['url'], 'https://b.example/3.jpg');
      expect(third.toJson()['source'], '书源3');
    });

    test('referer 为空时不写，非空时原样带出', () {
      expect(_c('https://a.example/1.jpg', 1).toJson().containsKey('referer'),
          isFalse);
      const withRef = CoverCandidate(
        url: 'https://a.example/1.jpg',
        source: '原站 · a.example',
        referer: 'https://a.example/',
        index: 2,
      );
      expect(withRef.toJson()['referer'], 'https://a.example/');
      expect(withRef.toJson()['n'], 2);
    });
  });

  group('CoverOptionView.fromJson', () {
    test('能把 n 读回 index', () {
      final v = CoverOptionView.fromJson({
        'url': 'https://a.example/1.jpg',
        'source': '书源A',
        'n': 3,
      });
      expect(v, isNotNull);
      expect(v!.url, 'https://a.example/1.jpg');
      expect(v.source, '书源A');
      expect(v.index, 3);
    });

    test('旧数据没有 n 时 index 为 0（界面退回按位置 +1 显示）', () {
      final v = CoverOptionView.fromJson({'url': 'https://a.example/1.jpg'});
      expect(v, isNotNull);
      expect(v!.index, 0);
    });

    test('没有 url 直接丢弃', () {
      expect(CoverOptionView.fromJson({'n': 2}), isNull);
    });
  });

  group('CoverTools.pickByIndex', () {
    final list = [_c('https://a.example/1.jpg', 1), _c('https://a.example/2.jpg', 2)];

    test('1 就是第 0 项（用户数的是从 1 开始）', () {
      expect(CoverTools.pickByIndex(list, 1)?.url, 'https://a.example/1.jpg');
      expect(CoverTools.pickByIndex(list, 2)?.url, 'https://a.example/2.jpg');
    });

    test('越界返回 null', () {
      expect(CoverTools.pickByIndex(list, 0), isNull);
      expect(CoverTools.pickByIndex(list, 3), isNull);
      expect(CoverTools.pickByIndex(const [], 1), isNull);
    });
  });

  test('lastProposed 对没找过的书返回空表（不抛）', () {
    expect(CoverTools.lastProposed('不存在的书id'), isEmpty);
  });
}
