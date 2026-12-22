import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/bridge/shelf_match.dart';

ShelfCand _c(
  String id,
  String name, {
  String author = '',
  String source = '',
}) => ShelfCand(id: id, name: name, author: author, source: source);

/// 书架里 3 本同名的《斗破苍穹》，来自不同来源、不同作者。
final _dup = [
  _c('id-origin', '斗破苍穹', author: '天蚕土豆', source: '起点'),
  _c('id-fanqie', '斗破苍穹', author: '天蚕土豆', source: '番茄'),
  _c('id-other', '斗破苍穹', author: '另一个人', source: '七猫'),
];

void main() {
  group('pickShelfItem 判据', () {
    test('唯一同名 + 只给 title → One', () {
      final pick = pickShelfItem([
        _c('id-1', '诡秘之主', author: '爱潜水的乌贼'),
      ], title: '诡秘之主');
      expect(pick, isA<ShelfPickOne>());
      expect((pick as ShelfPickOne).id, 'id-1');
    });

    test('3 本同名 + 只给 title → Ambiguous（不许取 first）', () {
      final pick = pickShelfItem(_dup, title: '斗破苍穹');
      expect(pick, isA<ShelfPickAmbiguous>());
      final amb = pick as ShelfPickAmbiguous;
      expect(amb.total, 3);
      expect(amb.candidates.length, 3);
    });

    test('3 本同名 + 给 book_id → One（精确命中那本）', () {
      final pick = pickShelfItem(_dup, bookId: 'id-fanqie', title: '斗破苍穹');
      expect(pick, isA<ShelfPickOne>());
      expect((pick as ShelfPickOne).id, 'id-fanqie');
    });

    test('3 本同名 + book_id 不存在 → None，且不 fallback 到 title', () {
      final pick = pickShelfItem(_dup, bookId: 'id-nope', title: '斗破苍穹');
      expect(pick, isA<ShelfPickNone>());
      expect((pick as ShelfPickNone).missingId, 'id-nope');
    });

    test('3 本同名 + title+author（author 能区分）→ One', () {
      final pick = pickShelfItem(_dup, title: '斗破苍穹', author: '另一个人');
      expect(pick, isA<ShelfPickOne>());
      expect((pick as ShelfPickOne).id, 'id-other');
    });

    test('3 本同名 + title+author 无法区分 → Ambiguous', () {
      final pick = pickShelfItem(_dup, title: '斗破苍穹', author: '天蚕土豆');
      expect(pick, isA<ShelfPickAmbiguous>());
      // 只留筛后的两本，不该混进第三个作者
      expect((pick as ShelfPickAmbiguous).total, 2);
    });

    test('3 本同名 + 只给 title+source（source 能区分）→ One', () {
      final pick = pickShelfItem(_dup, title: '斗破苍穹', source: '番茄');
      expect(pick, isA<ShelfPickOne>());
      expect((pick as ShelfPickOne).id, 'id-fanqie');
    });

    test('3 本同名 + source 也对不上 → 仍 Ambiguous，不猜', () {
      final pick = pickShelfItem(_dup, title: '斗破苍穹', source: '不存在');
      expect(pick, isA<ShelfPickAmbiguous>());
      expect((pick as ShelfPickAmbiguous).total, 3);
    });

    test('contains 唯一命中 → One', () {
      final pick = pickShelfItem([
        _c('id-1', '斗破苍穹之帝王之路'),
        _c('id-2', '诡秘之主'),
      ], title: '斗破');
      expect(pick, isA<ShelfPickOne>());
      expect((pick as ShelfPickOne).id, 'id-1');
    });

    test('contains 命中多本 → Ambiguous', () {
      final pick = pickShelfItem([
        _c('id-1', '斗破苍穹'),
        _c('id-2', '斗破苍穹前传'),
      ], title: '斗破');
      expect(pick, isA<ShelfPickAmbiguous>());
      expect((pick as ShelfPickAmbiguous).total, 2);
    });

    test('精确命中优先于 contains（精确唯一时不该被模糊带偏）', () {
      final pick = pickShelfItem([
        _c('id-1', '斗破苍穹前传'),
        _c('id-2', '斗破苍穹'),
      ], title: '斗破苍穹');
      expect(pick, isA<ShelfPickOne>());
      expect((pick as ShelfPickOne).id, 'id-2');
    });

    test('全无 → None', () {
      final pick = pickShelfItem(_dup, title: '不存在的书');
      expect(pick, isA<ShelfPickNone>());
    });

    test('什么都不给 → None', () {
      expect(pickShelfItem(_dup), isA<ShelfPickNone>());
      expect(pickShelfItem(const []), isA<ShelfPickNone>());
    });

    test('候选上限 5 条，但 total 报真实总数', () {
      final many = [for (var i = 0; i < 8; i++) _c('id-$i', '同名书')];
      final pick = pickShelfItem(many, title: '同名书');
      expect(pick, isA<ShelfPickAmbiguous>());
      expect((pick as ShelfPickAmbiguous).candidates.length, 5);
      expect(pick.total, 8);
    });
  });
}
