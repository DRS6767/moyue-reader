import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/sf_app_api.dart';

/// 菠萝包 App API 的签名必须与官方客户端**逐字节一致**。
///
/// 事实依据：这个算法是从官方 5.2.84 客户端反推出来的（101 字符变换，
/// 四段掩码 13/16/36/36）。实机上验过的现象是：
///   · 签名对 → 401/507 变成「进得去，只是没登录」（401/502）
///   · 签名错 → 一律 `errorCode=507 没有访问接口的权限`
/// 所以这里锁死黄金值。任何一处改动（盐、掩码长度、重排顺序、+19 的边界）
/// 都会让某一个黄金值算不出来 —— 那种错误在真机上只表现为一句
/// 「没有访问接口的权限」，根本看不出是签名的问题。
void main() {
  const nonce = 'E1176226-AAB3-405F-9F86-28E6AF13E2EF';
  const deviceId = 'e1176226-aab3-405f-9f86-28e6af13e2ef';

  test('签名黄金值 1795240000000（与 Python 参考实现比对过）', () {
    expect(sfSign(nonce, 1795240000000, deviceId), '63F5A1130BEE36B6AACD2DEAF88D8771');
  });

  test('签名黄金值 1700000000000', () {
    expect(sfSign(nonce, 1700000000000, deviceId), 'B3F36490622CD60702703838763E9805');
  });

  test('nonce 大小写不影响结果（内部统一转大写）', () {
    expect(
      sfSign(nonce.toLowerCase(), 1795240000000, deviceId),
      '63F5A1130BEE36B6AACD2DEAF88D8771',
    );
  });

  /// 时间戳只参与前 13 字节，而且要和掩码逐字节取均值再除 2 取整，
  /// 相邻毫秒经常落回同一个字符 —— 所以「+1ms 就不同」是错的期待。
  /// 实测敏感度是「天」这个量级，测试就用一天。
  test('时间戳变化足够大时必须换出不同的签名', () {
    final a = sfSign(nonce, 1795240000000, deviceId);
    final b = sfSign(nonce, 1795240000000 + 86400000, deviceId);
    expect(a, isNot(b));
    expect(b, '4656238DB0296154EBCAB93609F61872');
  });

  test('设备编号变化必须换出完全不同的签名', () {
    final a = sfSign(nonce, 1795240000000, deviceId);
    final b = sfSign(nonce, 1795240000000, '00000000-0000-4000-8000-000000000000');
    expect(a == b, isFalse);
  });

  test('nonce 长度不对要直接抛，不能静默算个错签名', () {
    expect(() => sfSign('abc', 1795240000000, deviceId), throwsArgumentError);
  });

  test('设备编号长度不对要直接抛', () {
    expect(() => sfSign(nonce, 1795240000000, 'abc'), throwsArgumentError);
  });

  test('时间戳不是 13 位要直接抛', () {
    expect(() => sfSign(nonce, 123, deviceId), throwsArgumentError);
  });

  group('正文恢复字典', () {
    /// 字典是全局固定的单字替换，不随账号变。
    /// 这里直接读仓库里的真实资源文件（不走 rootBundle），
    /// 验证「条目够多、真的是单字对单字、解码真的能还原」。
    test('真实字典能解析且条目充分', () {
      final raw = File('assets/sfacg_content_dictionary.json').readAsStringSync();
      final dic = SfContentDictionary.fromJson(raw);
      expect(dic, isNotNull);
      expect(dic!.length, greaterThan(3000));
    });

    test('解码：密文里的替换字被还原成原字', () {
      // 字典里 宦 -> 啊。用一个只含这两个字的最小映射验证替换逻辑本身：
      // 真实字典是 3760 条，这里不假设某个具体条目一定存在，只用 fromJson 注入。
      final dic = SfContentDictionary.fromJson('{"宦":"啊","缺":"阿"}')!;
      expect(dic.decode('宦缺'), '啊阿');
      // 不在字典里的字原样保留
      expect(dic.decode('文尼宦'), '文尼啊');
    });

    test('多字条目要被丢掉：否则替换会让长度错位', () {
      final dic = SfContentDictionary.fromJson('{"甲":"乙丙","丁":"戊"}')!;
      expect(dic.length, 1);
      expect(dic.decode('甲丁'), '甲戊');
    });

    test('坏 JSON 返回 null 而不是抛异常', () {
      expect(SfContentDictionary.fromJson('not json'), isNull);
      expect(SfContentDictionary.fromJson('[]'), isNull);
    });

    test('解码按 UTF-16 code unit 映射，emoji 等非字典字符原样保留', () {
      final dic = SfContentDictionary.fromJson('{"宦":"啊","缺":"阿"}')!;
      expect(dic.decode('😀宦缺😀'), '😀啊阿😀');
      expect(dic.decode(''), '');
    });

    test('解密后分段与旧实现一致：CRLF/CR/LF、NBSP、空白行', () {
      final dic = SfContentDictionary.fromJson('{"宦":"啊","缺":"阿"}')!;
      expect(
        dic.decodeToParagraphs('宦缺\r\n\u00a0宦缺  \n\n  文尼宦\r缺尾\u00a0'),
        ['啊阿', '啊阿', '文尼啊', '阿尾'],
      );
      expect(dic.decodeToParagraphs('\r\r\n\n  \u00a0 '), isEmpty);
    });
  });

  group('会话与设备的序列化', () {
    test('SfDevice 往返：id 与渠道都保住', () {
      final d = SfDevice(id: 'e1176226-aab3-405f-9f86-28e6af13e2ef', channel: 'VIVO');
      final back = SfDevice.fromJson(jsonDecode(jsonEncode(d.toJson)));
      expect(back?.id, d.id);
      expect(back?.channel, 'VIVO');
    });

    test('渠道为空时 UA 最后一段退回厂商大写名', () {
      final d = SfDevice(id: 'e1176226-aab3-405f-9f86-28e6af13e2ef');
      expect(
        d.userAgent,
        'boluobao/5.2.84(android;36)/VIVO/e1176226-aab3-405f-9f86-28e6af13e2ef/VIVO',
      );
    });

    test('渠道有值时 UA 最后一段换成该渠道', () {
      final d = SfDevice(id: 'e1176226-aab3-405f-9f86-28e6af13e2ef', channel: 'TENCENT');
      expect(
        d.userAgent,
        'boluobao/5.2.84(android;36)/VIVO/e1176226-aab3-405f-9f86-28e6af13e2ef/TENCENT',
      );
    });

    test('设备 id 不是 36 字符时反序列化返回 null，不要拿半个身份去签名', () {
      expect(SfDevice.fromJson({'id': 'abc'}), isNull);
      expect(SfDevice.fromJson(null), isNull);
    });

    test('SfSession 往返：Cookie 原样保住', () {
      final s = SfSession(
        device: SfDevice(id: 'e1176226-aab3-405f-9f86-28e6af13e2ef', channel: 'VIVO'),
        community: 'ABC123',
        appSession: 'DEF456',
        accountName: '测试',
      );
      final back = SfSession.fromJson(jsonDecode(jsonEncode(s.toJson())));
      expect(back?.community, 'ABC123');
      expect(back?.appSession, 'DEF456');
      expect(back?.accountName, '测试');
      expect(back?.cookieHeader, '.SFCommunity=ABC123; session_APP=DEF456');
    });

    test('缺任一 Cookie 就不是有效会话', () {
      expect(
        SfSession.fromJson({
          'device': {'id': 'e1176226-aab3-405f-9f86-28e6af13e2ef'},
          'community': '',
          'app': 'DEF456',
        }),
        isNull,
      );
    });
  });

  group('目录条目转章节地址', () {
    // 这一组锁的是「能读不能下」那个 bug：
    // 详情页用 App 目录建书架，地址写成 `sfapp://chap/N`，
    // 而取正文只认 `/c/(\d+)` → 整本下载逐章空返回、全部跳过。
    // 现在统一成站点地址，任何入口解析结果都一样。
    const ref = SfChapterRef(
      chapId: 730611,
      title: '序章~撞大运的倒霉蛋',
      volume: '第一卷',
      needFireMoney: 0,
    );

    test('章节地址是网页形态，不是自定义协议', () {
      final c = ref.toChapter();
      expect(c.url, 'https://m.sfacg.com/c/730611/');
      expect(c.url.startsWith('sfapp://'), isFalse);
    });

    test('下载链路的正则必须能从该地址取出 chapId', () {
      final c = ref.toChapter();
      // 与 go_site_adapters.dart:_sfChapterId 的第一条规则一致。
      // 两边一旦分叉，症状就是「详情页能看、下载全失败」。
      final cid = RegExp(r'/c/(\d+)').firstMatch(c.url)?.group(1);
      expect(cid, '730611');
    });

    test('章节名与卷名原样带过去', () {
      final c = ref.toChapter();
      expect(c.name, '序章~撞大运的倒霉蛋');
      expect(c.volume, '第一卷');
    });
  });
}