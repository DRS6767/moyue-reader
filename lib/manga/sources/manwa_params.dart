/// 漫蛙章节参数解密：Base64(16B IV + AES-128-CBC 密文) → JSON。
///
/// 密钥是页面脚本里的固定常量；这里集中收口，方便离线单测。
library;

import 'dart:convert';
import 'dart:typed_data';

import '../manga_models.dart';
import '../manga_source.dart';
import 'manwa_aes.dart';
import 'manwa_native.dart';

/// 页面参数里的固定 AES-128 密钥（hex）。
const String kManwaAesKeyHex = '355626526f52254a6640704a50796446';

final RegExp _kManwaParamsRe = RegExp(
  r'''var\s+params\s*=\s*(['"])(.*?)\1''',
  dotAll: true,
);
final RegExp _kManwaWsRe = RegExp(r'\s+');
final RegExp _kManwaTrailingSlashRe = RegExp(r'/+$');

final Uint8List _kManwaKey = Uint8List.fromList(<int>[
  for (var i = 0; i < kManwaAesKeyHex.length; i += 2)
    int.parse(kManwaAesKeyHex.substring(i, i + 2), radix: 16),
]);

/// 还原 JS 单/双引号字符串里对 Base64 的转义（斜杠、Unicode 转义、十六进制转义）。
String manwaUnescapeJsString(String raw) {
  if (!raw.contains('\\')) return raw;
  final out = StringBuffer();
  for (var i = 0; i < raw.length; i++) {
    final ch = raw.codeUnitAt(i);
    if (ch != 0x5c || i + 1 >= raw.length) {
      out.writeCharCode(ch);
      continue;
    }
    final n = raw[i + 1];
    if (n == '/') {
      out.write('/');
      i += 1;
    } else if (n == 'u' && i + 5 < raw.length) {
      final v = int.tryParse(raw.substring(i + 2, i + 6), radix: 16);
      if (v != null) {
        out.writeCharCode(v);
        i += 5;
      } else {
        out.write(n);
        i += 1;
      }
    } else if (n == 'x' && i + 3 < raw.length) {
      final v = int.tryParse(raw.substring(i + 2, i + 4), radix: 16);
      if (v != null) {
        out.writeCharCode(v);
        i += 3;
      } else {
        out.write(n);
        i += 1;
      }
    } else {
      out.write(n);
      i += 1;
    }
  }
  return out.toString();
}

/// 从章节页 HTML 提取 var params = '...' 的原始字符串；找不到返回 null。
String? extractManwaParams(String html) {
  final m = _kManwaParamsRe.firstMatch(html);
  return m?.group(2);
}

/// 解出章节 JSON 并组装图片绝对地址。
ManwaChapterPayload decryptManwaChapterHtml(
  String html, {
  String baseUrl = 'https://www.manwamh5.com',
}) {
  final nativeB64 = ManwaNative.cleanParams(html);
  final String b64;
  if (nativeB64 != null) {
    b64 = nativeB64;
  } else {
    final raw = extractManwaParams(html);
    if (raw == null || raw.isEmpty) {
      throw const MangaException(
        MangaErrorKind.parse,
        '漫蛙章节页没有找到图片参数，站点结构可能变了',
      );
    }
    b64 = manwaUnescapeJsString(raw).replaceAll(_kManwaWsRe, '');
  }
  final padded = b64 + '=' * ((4 - b64.length % 4) % 4);
  late final Uint8List bytes;
  try {
    bytes = base64Decode(padded);
  } catch (e) {
    throw MangaException(MangaErrorKind.parse, '漫蛙章节参数不是合法 Base64', '$e');
  }
  if (bytes.length < 32 || (bytes.length - 16) % 16 != 0) {
    throw MangaException(
      MangaErrorKind.parse,
      '漫蛙章节参数长度不对',
      '${bytes.length} bytes',
    );
  }
  final iv = Uint8List.sublistView(bytes, 0, 16);
  final cipher = Uint8List.sublistView(bytes, 16);
  late final Uint8List plain;
  try {
    plain = aes128CbcDecryptPkcs7(_kManwaKey, iv, cipher);
  } catch (e) {
    throw MangaException(MangaErrorKind.parse, '漫蛙章节图片参数解密失败', '$e');
  }
  late final Map<String, dynamic> data;
  try {
    data = asMap(jsonDecode(utf8.decode(plain)));
  } catch (e) {
    throw MangaException(MangaErrorKind.parse, '漫蛙章节参数不是合法 JSON', '$e');
  }
  final hosts = <String>[];
  if (data['images_hosts'] is List) {
    for (final h in data['images_hosts'] as List) {
      final t = asStr(h).trim();
      if (t.isNotEmpty) hosts.add(t);
    }
  }
  String resolve(String rawUrl) {
    var u = rawUrl.trim().replaceAll('&amp;', '&');
    if (u.isEmpty) return '';
    if (u.startsWith('//')) return 'https:$u';
    if (u.startsWith('http://') || u.startsWith('https://')) return u;
    if (u.startsWith('/')) return absoluteUrl(baseUrl, u);
    if (hosts.isNotEmpty) {
      return '${hosts.first.replaceAll(_kManwaTrailingSlashRe, '')}/$u';
    }
    return absoluteUrl(baseUrl, u);
  }

  final images = <String>[];
  final seen = <String>{};
  if (data['chapter_images'] is List) {
    for (final e in data['chapter_images'] as List) {
      final u = resolve(asStr(e));
      if (u.isNotEmpty && seen.add(u)) images.add(u);
    }
  }
  return ManwaChapterPayload(
    title: asStr(data['chapter_title']).trim(),
    comicName: asStr(data['comic_name']).trim(),
    images: images,
    noReferrer: data['no_referrer'] == true,
  );
}

class ManwaChapterPayload {
  final String title;
  final String comicName;
  final List<String> images;
  final bool noReferrer;

  const ManwaChapterPayload({
    required this.title,
    required this.comicName,
    required this.images,
    required this.noReferrer,
  });
}
