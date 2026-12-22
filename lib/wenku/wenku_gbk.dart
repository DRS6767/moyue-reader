/// GBK 编码工具：站点所有表单（登录 / 搜索）都要求 GBK 的
/// `application/x-www-form-urlencoded`。用 Dart 默认的 UTF-8 提交中文会登录失败
/// （服务端解出来是乱码），而且不报错，只是「登录后仍是未登录状态」。
///
/// 单独拆出来，是因为 [WenkuSession] 与 [WenkuBridge] 都要用，而两者已存在
/// 互相引用关系，放进任一方都会形成循环依赖。
library;

import 'package:fast_gbk/fast_gbk.dart';

/// GBK 编码的 form-urlencoded。
String gbkFormEncode(Map<String, String> fields) {
  final parts = <String>[];
  for (final e in fields.entries) {
    parts.add('${_pct(gbk.encode(e.key))}=${_pct(gbk.encode(e.value))}');
  }
  return parts.join('&');
}

String _pct(List<int> bytes) {
  final buf = StringBuffer();
  for (final b in bytes) {
    final safe =
        (b >= 0x30 && b <= 0x39) || // 0-9
        (b >= 0x41 && b <= 0x5A) || // A-Z
        (b >= 0x61 && b <= 0x7A) || // a-z
        b == 0x2D ||
        b == 0x5F ||
        b == 0x2E ||
        b == 0x7E;
    if (safe) {
      buf.writeCharCode(b);
    } else {
      buf.write('%${b.toRadixString(16).toUpperCase().padLeft(2, '0')}');
    }
  }
  return buf.toString();
}
