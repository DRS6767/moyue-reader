/// Dean Edwards `eval(function(p,a,c,k,e,d){...})` 压缩脚本的**只读还原**。
///
/// 动漫之家系（1kkk / dm5）的 `chapterfun.ashx` 返回的就是这种脚本，
/// 站点把它交给浏览器 `eval`。本文件不执行 JS，只做它内部那一步
/// 「把 base-36 短标识符替换回字典词」的文本变换，再从还原后的代码里
/// 提取图片数组。这样不需要 WebView、不需要 JS 引擎，也能离线单测。
library;

import '../js_packer_native.dart';

class JsPacker {
  JsPacker._();

  static const _alphabet = '0123456789abcdefghijklmnopqrstuvwxyz';

  static final RegExp _kTailRe = RegExp(
    r'''\}\('(.*?)',\s*(\d+)\s*,\s*(\d+)\s*,\s*'(.*?)'\.split\('\|'\)''',
    dotAll: true,
  );
  static final RegExp _kCidRe = RegExp(r'var\s+cid\s*=\s*(\d+)');
  static final RegExp _kArrRe = RegExp(
    r'var\s+\w+\s*=\s*\[([^\]]*)\]',
    dotAll: true,
  );
  static final RegExp _kPathRe = RegExp(r'''"([^"]+)"''');
  static final RegExp _kPixRe = RegExp(
    r'''var\s+pix\s*=\s*(["'])(.*?)\1''',
    dotAll: true,
  );
  static final RegExp _kKeyRe = RegExp(
    r'''var\s+key\s*=\s*(["'])(.*?)\1''',
    dotAll: true,
  );

  /// 返回还原后的 JS 源码；格式不符返回 null。
  static String? unpack(String script) {
    // 形如  }('模板',31,31,'词1|词2|...'.split('|'),0,{}))
    final tail = _kTailRe.firstMatch(script);
    if (tail == null) return null;
    // 模板本身是单引号 JS 字符串，里面的 \' / \" 是字符串转义；
    // 浏览器求值后是普通引号，这里做等价还原。
    var p = tail.group(1)!.replaceAll(r"\'", "'").replaceAll(r'\"', '"');
    final a = int.tryParse(tail.group(2)!) ?? 0;
    final c = int.tryParse(tail.group(3)!) ?? 0;
    if (a < 2 || c <= 0 || c > 4096) return null;
    final dict = tail.group(4)!;
    final native = JsPackerNative.expand(p, dict, a, c);
    if (native != null) return native;
    return _unpackDart(p, dict.split('|'), a, c);
  }

  static String _unpackDart(String p, List<String> k, int a, int c) {
    for (var i = c - 1; i >= 0; i--) {
      final word = (i < k.length && k[i].isNotEmpty) ? k[i] : _enc(i, a);
      final token = _enc(i, a);
      if (word == token) continue;
      p = _replaceWord(p, token, word);
    }
    return p;
  }

  /// ECMAScript `\b` 对 ASCII 单词字符（`[A-Za-z0-9_]`）的边界判定。
  static bool _isWordCode(int c) =>
      (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c == 95;

  /// 等价于 `p.replaceAllMapped(RegExp('\\b' + token + '\\b'), (_) => word)`，
  /// 但不再每轮现编正则：用 indexOf + 码元边界检查。token 全是 ASCII 字母数字。
  static String _replaceWord(String p, String token, String word) {
    final tlen = token.length;
    var search = 0;
    var start = 0;
    StringBuffer? sb;
    while (true) {
      final pos = p.indexOf(token, search);
      if (pos < 0) break;
      final end = pos + tlen;
      final beforeOk = pos == 0 || !_isWordCode(p.codeUnitAt(pos - 1));
      final afterOk = end >= p.length || !_isWordCode(p.codeUnitAt(end));
      if (beforeOk && afterOk) {
        sb ??= StringBuffer();
        sb.write(p.substring(start, pos));
        sb.write(word);
        start = end;
        search = end;
      } else {
        search = pos + 1;
      }
    }
    if (sb == null) return p;
    sb.write(p.substring(start));
    return sb.toString();
  }

  /// packer 的 e(c)：把 c 编成 a 进制、字母表为 [_alphabet] 的短串。
  static String _enc(int c, int a) {
    if (c < a) return _alphabet[c];
    return _enc(c ~/ a, a) + _alphabet[c % a];
  }

  /// 从还原后的 `dm5imagefun()` 里取图片地址。
  ///
  /// 展开结果近似：
  /// ```js
  /// var cid=578500; var key='...';
  /// var pix="https://.../578500";
  /// var pvalue=["/1_1242.jpg","/2_7839.jpg"];
  /// ... pvalue[i]=pix+pvalue[i]+'?cid=...&key=...'
  /// ```
  /// 这里直接按同样规则拼出绝对地址，不模拟循环。
  static List<String> imageUrls(String js) {
    final pix = _kPixRe.firstMatch(js)?.group(2);
    final key = _kKeyRe.firstMatch(js)?.group(2);
    final cid = _kCidRe.firstMatch(js)?.group(1) ?? '';
    final arr = _kArrRe.firstMatch(js)?.group(1);
    if (pix == null || arr == null) return const [];
    final paths = _kPathRe.allMatches(arr);
    final out = <String>[];
    for (final m in paths) {
      var path = m.group(1)!;
      if (!path.startsWith('/')) continue;
      final suffix = key == null
          ? (cid.isEmpty ? '' : '?cid=$cid')
          : '?cid=$cid&key=$key';
      out.add('$pix$path$suffix');
    }
    return out;
  }
}
