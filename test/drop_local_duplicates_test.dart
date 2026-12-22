import 'package:flutter_test/flutter_test.dart';

import '../lib/data/app_state.dart' show isLocalDuplicate;
import '../lib/data/models.dart';

/// 只测判据函数本身，不构造 `AppState`（那要真实目录 + 一大堆 init）。
///
/// 这里守的是「同名再导入别删错书」：只按书名判会把同名的另一本连正文目录
/// 一起删掉，而用户明明只是想再导入一本作者不同的同名书。
void main() {
  Book book(
    String name, {
    String author = '',
    String bookUrl = 'local://abc',
    String sourceUrl = 'local',
  }) => Book(
    name: name,
    author: author,
    bookUrl: bookUrl,
    sourceUrl: sourceUrl,
    sourceName: '本地导入',
    mediaType: MediaKind.novel,
    source: 'local',
  );

  test('1) local:// + 同名 + 没给 author → true（保持旧行为）', () {
    expect(
      isLocalDuplicate(book('诡秘之主', author: '爱潜水的乌贼'), '诡秘之主'),
      isTrue,
    );
  });

  test('2) local:// + 同名 + 给了同 author → true', () {
    expect(
      isLocalDuplicate(
        book('诡秘之主', author: '爱潜水的乌贼'),
        '诡秘之主',
        author: '爱潜水的乌贼',
      ),
      isTrue,
    );
  });

  test('3) local:// + 同名 + 给了不同 author → false（本次核心）', () {
    expect(
      isLocalDuplicate(
        book('诡秘之主', author: '另一个作者'),
        '诡秘之主',
        author: '爱潜水的乌贼',
      ),
      isFalse,
    );
  });

  test('4) http:// 源书 + 同名 → false（源书永远不删）', () {
    expect(
      isLocalDuplicate(
        book('诡秘之主', bookUrl: 'https://fanqie.com/book/123'),
        '诡秘之主',
        author: '爱潜水的乌贼',
      ),
      isFalse,
    );
  });

  test('5) lit:// 文献 + 同名 → false（用户拖进来的原件不删）', () {
    expect(
      isLocalDuplicate(book('三体', bookUrl: 'lit://key/三体.pdf'), '三体'),
      isFalse,
    );
  });

  test('6) 名字不同 → false', () {
    expect(
      isLocalDuplicate(book('诡秘之主', author: '爱潜水的乌贼'), '宿命之环'),
      isFalse,
    );
  });

  test('7) local:// + 同名 + author 参数给空串 → true', () {
    expect(
      isLocalDuplicate(book('诡秘之主', author: '爱潜水的乌贼'), '诡秘之主', author: ''),
      isTrue,
    );
  });

  test('8) author 参数只有空白 → 仍按「没给作者」处理', () {
    expect(
      isLocalDuplicate(book('诡秘之主', author: '爱潜水的乌贼'), '诡秘之主', author: '   '),
      isTrue,
    );
  });
}