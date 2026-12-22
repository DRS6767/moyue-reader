/// AI 找到书就白屏的回归测试（v1.26.2）。
///
/// 根因：`search_books` 工具把来源（LitHit）的 `size` 原样传出——它是
/// **人类可读字符串**（如「1 MB」「未知」），但书卡模型 `BookHitView`
/// 用 `(j['size'] as num?)?.toInt()` 强转，遇到字符串直接抛 TypeError，
/// 整条消息列表 `_renderMessages` 崩掉 → 整页白屏。
///
/// 这组测试钉住：size 无论字符串 / 数字 / 缺失，都不能抛，且都有人读文本。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/ui/widgets/assistant_widgets.dart';

void main() {
  group('BookHitView.size 容错（白屏回归）', () {
    Map<String, dynamic> base() => {
      'key': 'libgen:abc',
      'title': '三体',
      'author': '刘慈欣',
      'ext': 'epub',
      'source': 'libgen',
      'year': '2008',
      'language': 'zh',
    };

    test('size 是字符串（LitHit 原样）→ 不抛，直接展示', () {
      final v = BookHitView.fromJson({...base(), 'size': '1 MB'});
      expect(v, isNotNull);
      expect(v!.size, '1 MB');
      expect(v.sizeText, '1 MB');
      expect(v.meta.contains('1 MB'), isTrue);
    });

    test('size 是数字（字节数）→ 换算成人读文本', () {
      final v = BookHitView.fromJson({...base(), 'size': 2097152}); // 2MB
      expect(v!.size, '2.0 MB');
      final kb = BookHitView.fromJson({...base(), 'size': 2048}); // 2KB
      expect(kb!.size, '2 KB');
    });

    test('size 缺失 / 空 → 「大小未知」，绝不抛', () {
      expect(BookHitView.fromJson(base())!.size, '大小未知');
      expect(
        BookHitView.fromJson({...base(), 'size': ''})!.size,
        '大小未知',
      );
      expect(
        BookHitView.fromJson({...base(), 'size': null})!.size,
        '大小未知',
      );
    });

    test('size 是异常类型（bool / list）也不崩', () {
      expect(BookHitView.fromJson({...base(), 'size': true})!.size, isNotEmpty);
      expect(
        BookHitView.fromJson({...base(), 'size': <int>[1, 2]})!.size,
        isNotEmpty,
      );
    });

    test('key/title 缺失 → 返回 null（该条跳过，不渲染）', () {
      expect(BookHitView.fromJson({'title': '无 key'}), isNull);
      expect(BookHitView.fromJson({'key': 'x'}), isNull);
      expect(BookHitView.fromJson({'key': 'x', 'title': ''}), isNull);
    });
  });
}
