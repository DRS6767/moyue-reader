import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/jm_api.dart';

void main() {
  test('AES-256-ECB 解密 JM 响应向量', () {
    const cipher = '2XcAxpb3Na0602y0AmexjUtx33xCKHEqh/sa2apLEO8=';
    final text = JmApi.decryptData(cipher, 1700000000);
    expect(text, '{"id":1497875,"name":"测试"}');
  });

  test('图片条带数计算', () {
    expect(jmScrambleNum(9999999, 100, '00001.webp'), 0);
    expect(jmScrambleNum(220980, 300000, '00001.webp'), 16);
    final n = jmScrambleNum(220980, 1497875, '00001.webp');
    expect(n, greaterThanOrEqualTo(2));
    expect(n, lessThanOrEqualTo(18));
  });
}
