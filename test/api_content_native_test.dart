import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/api_content_native.dart';

void main() {
  test('非 Android / 旧 so 环境下原生入口一律安全回落', () {
    expect(nativeQmDecrypt('AAAA', Uint8List(16)), isNull);
    expect(nativeCwmDecryptEnvelope('AAAA'), isNull);
    expect(nativeCwmDecryptContent('AAAA', 'cmd'), isNull);
    expect(nativeSfSetDict(const {'宦': '啊'}), isFalse);
    expect(nativeSfDecodeLines('宦'), isNull);
  });
}