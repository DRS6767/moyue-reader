import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';

/// 划线想法：老数据（没有 note 字段）必须照样读出来，新写法的 note 要能存能读。
void main() {
  test('UnderlineMark keeps note across JSON and copyWith', () {
    const m = UnderlineMark(
      bookId: 'b1',
      bookName: '书',
      chapterIndex: 2,
      chapterName: '第三章',
      lineIndex: 7,
      text: '一段原文',
      createdAt: 123,
    );
    expect(m.note, '');
    expect(m.id, 'b1|2|7');

    final noted = m.copyWith(note: '这里写得好');
    expect(noted.note, '这里写得好');
    expect(noted.text, m.text);
    expect(noted.lineIndex, 7);
    expect(noted.createdAt, 123);

    final back = UnderlineMark.fromJson(noted.toJson());
    expect(back.note, '这里写得好');
    expect(back.id, noted.id);

    // 老版本落盘的 JSON 没有 note
    final old = Map<String, dynamic>.from(noted.toJson())..remove('note');
    expect(UnderlineMark.fromJson(old).note, '');
  });
}
