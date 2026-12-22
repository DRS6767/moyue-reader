import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/page_reader_native.dart';

void main() {
  test('非 Android / 旧 so 环境下页面摘要原生入口安全回落', () {
    expect(
      PageReaderNative.digest(
        '<html><head><title>T</title></head><body><p>正文</p></body></html>',
      ),
      isNull,
    );
    expect(PageReaderNative.digest(''), isNull);
  });
}