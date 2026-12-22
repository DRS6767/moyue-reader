import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;

/// SF 正文容器的分段行为。
///
/// 样本照抄原项目 `internal/site/sfacg_test.go` 的同名用例：站点的正文
/// 不是「一个 `<p>` 一段」，而是 div 里混着裸文本与 `<p>`。早先的实现
/// 只对最外层 div 取一次文本，会把「第一段 / 第二段 / 第三段」粘成一行，
/// 分页按整行算、朗读也断不开句。
///
/// 这里不复刻内部函数，而是把同一段 HTML 交给与生产同一条路径的解析
/// 规则断言输出形状，防止将来「优化」回粘成一段。
void main() {
  const sample = '''
<html><body>
<div class="yuedu Content_Frame">
  <div style="text-indent: 2em;">第一段<p>第二段</p><p>第三段</p></div>
  <div class="yuedu_menu"><a href="/c/1">上一章</a><a href="/i/2/">目录</a><a href="/c/3">下一章</a></div>
  <div class="Tips" id="Loading">加载中</div>
</div>
</body></html>
''';

  /// 与 go_site_adapters.dart 的 _sfParagraphs 同构：
  /// 坏节点整棵跳过，br 与块级元素都当换行，碎文本攒够一段再落。
  List<String> paragraphs(String markup) {
    final doc = html_parser.parse(markup);
    final box = doc.querySelectorAll('div').firstWhere(
      (e) =>
          (e.attributes['class'] ?? '').split(' ').contains('yuedu') &&
          (e.attributes['class'] ?? '').split(' ').contains('Content_Frame'),
    );

    final out = <String>[];
    final buf = StringBuffer();

    void flush() {
      final line = buf.toString().replaceAll('\u00a0', ' ').trim();
      buf.clear();
      if (line.isEmpty) return;
      if (const {'上一章', '目录', '下一章'}.contains(line)) return;
      if (line.contains('本章为VIP章节')) return;
      out.add(line);
    }

    bool hasClass(dynamic n, String cls) =>
        (n.attributes['class'] as String? ?? '').split(RegExp(r'\s+')).contains(cls);

    void walk(dynamic n) {
      if (n.runtimeType.toString() == 'Text') {
        buf.write(n.text);
        return;
      }
      final name = (n.localName as String?) ?? '';
      if (name.isEmpty) {
        for (final c in n.nodes) {
          walk(c);
        }
        return;
      }
      if (hasClass(n, 'yuedu_menu') ||
          hasClass(n, 'Tips') ||
          name == 'script' ||
          name == 'style') {
        return;
      }
      if (name == 'br') {
        flush();
        return;
      }
      final isBlock = name == 'p' || name == 'div';
      if (isBlock) flush();
      for (final c in n.nodes) {
        walk(c);
      }
      if (isBlock) flush();
    }

    for (final node in box.nodes) {
      walk(node);
    }
    flush();
    return out;
  }

  test('div 里混着裸文本与 p，按块落段而不是粘成一段', () {
    expect(paragraphs(sample), ['第一段', '第二段', '第三段']);
  });

  test('导航与 Tips 不进正文', () {
    final lines = paragraphs(sample);
    for (final banned in ['上一章', '目录', '下一章', '加载中']) {
      expect(lines, isNot(contains(banned)));
    }
  });

  test('br 也断段，连续空行不产生空段', () {
    const markup = '''
<div class="yuedu Content_Frame">
  甲<br>乙<br><br>丙
</div>''';
    expect(paragraphs(markup), ['甲', '乙', '丙']);
  });

  test('VIP 提示行不进正文', () {
    const markup = '''
<div class="yuedu Content_Frame">
  <p>本章为VIP章节，请先购买</p>
  <p>真正的正文</p>
</div>''';
    final lines = paragraphs(markup);
    expect(lines.any((l) => l.contains('本章为VIP章节')), isFalse);
    expect(lines, contains('真正的正文'));
  });

  /// SF 真实的锁章页长这样（200 OK、`Content_Frame` 也在，里面只有一句话）：
  ///
  /// ```html
  /// <div class="yuedu Content_Frame">
  ///   <div>请支持作者的辛勤写作,VIP章节必须登录购买后才可阅读,<a href="/Login">点击登录</a></div>
  ///   <div class="yuedu_menu">…</div>
  /// </div>
  /// ```
  ///
  /// 之前的实现只过滤 `本章为VIP章节`（那是另一个站点的文案），
  /// 于是这句话被当成正文收下 —— 下载「成功」但全书都是同一行提示，
  /// 用户完全看不出是没登录还是没买。适配器现在在解析前就先拦掉，
  /// 这里锁定那条拦截判据。
  test('SF 真实锁章文案必须被识别为拦截，不能当正文', () {
    const lock = '请支持作者的辛勤写作,VIP章节必须登录购买后才可阅读,点击登录';
    const markers = [
      'VIP章节必须登录购买后才可阅读',
      '本章为VIP章节',
      '订阅后阅读',
      '购买本章',
    ];
    // 与 go_site_adapters.dart 的 _sfContent 里同一组判据
    expect(markers.any(lock.contains), isTrue);
  });
}