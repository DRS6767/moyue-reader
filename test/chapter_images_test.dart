import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/chapter_images.dart';
import '../lib/data/chapter_source.dart';
import '../lib/data/cwm_image.dart';
import '../lib/data/fanqie_crypto.dart';

/// 网页 `myEncrytExtend-min.js` 的 `myEncrypt`（加密方向），用来给解密做往返验证。
///
/// 真实网页里这段逻辑跑在浏览器中，这里按同一规则重写。
/// **注意方向**：[myDecrypt] 首轮用「末字符」对应的 key、次轮用「首字符」，
/// 加密必须是反过来的（先首字符、后末字符），两轮才是互逆的。
/// 每次都把本轮 IV 拼在密文前面（OpenSSL 风格）。
String myEncrypt(String plain, List<String> keys, String accessKey) {
  var current = plain;
  final picks = <String>[
    keys[accessKey.codeUnitAt(0) % keys.length],
    keys[accessKey.codeUnitAt(accessKey.length - 1) % keys.length],
  ];
  for (final k in picks) {
    final key = base64Decode(k);
    final iv = List<int>.generate(16, (i) => (i * 7 + 3) & 0xFF);
    final ct = FqBytes.aesCbcEncrypt(utf8.encode(current), key, iv);
    current = base64Encode([...iv, ...ct]);
  }
  return current;
}

void main() {
  group('图片段约定', () {
    test('imageLine / isImageLine 一一对应', () {
      final line = imageLine('107297359');
      expect(line, 'image://107297359');
      expect(isImageLine(line), isTrue);
      expect(imageLineTag(line), '107297359');
    });

    test('普通正文行不会被误判成图片段', () {
      for (final s in ['第一章 我家还蛮大的', '', 'image', 'Image://x']) {
        expect(isImageLine(s), isFalse, reason: s);
        expect(imageLineTag(s), '');
      }
    });

    test('hasImageLine 能在一章多段里认出图片段', () {
      expect(hasImageLine(['正文', imageLine('1')]), isTrue);
      expect(hasImageLine(['正文', '更多正文']), isFalse);
      expect(hasImageLine(const []), isFalse);
    });

    test('章号不会被当成 base64 图片', () {
      // 章号也全是 base64 字符集，只有长度能区分——这条守住那个判据
      expect(imageLineHoldsBase64(imageLine('107297359')), isFalse);
      expect(imageLineBytes(imageLine('107297359')), isEmpty);
    });

    test('旧缓存里整段 base64 的图片段能被解出来', () {
      final png = List<int>.generate(5000, (i) => i & 0xFF);
      final line = 'image://${base64Encode(png)}';
      expect(imageLineHoldsBase64(line), isTrue);
      expect(imageLineBytes(line), png);
    });

    test('base64 坏掉时返回空而不是抛异常', () {
      final line = 'image://${'!' * 5000}';
      expect(imageLineHoldsBase64(line), isTrue);
      expect(imageLineBytes(line), isEmpty);
    });
  });

  group('混排章的图片标记', () {
    test('章键与章内序号分离', () {
      expect(imageGroupKey('wk1234_567:2'), 'wk1234_567');
      expect(imageLineIndex('image://wk1234_567:2'), 2);
      // 纯图片章没有冒号：整串就是章键，序号就是它本身
      expect(imageGroupKey('107297359'), '107297359');
      expect(imageLineIndex('image://107297359'), 107297359);
    });

    test('解析不出序号的标记返回 null 而不是 0', () {
      // 返回 0 会静默取到第一张图 —— 比不显示更难查
      expect(imageLineIndex('image://'), isNull);
      expect(imageLineIndex('image://epub:x'), isNull);
      expect(imageLineIndex('普通正文'), isNull);
    });

    test('remarkImageLines 按 remap 重编号并保留位置', () {
      final lines = ['甲', 'image://img:0', '乙', 'image://img:1', '丙'];
      final out = remarkImageLines(lines, {1: 0}, 'wk9_1');
      expect(out, ['甲', '乙', 'image://wk9_1:0', '丙']);
    });

    test('remap 没覆盖的图片行整行删掉，不留空白占位', () {
      final out = remarkImageLines(
        ['image://img:0', '正文'],
        const {},
        'k',
      );
      expect(out, ['正文']);
    });
  });

  group('myDecrypt（图片会话码）', () {
    test('两轮 AES-CBC 往返：加密后能解回原值', () {
      final keys = [
        base64Encode(List<int>.generate(32, (i) => i + 1)),
        base64Encode(List<int>.generate(32, (i) => 100 + i)),
      ];
      const accessKey = 'AbCdEf';
      const code = 'aHR0cHM6Ly9jaXdlaW1hby5jb20vanBnLzEwNzI5NzM1OS5wbmc=';
      final enc = myEncrypt(code, keys, accessKey);
      expect(enc, isNot(code));
      expect(myDecrypt(enc, keys, accessKey), code);
    });

    test('accessKey 决定用哪两把 key：换 accessKey 解不回原值', () {
      // keys 数量必须是素数级别的奇偶点，否则 'Z'(90) 与 'z'(122) 取模可能同余
      final keys = [
        for (var i = 0; i < 5; i++)
          base64Encode(List<int>.generate(32, (j) => i * 32 + j + 1)),
      ];
      final enc = myEncrypt('target-code', keys, 'Zz');
      // 'Zz' 与 'zZ' 首尾字符互换 → 两轮的 key 顺序不同
      expect(myDecrypt(enc, keys, 'zZ'), isNot('target-code'));
    });

    test('缺参数一律返回空串，绝不把密文当结果返回', () {
      // 密文当 image_code 拼进 URL 只会拿到 283 字节占位条，
      // 静默返回密文比返回空更糟——调用方会以为拿到了可用值。
      final keys = [base64Encode(List<int>.filled(32, 1))];
      expect(myDecrypt('', keys, 'a'), '');
      expect(myDecrypt('abc', const [], 'a'), '');
      expect(myDecrypt('abc', keys, ''), '');
    });

    test('密文太短（不足一个 IV 块）返回空串', () {
      final keys = [base64Encode(List<int>.filled(32, 1))];
      expect(myDecrypt(base64Encode(List<int>.filled(8, 0)), keys, 'a'), '');
    });
  });

  group('朗读切分跳过图片段', () {
    test('图片段不产生朗读句子，文本段照常切', () {
      final segs = chapterSpeechSegments(
        [imageLine('107297359')],
        title: '第七十三章 我家还蛮大的',
      );
      // 只有标题这一句，图片本身不产出任何可朗读文本
      expect(segs, ['第七十三章 我家还蛮大的']);
    });

    test('混排时文本段完整保留、顺序不乱', () {
      final segs = chapterSpeechSegments([
        '第一段正文。',
        imageLine('2'),
        '第二段正文。',
      ], title: '第三章');
      expect(segs, ['第三章', '第一段正文。', '第二段正文。']);
    });

    test('整章图片且无标题时返回空列表（听书侧按无内容处理）', () {
      expect(chapterSpeechSegments([imageLine('9')]), isEmpty);
    });

    test('图片段里的 base64 不会被当成正文念出来', () {
      final png = List<int>.generate(5000, (i) => i & 0xFF);
      final segs = chapterSpeechSegments(['image://${base64Encode(png)}']);
      expect(segs, isEmpty);
    });
  });

  group('取图中转站', () {
    test('存入后能取走，取走即删（不会重复落盘）', () {
      PendingChapterImages.clear();
      final pages = [
        [1, 2, 3],
      ];
      PendingChapterImages.put('107297359', pages);
      expect(PendingChapterImages.pendingCount, 1);
      expect(PendingChapterImages.take('107297359'), pages);
      expect(PendingChapterImages.pendingCount, 0);
      expect(PendingChapterImages.take('107297359'), isNull);
    });

    test('空标记 / 空图不占用槽位', () {
      PendingChapterImages.clear();
      PendingChapterImages.put('', [
        [1],
      ]);
      PendingChapterImages.put('x', const []);
      expect(PendingChapterImages.pendingCount, 0);
    });

    test('超出上限按先进先出丢最旧的，不会无限堆积', () {
      PendingChapterImages.clear();
      for (var i = 0; i < 20; i++) {
        PendingChapterImages.put('c$i', [
          [i],
        ]);
      }
      expect(PendingChapterImages.pendingCount, lessThanOrEqualTo(8));
      // 最新的那几章一定还在
      expect(PendingChapterImages.take('c19'), isNotNull);
      PendingChapterImages.clear();
    });
  });

  group('提示图 vs 正文图判定', () {
    /// 造一个最小可用的 PNG 头（签名 + IHDR 宽高）。
    List<int> pngHeader(int w, int h) => [
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // 签名
      0, 0, 0, 13, // IHDR 长度
      0x49, 0x48, 0x44, 0x52, // "IHDR"
      (w >> 24) & 0xFF, (w >> 16) & 0xFF, (w >> 8) & 0xFF, w & 0xFF,
      (h >> 24) & 0xFF, (h >> 16) & 0xFF, (h >> 8) & 0xFF, h & 0xFF,
    ];

    test('871×105 的登录提示条被判成「未购买/未登录」', () {
      // 实测就是这条尺寸（4851 字节），旧判据「>4KB 算正文」会放它过去
      final r = CwmImageResult.ok(pngHeader(871, 105));
      expect(r.ok, isTrue, reason: '构造用：ok 会原样收下字节');
      // 直接验分类逻辑
      final classified = classifyCwmImageForTest(pngHeader(871, 105));
      expect(classified.ok, isFalse);
      expect(classified.failure, CwmImageFailure.notPurchased);
      expect(classified.hint, contains('提示条'));
    });

    test('871×1874 的正文图被判成成功', () {
      final classified = classifyCwmImageForTest(pngHeader(871, 1874));
      expect(classified.ok, isTrue);
      expect(classified.failure, isNull);
    });

    test('不是 PNG 时判成网络失败，不会当成正文', () {
      final classified = classifyCwmImageForTest(
        utf8.encode('<html>风控页</html>'),
      );
      expect(classified.ok, isFalse);
      expect(classified.failure, CwmImageFailure.network);
    });

    test('太短的数据（283 字节占位条）判失败', () {
      final classified = classifyCwmImageForTest(List<int>.filled(283, 0));
      expect(classified.ok, isFalse);
    });
  });

  group('登录态判据（网页）', () {
    // 实测的真实页头（匿名），不能凭想象造结构：
    //   <ul class="login-info ly-fr">
    //     <li><a href=".../signup/login?redirect=...">登录</a></li>
    //     <li class="line">|</li>
    //     <li><a href=".../signup/register?redirect=...">注册</a></li>
    //   </ul>
    const anonHeader = '<div class="nav-top"><div class="ly-wrap">'
        '<a class="logo" href="/"></a>'
        '<ul class="login-info ly-fr">'
        '<li><a href="https://www.ciweimao.com/signup/login?redirect=https://www.ciweimao.com" rel="nofollow">登录</a></li>'
        '<li class="line">|</li>'
        '<li><a href="https://www.ciweimao.com/signup/register?redirect=x" rel="nofollow">注册</a></li>'
        '</ul></div></div>';
    const loggedHeader = '<div class="nav-top"><div class="ly-wrap">'
        '<ul class="login-info ly-fr">'
        '<li><a href="/reader/mybook">我的书架</a></li>'
        '<li><a href="/signup/logout">退出</a></li>'
        '</ul></div></div>';

    test('匿名页头（登录 | 注册）判成未登录', () {
      expect(cwmWebLoggedInFromHtml(anonHeader), isFalse);
    });

    test('登录后页头（书架 / 退出）判成已登录', () {
      expect(cwmWebLoggedInFromHtml(loggedHeader), isTrue);
    });

    test('id="J_LoginForm" 不能当判据：两种状态下都在', () {
      // 那个登录弹窗服务端一直渲染、只是隐藏。昨天按它判「未登录」，
      // 结果用户网页登录成功后仍被报未登录，反复登也过不去。
      const withDialog = '<ul class="login-info"><li><a href="/signup/login?r=1">登录</a></li></ul>'
          '<div class="dialogLoginBox" id="J_LoginForm">…</div>';
      expect(cwmWebLoggedInFromHtml(withDialog), isFalse, reason: '有弹窗但页头是匿名');
      const loggedWithDialog = '<ul class="login-info"><li><a href="/signup/logout">退出</a></li></ul>'
          '<div class="dialogLoginBox" id="J_LoginForm">…</div>';
      expect(cwmWebLoggedInFromHtml(loggedWithDialog), isTrue, reason: '弹窗在也不能判死');
    });

    test('正文/页脚里出现「登录」二字不影响判定', () {
      final page = '<ul class="login-info"><li><a href="/signup/logout">退出</a></li></ul>'
          '<article>请登录后阅读全文，登录可获得更多权益</article>';
      expect(cwmWebLoggedInFromHtml(page), isTrue);
    });

    test('连页头 login-info 都没有时给不出结论（返回 null）', () {
      expect(cwmWebLoggedInFromHtml(''), isNull);
      expect(cwmWebLoggedInFromHtml('<html><body>风控页</body></html>'), isNull);
    });
  });

  group('Dart 通道没有 Cookie 时不报「未登录」', () {
    test('空 Cookie 判成 unsupported，让调用方换浏览器通道', () async {
      // 站点会话票据是 HttpOnly，网页登录后它只活在 WebView 里，
      // 从来进不了 SourceCookies。这里若报 notLoggedIn，
      // 适配器会判定「账号问题，换通道也没用」而直接短路，
      // 浏览器通道永远轮不到 → 付费章一直报「需要登录」。
      final r = await cwmImageViaDart('107297359', cookie: '');
      expect(r.failure, CwmImageFailure.unsupported);
      expect(r.ok, isFalse);
    });

    test('缺章号判成 unsupported', () async {
      final r = await cwmImageViaDart('', cookie: 'a=1');
      expect(r.failure, CwmImageFailure.unsupported);
    });
  });
}