import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lib/data/chapter_error.dart';
import '../lib/data/ciweimao_api.dart';
import '../lib/data/fanqie_crypto.dart';

final zeroIv = List<int>.filled(16, 0);

String encryptEnvelope(String plain) {
  final key = sha256.convert(utf8.encode(kCwmAppKey)).bytes;
  return base64Encode(FqBytes.aesCbcEncrypt(utf8.encode(plain), key, zeroIv));
}

String encryptContent(String plain, String command) {
  final key = sha256.convert(utf8.encode(command)).bytes;
  return base64Encode(FqBytes.aesCbcEncrypt(utf8.encode(plain), key, zeroIv));
}

void main() {
  group('刺猬猫 App API 协议', () {
    test('外层响应用固定 appKey 的 SHA256 作 AES key、IV 全零', () {
      const json = '{"code":"100000","data":{"division_list":[]}}';
      expect(cwmDecryptEnvelope(encryptEnvelope(json)), json);
    });

    test('正文用章节 command 的 SHA256 作 AES key、IV 全零', () {
      const text = '第一节\r\n正文第二行\n第三行';
      const command = 'abc123DEF456';
      expect(cwmDecryptContent(encryptContent(text, command), command), text);
    });

    test('command 错了解出来不是原文', () {
      const command = 'right-command';
      final body = encryptContent('正确正文', command);
      expect(cwmDecryptContent(body, 'wrong-command'), isNot('正确正文'));
    });

    test('base64 两侧空白按旧语义 trim；非法 base64 仍抛 FormatException', () {
      const json = '{"code":"100000"}';
      final body = encryptEnvelope(json);
      expect(cwmDecryptEnvelope('  $body\n'), json);
      expect(() => cwmDecryptEnvelope('!!!'), throwsFormatException);
      expect(() => cwmDecryptContent('!!!', 'cmd'), throwsFormatException);
    });
  });

  group('会话持久化', () {
    test('三个票据齐全才是有效会话', () {
      final s = CwmSession.fromJson({
        'deviceToken': 'ciweimao_000000000000001',
        'loginToken': 'token',
        'account': '123456',
        'name': 'user@example.com',
      });
      expect(s, isNotNull);
      expect(s!.name, 'user@example.com');
      expect(s.toJson()['account'], '123456');
    });

    test('缺 login_token / account 就不是有效会话', () {
      expect(
        CwmSession.fromJson({
          'deviceToken': 'ciweimao_1',
          'loginToken': '',
          'account': '123',
        }),
        isNull,
      );
      expect(
        CwmSession.fromJson({
          'deviceToken': 'ciweimao_1',
          'loginToken': 'token',
          'account': '',
        }),
        isNull,
      );
    });
  });

  group('目录地址契约', () {
    test('App 目录产出的地址与网页目录同形，下载侧正则能解出章号', () {
      const ref = CwmChapterRef(
        chapterId: '12345678',
        title: '第一章',
        volume: '第一卷',
        paid: true,
      );
      final ch = ref.toChapter();
      expect(ch.url, 'https://www.ciweimao.com/chapter/12345678');
      expect(ch.name, '第一章');
      expect(ch.volume, '第一卷');

      // 与 _ciweimaoContent / _ciweimaoToc 里那一份保持一致。
      final cid = RegExp(r'/chapter/(\d+)')
          .firstMatch(Uri.tryParse(ch.url)?.path ?? ch.url)
          ?.group(1);
      expect(cid, ref.chapterId);
    });
  });

  group('用票据导入登录态', () {
    test('login_token 必须是 32 位十六进制，account 不能空', () async {
      // 未 init 时 _file 为 null，_save 直接跳过；这里只验证参数校验。
      expect(
        () => CwmApi.instance.importSession(
          manualToken: 'not-hex',
          manualAccount: '书客1',
        ),
        throwsA(isA<ChapterAccessException>()),
      );
      expect(
        () => CwmApi.instance.importSession(
          manualToken: 'eab3b58355695345fdbd89b83c2cc102',
          manualAccount: '',
        ),
        throwsA(isA<ChapterAccessException>()),
      );
    });

    test('合法票据生成会话', () async {
      final s = await CwmApi.instance.importSession(
        manualToken: 'eab3b58355695345fdbd89b83c2cc102',
        manualAccount: '书客8713785',
      );
      expect(s.account, '书客8713785');
      expect(s.loginToken, 'eab3b58355695345fdbd89b83c2cc102');
      expect(s.deviceToken.startsWith('ciweimao_'), isTrue);
    });
  });
}
