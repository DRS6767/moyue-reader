// 任务07 · 保存图片导出文件名（随 patch 新增的 coverExportStem）。
// BUG-07：长书名原样拼文件名会超过系统 255 字节上限，相册路径和兜底导出都写失败。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/cover_picker_sheet.dart';

void main() {
  test('普通书名原样保留，非法字符替换为下划线', () {
    expect(coverExportStem('测试之书'), '测试之书');
    expect(coverExportStem('a/b\\c:d*e?f"g<h>i|j'), 'a_b_c_d_e_f_g_h_i_j');
    expect(coverExportStem('  \n\t '), 'cover');
    expect(coverExportStem(''), 'cover');
  });

  test('超长书名截到 48 个字符，拼上后缀仍远小于 255 字节', () {
    final long = '一个非常非常长的书名' * 20; // 200 字
    final stem = coverExportStem(long);
    expect(stem.runes.length, 48);
    final name = '${stem}_封面.webp';
    expect(name.codeUnits.length, lessThanOrEqualTo(255));
    expect(utf8ByteLength(name), lessThan(255));
    // 四字节字符（emoji）也不会超限。
    final emoji = '📚' * 80;
    final name2 = '${coverExportStem(emoji)}_封面_12.jpg';
    expect(utf8ByteLength(name2), lessThan(255));
  });

  test('截断后的文件名可以直接落盘（真实写文件验证）', () async {
    final dir = await Directory.systemTemp.createTemp('team07_export');
    addTearDown(() => dir.delete(recursive: true));
    final long = '一个非常非常长的书名' * 20;
    final f = File('${dir.path}/${coverExportStem(long)}_封面.jpg');
    await f.writeAsBytes([1, 2, 3], flush: true);
    expect(await f.exists(), isTrue);
    expect(f.uri.pathSegments.last.runes.length, lessThan(255));
  });
}

int utf8ByteLength(String s) => utf8.encode(s).length;
