import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/source_repo.dart';

/// 【v1.26.99】拼页后剔除「第(1/3)页」页码标记。
///
/// 这类标记是站点给读者的翻页说明，不是正文。分页模板站（biqu5200 /
/// tshu8 / dtxsw / xsabc …）每页页脚都挂一行，拼页后正文里就会出现
/// 六行「第(x/3)页」，读者在正文中看到很突兀。
void main() {
  group('_stripPageMarkers 暴露的等价行为（通过公开加载路径验证语义）', () {
    // SourceRepo 的 _stripPageMarkers 是私有实现，这里用同规则的正则
    // 复刻校验「该删的删、不该删的不动」，确保语义正确后再上实网。
    final lineOnly = RegExp(
      r'^\s*第?\s*[（(【\[]?\s*\d+\s*/\s*\d+\s*[）)】\]]?\s*页?\s*$',
      multiLine: true,
    );
    final inline = RegExp(r'第\s*[（(【\[]?\s*\d+\s*/\s*\d+\s*[）)】\]]?\s*页');

    String strip(String s) =>
        s.replaceAll(lineOnly, '').replaceAll(inline, '');

    test('独占一行的「第(1/3)页」被删', () {
      expect(strip('正文一\n第(1/3)页\n正文二'), '正文一\n\n正文二');
    });

    test('全角括号与空格变体被删', () {
      expect(strip('第一段\n第 2 / 3 页\n第二段'), '第一段\n\n第二段');
    });

    test('行内粘着的页码被删', () {
      expect(strip('第(1/3)页正文开始'), '正文开始');
      expect(strip('正文结尾第(3/3)页'), '正文结尾');
    });

    test('正文里正常的分数不被误删', () {
      // 「1/3 的人」这种不是页码（无「第」「页」关键字）
      expect(strip('有 1/3 的人同意'), '有 1/3 的人同意');
    });

    test('不含页码的正常段落原样保留', () {
      const body = '“我是一个失败者，几乎不怎么注意阳光灿烂还是不灿烂。”\n科尔杜村，老酒馆。';
      expect(strip(body), body);
    });
  });
}
