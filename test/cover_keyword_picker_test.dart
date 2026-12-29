/// 自由关键词换封面 + 详情页放大看图改造的静态契约测试（离线、不联网）。
///
/// 用户口径：
/// 1) 详情页点封面 = 放大全屏看当前图，旁边有「保存图片 / 换封面」；
/// 2) 换封面时默认拿书名预填，用户可改关键词再搜；
/// 3) 详情页书名长按可复制（方便贴去改关键词）；
/// 4) 书架本身不新增任何入口。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/cover_tools.dart';
import 'package:moyue_reader/data/models.dart';

void main() {
  group('自由关键词换封面', () {
    test('CoverTools.collect 接受 keyword 命名参数并默认留空', () {
      final Future<List<CoverCandidate>> Function(
        Book, {
        int limit,
        String keyword,
      }) typed = CoverTools.collect;
      expect(typed, isNotNull);
    });

    test('propose_book_covers 的 schema 带 keyword', () {
      final tool = CoverTools.all().firstWhere(
        (t) => t.name == 'propose_book_covers',
      );
      final props = tool.parametersSchema['properties'] as Map<String, dynamic>;
      expect(props.containsKey('keyword'), isTrue);
      expect(props['keyword']?['type'], 'string');
    });
  });

  group('详情页放大看图与书架边界', () {
    final root = Directory.current.path.endsWith('test')
        ? Directory.current.parent.path
        : Directory.current.path;
    final detail = File('$root/lib/ui/detail_page.dart').readAsStringSync();
    final sheet = File('$root/lib/ui/cover_picker_sheet.dart').readAsStringSync();
    final shelf = File('$root/lib/ui/shelf_page.dart').readAsStringSync();

    test('详情页点封面进放大看图，书名长按复制', () {
      expect(detail, contains('onTap: _openCoverViewer'));
      expect(detail, contains('showCoverViewerSheet('));
      expect(detail, contains('onLongPress: () async {'));
      expect(detail, contains('Clipboard.setData('));
      expect(detail, contains('已复制书名'));
    });

    test('放大页有保存图片/换封面，搜索面板默认书名预填且可改', () {
      expect(sheet, contains('保存图片'));
      expect(sheet, contains('换封面'));
      expect(sheet, contains('InteractiveViewer('));
      expect(sheet, contains('CoverTools.collect(book, limit: 9, keyword: kw)'));
      expect(sheet, contains('可修改书名 / 别名 / 原名再搜'));
      expect(sheet, contains('initialKeyword.isEmpty'));
    });

    test('书架未新增换封面入口', () {
      expect(shelf.contains('showCoverPickerSheet'), isFalse);
      expect(shelf.contains('换封面'), isFalse);
    });
  });
}
