/// 番茄榜单书名 PUA 降级的契约测试（纯函数，离线）。
///
/// 背景：番茄榜单 `book_list` 的 `bookName` 普遍是字体反混淆后的 PUA 字符，
/// 旧 `_bookFromRank` 在 SSR 页仍拿不到明文时直接丢弃整本书。
/// 现约定：SSR 明文 > 官方 `api/book/info` 明文 > 剔除 PUA 的残余标题 >
/// 中性占位名（保留书号），不再整本丢弃。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/fanqie_client.dart';

void main() {
  test('SSR 详情页明文书名优先', () {
    final name = FanqieRepository.rankDisplayName(
      bookId: '7701970238081879064',
      pageName: '洪荒：底层小巫？证大宇宙之主',
      infoName: '另一本无关的书',
      rawName: '\uE123\uE456',
    );
    expect(name, '洪荒：底层小巫？证大宇宙之主');
  });

  test('SSR 书名为空或含 PUA 时用书籍详情接口明文', () {
    expect(
      FanqieRepository.rankDisplayName(
        bookId: '1',
        pageName: '',
        infoName: '开局地摊卖灵偶，女长老绷不住了',
        rawName: '\uE123\uE456',
      ),
      '开局地摊卖灵偶，女长老绷不住了',
    );
    expect(
      FanqieRepository.rankDisplayName(
        bookId: '1',
        pageName: '\uE123书\uE456',
        infoName: '鹊起，豹变，三尺天！',
        rawName: '\uE123\uE456',
      ),
      '鹊起，豹变，三尺天！',
    );
  });

  test('两路明文都不可用时保留剔除 PUA 后的残余标题', () {
    final name = FanqieRepository.rankDisplayName(
      bookId: '2',
      pageName: '\uE123\uE456',
      infoName: '',
      rawName: '我在病娇重女修仙界杀出重围\uE777',
    );
    expect(name, '我在病娇重女修仙界杀出重围');
    expect(name.contains(RegExp(r'[\uE000-\uF8FF]')), isFalse);
  });

  test('全部不可用时给出含书号的中性占位名而不是丢弃', () {
    final name = FanqieRepository.rankDisplayName(
      bookId: '7704929910019591192',
      pageName: '\uE123',
      infoName: '\uE456',
      rawName: '  ',
    );
    expect(name, '番茄小说 #7704929910019591192');
    expect(name.contains(RegExp(r'[\uE000-\uF8FF]')), isFalse);
  });

  test('空白书名不当作有效明文', () {
    final name = FanqieRepository.rankDisplayName(
      bookId: '3',
      pageName: '   ',
      infoName: '白眉大侠后传之徐麟出世',
      rawName: '',
    );
    expect(name, '白眉大侠后传之徐麟出世');
  });
}