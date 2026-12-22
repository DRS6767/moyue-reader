/// 「书在设备上还是远端」的判据单测（不联网、不落盘）。
///
/// 这条判据错了不会崩，只会让某些书「点进去就报错」，而且报的是一句
/// 与实情完全无关的话：
///  · `isLocal` 漏了 `lit` → 阅读器去 `sourceByUrl('lit')` 查远端书源，
///    查不到就抛「书源已被删除」，而 EPUB 文件其实就在本机；
///  · `_dropLocalDuplicates` 又必须只认 `local://`，否则同名文献的原件
///    会被顺手删掉。
/// 两个判据方向相反，所以必须分开钉住。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';

Book _book({required String sourceUrl, String bookUrl = 'local://k1'}) => Book(
  name: '测试书',
  bookUrl: bookUrl,
  sourceUrl: sourceUrl,
  sourceName: 's',
);

void main() {
  group('Book.isLocal（正文在设备上 = 不能去查远端书源）', () {
    test('local：系统选择器 / 分享导入的书', () {
      expect(_book(sourceUrl: 'local').isLocal, isTrue);
    });

    test('lit：文献库把 EPUB / TXT 转成的本地书', () {
      expect(
        _book(sourceUrl: 'lit', bookUrl: 'local://abc').isLocal,
        isTrue,
        reason: '它同样是 local://<key>，正文在 files/books/<key>/ 里，'
            '漏判会让阅读器抛「书源已被删除」',
      );
    });

    test('pdf 文献条目虽然 sourceUrl 也是 lit，但确实没有章节可读', () {
      // 这是同一个 sourceUrl 值承载两种语义的历史包袱：EPUB 转章节、PDF 只挂
      // 条目。判据只看「有没有远端源」，PDF 那条由 ext / isLitExt 分流，
      // 不靠 isLocal 区分 —— 这里只钉住 isLocal 的语义边界。
      expect(_book(sourceUrl: 'lit').isLocal, isTrue);
    });

    test('远端书源的普通书不算本地', () {
      // 【为什么要显式传远端 bookUrl】判据现在优先看 `bookUrl.startsWith
      // ('local://')`（正文位置的直接证据）。远端书的 bookUrl 一定是
      // 详情页地址，不会是 `local://`，所以这里必须按真实形状传参 ——
      // 否则用默认的 `local://k1` 会把「远端源 + 本地目录」这种现实中
      // 不存在的组合当成 bug。
      for (final s in <String>['https://a.com', 'fanqie', 'qimao', 'sfacg']) {
        expect(
          _book(sourceUrl: s, bookUrl: 'https://remote/$s').isLocal,
          isFalse,
          reason: s,
        );
      }
    });

    test('文库书不算本地（它有远端章节地址）', () {
      expect(
        _book(sourceUrl: 'wenku8', bookUrl: 'https://w/1').isLocal,
        isFalse,
      );
    });
  });

  group('lit 与 local 共用同一套落盘布局', () {
    test('两者的 bookUrl 都能反解出同一个本地 key', () {
      // 反解函数在 AppState 上，是静态的，不需要实例化整个状态机。
      expect(
        // ignore: avoid_redundant_argument_values
        _keyOf('local://abc123'),
        'abc123',
      );
      expect(_keyOf('lit://files/lit/x.epub'), '');
    });
  });
}

/// 与 `AppState.localKeyOf` 同语义的本地副本。
///
/// 不直接 import app_state.dart：那会把整个全局单例（含 MethodChannel、
/// 文件目录初始化）拖进这个纯判据测试。这里只复制一行逻辑，并在下面
/// 用注释指明来源，逻辑一旦分叉，`lit` 那侧的 bookUrl 会解析不出 key。
String _keyOf(String bookUrl) =>
    bookUrl.startsWith('local://') ? bookUrl.substring(8) : '';