import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/go_html_native.dart';

void main() {
  test('非 Android / 旧 so 环境下 Go 正文原生入口一律安全回落', () {
    expect(
      GoHtmlNative.extract(
        '<html><head></head><body><p>正文</p></body></html>',
        mode: GoExtractMode.elementsBlocks,
        selector: 'p',
      ),
      isNull,
    );
    expect(
      GoHtmlNative.extract(
        '<html><head></head><body><article>正文</article></body></html>',
        mode: GoExtractMode.containerLines,
        scopeSelector: 'article',
        br: true,
        nextText: '下一页',
      ),
      isNull,
    );
    expect(
      GoHtmlNative.extract(
        '<html><head></head><body><article>正文</article></body></html>',
        mode: GoExtractMode.elementsLines,
        scopeSelector: '#missing|.none',
        selector: 'article',
        br: true,
        wrapFragment: true,
      ),
      isNull,
    );
  });

  test('列出模式编码稳定', () {
    expect(GoExtractMode.containerLines.code, '0');
    expect(GoExtractMode.elementsBlocks.code, '1');
    expect(GoExtractMode.elementsLines.code, '2');
  });
}