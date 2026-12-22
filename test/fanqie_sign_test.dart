import 'dart:convert' show jsonDecode, utf8;
import 'dart:typed_data' show Uint8List;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/fanqie_crypto.dart';
import 'package:moyue_reader/data/fanqie_sign.dart';

// Golden produced by D:/_ref/openfanqie with a fixed entropy object:
//   signRequest("/novel/player/video_detail/v1/",
//     [["aid","8662"],["kw","测试"]], 1700000000123,
//     "7100000000000011", "7.1.3.32", Buffer.from('{"series_id":"1"}'), ent)
const String _goldenJson = r'''
{"query":"aid=8662&kw=%E6%B5%8B%E8%AF%95&ts=1700000000&_rticket=1700000000123","headers":{"Accept":"application/json; charset=utf-8,application/x-protobuf","x-xs-from-web":"0","x-ss-req-ticket":"1700000000123","x-tt-request-tag":"t=0;n=0","sdk-version":"2","passport-sdk-version":"50561","x-vc-bdturing-sdk-version":"3.7.2.cn","x-khronos":"1700000000","x-ladon":"ZVPxAA==","x-argus":"APFTZQ==","x-gorgon":"8404341240012e0d7f51c145a3241364e71df6105a461269939e","x-helios":"AQAAALojmoALO/WZq0PS8ED04nDwuqda/AApmZJ53aCxEs7T","x-medusa":"A/FTZfcZDJ/XJo9e1tubFVc+Mn3NSAABwxXCpV+GA6KAGGZANPod6mkHAOwX3d9wuCDTaxJ4IUFlak3mKSnXBqcFqgVMFMIqe7ymsSoLmlHmdcT3GW/34tbUzDxI1ODFC73tLrtD5ASJoQv6HicR2UHjux+HGD0PvRdHrVGGqSLwAtCGZlrewtweOeENZk7gZ0b1dTWa0UYN0X/YrrY25LGgRftB+kR79NBctf1yH4QL47e6BUyvnPKlRvGEa64DWiBf7rseqf6QRFI86Xyk0RHq1G+ypUhnrLVRLYWy1OzOnc5RnhQ+pCN7eKYrjWq9i1d9frPsceTD8SGydH4W810H79aTbG+QX9uxmTi4W9a8IrOVNYTFKBjMlzKNgHOXFS7fjkwbq8KIWMInETK+CuiYyPPnv/KwZ1S3ImbmH7/WTQ+mIMnv6LxKIlcm080eWvXYhS00Tqcb/ywQaQzDm1eBAxc1SgDLnzwzLAPLrmDI4rDLqaAWcL6yhsqXydzBShsdZOwreQE9pHzhm3Kaw1ZdV/FLHMqIKnuGoGOOAv19acvxPext43+ckznl5fV5pIj1txHIxcgg8/fQMx0xYM9ubLBnL3lZr+x7226u1kUngjM/IFDSCsVcs3QRzyjAGo+2SWLa8Sicyiq1QsQB5Xw0KWMNlA7lA8dRmxrs2ANytt9GeELT6TZqAWwwoCRbae6aXm+j2qgybmCrmffHBE3gZWgQ8pTjpWWRedesWrwwfioLmyWqRmZRl9TgaWiJpFQZwLFz9WnDhbk8/rFeQjtPH+/my02pcdEXl2Onwwg7/iS5nhWwmKn/k378VIdufE0rFeIAKs9npH8SwAuxaT0GEiWv0AZuXppB6clslZlunKcJHHZK2g/UtbSWEodVLcYPhnFt7cZe46GeFxdSUxNb26BpkjTtwLQGqVFFlFqGb5ijjxz6BVEBpXbZVpLW0+OKFDlfKj166UTiQdk4GfWp28mwvGYFiVqlBJmw//nfsP/4n8SN","x-tt-dt":"","Content-Type":"application/json; charset=UTF-8","x-ss-stub":"D455887B54FFB6FDAC69A250AB24C03C"}}
''';

const Map<String, int> _fixedEntropy = <String, int>{
  'EnvLaunch': 103,
  'EnvPID': 11691,
  'NowSecs': 1700000000,
  'MessageRandom': 1273073252,
  'Random': 2378451149,
  'PackedRandom': 2253366658,
  'GorgonRandom': 4660,
  'HeliosRandom': 1,
};

void main() {
  group('FqBytes', () {
    test('encodeQuery encodes UTF-8 and keeps unreserved bytes', () {
      final q = FqBytes.encodeQuery(<List<String>>[
        <String>['a b', '测试'],
        <String>['x-y', "!~*()"],
      ]);
      expect(q, 'a%20b=%E6%B5%8B%E8%AF%95&x-y=!~*()');
    });

    test('encodeQuery handles empty pairs/values and reserved bytes', () {
      expect(FqBytes.encodeQuery(const <List<String>>[]), '');
      expect(
        FqBytes.encodeQuery(<List<String>>[
          <String>['', ''],
          <String>['k', 'a/b?c&d=e +%'],
          <String>['u', "~-_.!*()'"],
        ]),
        '=&k=a%2Fb%3Fc%26d%3De%20%2B%25&u=~-_.!*()\'',
      );
    });

    test('SM3 matches the standard "abc" vector', () {
      expect(
        FqBytes.hex(FqSm3.hash(utf8.encode('abc'))),
        '66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0',
      );
    });

    test('AES-CBC matches FIPS-197 single block and roundtrips', () {
      // FIPS-197: AES-128-ECB(key=000102..0f, pt=001122..ff) == 69c4e0..55a.
      // CBC with a zero IV is identical for the first block.
      final cipher = FqBytes.aesCbcEncrypt(
        FqBytes.fromHex('00112233445566778899aabbccddeeff'),
        FqBytes.fromHex('000102030405060708090a0b0c0d0e0f'),
        Uint8List(16),
        pad: false,
      );
      expect(FqBytes.hex(cipher), '69c4e0d86a7b0430d8cdb78070b4c55a');

      for (final keyLen in <int>[16, 24, 32]) {
        final key = Uint8List.fromList(
          List<int>.generate(keyLen, (i) => (i * 37 + 11) & 0xff),
        );
        final iv = Uint8List.fromList(
          List<int>.generate(16, (i) => (i * 53 + 7) & 0xff),
        );
        for (final len in <int>[1, 15, 16, 17, 31, 32, 47]) {
          final plain = Uint8List.fromList(
            List<int>.generate(len, (i) => (i * 29 + 3) & 0xff),
          );
          final enc = FqBytes.aesCbcEncrypt(plain, key, iv);
          final dec = FqBytes.aesCbcDecrypt(enc, key, iv);
          expect(dec, plain, reason: 'roundtrip keyLen=$keyLen len=$len');
        }
      }
    });

    test('gzip roundtrips and matches Node gzipSync level 6', () {
      final input = utf8.encode('hello fanqie 测试 1234567890');
      final gz = FqBytes.gzipEncode(input);
      expect(
        FqBytes.base64(gz),
        'H4sIAAAAAAAACstIzcnJV0hLzCvMTFV4trX7xfqpCoZGxiamZuYWlgYA4x44TR4AAAA=',
      );
      expect(FqBytes.gzipDecode(gz), input);
    });

    test('ttEncrypt matches the JS reference byte-for-byte', () {
      final input = utf8.encode('hello fanqie 测试 1234567890');
      expect(
        FqBytes.base64(FqBytes.ttEncrypt(input)),
        'dGMFEAAAMXbJttcVedfoIXnJ58veeHtU1UG607FfLo/tkik/olpueh2Zq93QYg01'
        'J7uXcSaXu5bMtd2KT8lWJqfwPMFOz+uQ50TSjUNZtNU6pbKouqL3KxEB3Hso+L1qF3'
        'F9YT+KNO8P7exSsExm71eh2BBANh/WRDo+0nOLiDU+0dAV5yk=',
      );
    });
  });

  group('FqSign', () {
    test('fixed-entropy signRequest matches JS golden exactly', () {
      final golden = jsonDecode(_goldenJson) as Map<String, dynamic>;
      final body = utf8.encode('{"series_id":"1"}');
      final res = FqSign.signRequest(
        path: '/novel/player/video_detail/v1/',
        pairs: <List<String>>[
          <String>['aid', '8662'],
          <String>['kw', '测试'],
        ],
        nowMillis: 1700000000123,
        deviceId: '7100000000000011',
        versionName: '7.1.3.32',
        body: body,
        entropy: _fixedEntropy,
      );
      final gj = golden['headers'] as Map<String, dynamic>;
      expect(res.query, golden['query']);
      expect(res.headers.length, gj.length);
      gj.forEach((k, v) {
        expect(res.headers[k], v, reason: 'header $k');
      });
    });

    test('empty body is still a body (stub = MD5 of empty)', () {
      final res = FqSign.signRequest(
        path: '/api/x',
        pairs: const <List<String>>[],
        nowMillis: 1700000000123,
        deviceId: 'dev',
        versionName: '1',
        body: const <int>[],
        entropy: _fixedEntropy,
      );
      expect(res.headers['Content-Type'], 'application/json; charset=UTF-8');
      expect(res.headers['x-ss-stub'], 'D41D8CD98F00B204E9800998ECF8427E');
      final ticket = int.parse(res.headers['x-ss-req-ticket']!);
      expect(ticket, inInclusiveRange(1700000000123, 1700000000154));
      expect(res.headers['x-khronos'], '1700000000');
      expect(res.query, 'ts=1700000000&_rticket=$ticket');
    });

    test('get() hard-codes the search path just like signGET', () {
      final a = FqSign.get(
        <List<String>>[<String>['aid', '8662']],
        nowMillis: 1700000000123,
        deviceId: '7100000000000011',
        versionName: '7.1.3.32',
        entropy: _fixedEntropy,
      );
      final b = FqSign.signRequest(
        path: '/reading/bookapi/search/tab/v',
        pairs: <List<String>>[<String>['aid', '8662']],
        nowMillis: 1700000000123,
        deviceId: '7100000000000011',
        versionName: '7.1.3.32',
        entropy: _fixedEntropy,
      );
      expect(a.query, b.query);
      // rawUrl's path is only used to locate '?'; medusa consumes the query
      // after it, so the hard-coded path is behaviorally observable only
      // through this exact equality with the JS signGET path.
      expect(a.headers, b.headers);
      expect(a.headers.containsKey('x-ss-stub'), isFalse);
      expect(a.headers['x-tt-dt'], '');
    });
  });
}
