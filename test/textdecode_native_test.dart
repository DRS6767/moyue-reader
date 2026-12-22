import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/textdecode_native.dart' as tdn;

void main() {
  test('本机无 .so：decodeNativeReady=false，nativeDecodeText 返 null', () {
    expect(tdn.decodeNativeReady, isFalse);
    final out = tdn.nativeDecodeText(utf8.encode('hello'));
    expect(out, isNull);
  });
}
