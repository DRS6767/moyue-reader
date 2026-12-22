/// 得间免费小说（掌阅 iReader 白牌）公开接口客户端。
///
/// 签名：参数按 key 排序拼 k=v&...（原值），RSA-SHA1 私钥签名后 Base64。
/// 私钥来自 APK libUiControl.so 内置的 PKCS8 私钥，仅用于本地计算签名。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'models.dart';

/// 得间签名私钥（PKCS8 DER，RSA-1024）。
const String _kDjKeyB64 =
    'MIICdQIBADANBgkqhkiG9w0BAQEFAASCAl8wggJbAgEAAoGBAMXGjyS3p+3AVnlBJe5VQ6tC9inh8tVBve4r+yBjC5HQD6th2n3tSyuNVYaNRAFSEq+OENwnwwhjbYUnjLWb+qZscB43K1+4/WlKdvfgwQVXm0ZQ2+jMBf+165UBEEuuWT2WqXeKkkUqPQta5lrt4eFfbo53JcOO4D5fDSGQS5bZAgMBAAECgYAor4I/AXEQXeLsKtTMxMmY77uIPi0gZdfWqUGOFhIJOw4eKZEzGp++I+MWPPVieCnT55vcTmm2zg13uP0fVykmukWqZszG/ZNpPKYleOqnZOqQj7O3au8Ywz18F/pqD++PsUzxRVeXxSOOwmjQ0D2Pe/9yutz62pyiFGAzDsaI6QJBAMn8DeBT3AtcWuONdiHL3yC4NkGJDdyBbMOaWyvrcvUUZr13uS9mZO6pLTN6v9tkmPUdvYxcPTJ9wdGR7NcNPDsCQQD6qluGI2VAlz4s5UoDnelFKrwDPeiruE3I6wsrasK6h37DsAE6OrQgx2dm4yH7ntJHUlJCZ5ay1EBNfEexgQv7AkA1r2vUwxVKY7q4nqHWa8SbgrrRAmePw0qwVreC3erJHyoLk+XBpnqPQKIF+8tAueU5yTTXOLD/WZOJazrDEf5/AkBpwG+Ggu5Xtrcbd8ynA/sDHElf0MGVmNbwOgFnWs42pa1cX6fU6ilOXvIH3TFcF6A9SMS9kThpz9QlHJaek4P7AkAavQillA/wnrha9GsK5UFmzmwNfkjLLW4psAUsXOsqFXWMoxTd0xWuSbuVOzERpbFMBl1VoZQmD9BLSVOTNe+v';

/// 得间免费小说来源标识（正版资料卡用）。
const String officialDejianSourceUrl = 'https://dj.palmestore.com';

const String _kDjHost = officialDejianSourceUrl;
final RegExp _kBookNameBracketsRe = RegExp(r'^《|》$');
final RegExp _kBrRe = RegExp(r'<br\s*/?>', caseSensitive: false);
final RegExp _kAnyTagRe = RegExp(r'<[^>]+>');
final RegExp _kBlankLinesRe = RegExp(r'\n{3,}');
const String _kDjUsr = 'a1b2c3d4e5f60718';
const String _kDjDev =
    'pc=10&p5=0&p7=abcdef0123456789&p9=1&p12=1&p16=Mi14&p21=wifi&p22=13'
    '&p25=25300056&p26=33&p28=00000000-0000-0000-0000-000000000000'
    '&p29=zy4248ba&p30=861234567890123&p31=31&p33=com.chaozh.iReader.dj'
    '&p34=Xiaomi&firm=Xiaomi';

/// 详情接口返回的书评。
class DjComment {
  const DjComment({
    required this.nick,
    required this.content,
    required this.vote,
    required this.likeNum,
    required this.replyNum,
    required this.time,
  });

  final String nick;
  final String content;

  /// 0~5 分。
  final double vote;
  final int likeNum;
  final int replyNum;
  final String time;
}

/// 详情接口返回的书籍信息。
class DjBookDetail {
  const DjBookDetail({
    required this.id,
    required this.name,
    required this.author,
    required this.cover,
    required this.intro,
    required this.tags,
    required this.attribute,
    required this.rating,
    required this.wordCount,
    required this.complete,
    required this.latestChapter,
    required this.voteNum,
    required this.scoreMark,
    required this.comments,
  });

  final String id;
  final String name;
  final String author;
  final String cover;
  final String intro;
  final List<String> tags;
  final String attribute;
  final double rating;
  final String wordCount;
  final String complete;
  final String latestChapter;
  final int voteNum;
  final String scoreMark;
  final List<DjComment> comments;
}

class DejianException implements Exception {
  DejianException(this.message);
  final String message;
  @override
  String toString() => message;
}

class DejianClient {
  DejianClient({http.Client? httpClient}) : _http = httpClient ?? http.Client();

  final http.Client _http;
  static BigInt? _n;
  static BigInt? _d;

  // ---------------------------------------------------------------------------
  // 签名
  // ---------------------------------------------------------------------------

  static BigInt _bytesToBigInt(List<int> b) {
    var r = BigInt.zero;
    for (final x in b) {
      r = (r << 8) | BigInt.from(x);
    }
    return r;
  }

  static List<int> _bigIntToBytes(BigInt v, int len) {
    final out = List<int>.filled(len, 0);
    var x = v;
    final mask = BigInt.from(0xff);
    for (var i = len - 1; i >= 0; i--) {
      out[i] = (x & mask).toInt();
      x = x >> 8;
    }
    return out;
  }

  static (int, Uint8List) _tlv(Uint8List b, int off) {
    final tag = b[off];
    var i = off + 1;
    var len = b[i++];
    if (len & 0x80 != 0) {
      final n = len & 0x7f;
      len = 0;
      for (var k = 0; k < n; k++) {
        len = (len << 8) | b[i++];
      }
    }
    final bytes = Uint8List.sublistView(b, i, i + len);
    return (tag, bytes);
  }

  static void _loadKey() {
    if (_n != null && _d != null) return;
    final der = base64Decode(_kDjKeyB64);
    // PKCS8: SEQ { version, algorithm, OCTET STRING(RSAPrivateKey) }
    final outer = _tlv(der, 0);
    final seq = outer.$2;
    var pos = 0;
    final version = _tlv(seq, pos);
    pos += 1 + _lenSize(seq, pos + 1) + version.$2.length;
    final alg = _tlv(seq, pos);
    pos += _tlvTotalSize(alg);
    final oct = _tlv(seq, pos);
    final pkcs1 = oct.$2;
    final inner = _tlv(pkcs1, 0).$2;
    var p = 0;
    final ints = <BigInt>[];
    while (p < inner.length && ints.length < 9) {
      final (tag, val) = _tlv(inner, p);
      if (tag == 0x02) ints.add(_bytesToBigInt(val));
      p += _tlvTotalSize((tag, val));
    }
    // ints: version, n, e, d, p, q, dp, dq, qinv
    _n = ints[1];
    _d = ints[3];
  }

  static int _lenSize(Uint8List b, int off) {
    final l = b[off];
    return l & 0x80 != 0 ? 1 + (l & 0x7f) : 1;
  }

  static int _tlvTotalSize((int, Uint8List) t) {
    final len = t.$2.length;
    final lBytes = len < 0x80 ? 1 : len < 0x100 ? 2 : len < 0x10000 ? 3 : 4;
    return 1 + lBytes + len;
  }

  static String _rsaSign(String data) {
    _loadKey();
    final digest = sha1.convert(utf8.encode(data)).bytes;
    const prefix = <int>[
      0x30, 0x21, 0x30, 0x09, 0x06, 0x05, 0x2b, 0x0e, 0x03, 0x02, 0x1a,
      0x05, 0x00, 0x04, 0x14,
    ];
    const k = 128;
    final tLen = prefix.length + digest.length;
    final em = Uint8List(k);
    em[0] = 0x00;
    em[1] = 0x01;
    final psEnd = k - tLen - 1;
    for (var i = 2; i < psEnd; i++) {
      em[i] = 0xff;
    }
    em[psEnd] = 0x00;
    em.setRange(psEnd + 1, psEnd + 1 + prefix.length, prefix);
    em.setRange(psEnd + 1 + prefix.length, k, digest);
    final m = _bytesToBigInt(em);
    final s = m.modPow(_d!, _n!);
    return base64Encode(_bigIntToBytes(s, k));
  }

  static String _sorted(Map<String, String> m) {
    final keys = m.keys
        .where((k) => k.isNotEmpty && m[k] != null && m[k]!.isNotEmpty)
        .toList()
      ..sort();
    return keys.map((k) => '$k=${m[k]}').join('&');
  }

  /// 生成带 timestamp + sign 的 query（参数值 URL 编码）。
  static String signedQuery(Map<String, String> params) {
    final m = <String, String>{
      'usr': _kDjUsr,
      'p2': '124298',
      'p3': '25300056',
      'p4': '501656',
      ...params,
      'timestamp': '${DateTime.now().millisecondsSinceEpoch}',
    };
    final sign = _rsaSign(_sorted(m));
    m['sign'] = sign;
    return m.keys
        .map((k) => '$k=${Uri.encodeComponent(m[k]!)}')
        .join('&');
  }

  // ---------------------------------------------------------------------------
  // 接口
  // ---------------------------------------------------------------------------

  Map<String, dynamic> _decode(http.Response res) {
    if (res.statusCode != 200) {
      throw DejianException('得间接口 HTTP ${res.statusCode}');
    }
    final obj = jsonDecode(utf8.decode(res.bodyBytes));
    if (obj is! Map) throw DejianException('得间接口返回格式异常');
    final m = obj.cast<String, dynamic>();
    final code = m['code'];
    if (code is num && code != 0) {
      throw DejianException('得间接口错误 $code: ${m['msg'] ?? ''}');
    }
    return m;
  }

  /// 搜书（返回可直接用于正版匹配的 Book 列表）。
  Future<List<Book>> search(String keyword) async {
    final q = signedQuery(<String, String>{'word': keyword});
    final url = Uri.parse(
      '$_kDjHost/zybk/api/search/freeapp/book?$q'
      '&type=book,listen&pageSize=20&p33=com.chaozh.iReader.dj&currentPage=1'
      '&pluginName=pluginweb_djsearch&pluginVersion=920.0',
    );
    final res = await _http
        .get(url, headers: const {'User-Agent': 'okhttp/3.12.1'})
        .timeout(const Duration(seconds: 12));
    final m = _decode(res);
    final body = m['body'];
    if (body is! Map) return const [];
    final book = body['book'];
    if (book is! Map) return const [];
    final datas = book['datas'];
    if (datas is! List) return const [];
    final out = <Book>[];
    for (final e in datas) {
      if (e is! Map) continue;
      final info = e['data_info'];
      if (info is! Map) continue;
      final id = '${info['bookId'] ?? ''}'.trim();
      var name = '${info['bookName'] ?? ''}'.trim();
      name = name.replaceAll(_kBookNameBracketsRe, '').trim();
      if (id.isEmpty || name.isEmpty) continue;
      final rating = info['bookRating'];
      final tags = info['tagList'];
      out.add(
        Book(
          name: name,
          author: '${info['bookAuthor'] ?? ''}'.trim(),
          coverUrl: '${info['picUrl'] ?? ''}'.trim(),
          intro: '${info['bookDescription'] ?? ''}'.trim(),
          kind: tags is List
              ? tags.whereType<String>().take(2).join(' ')
              : '',
          status: info['completeState'] == 'Y' ? '完结' : '连载中',
          rating: rating == null ? '' : '$rating',
          tags: tags is List
              ? tags.whereType<String>().join(',')
              : '',
          bookUrl: '$_kDjHost/book/$id',
          sourceUrl: officialDejianSourceUrl,
          sourceName: '得间免费小说',
        ),
      );
    }
    return out;
  }

  /// 书籍详情（评分、人气、内嵌书评）。
  Future<DjBookDetail> detail(String bid) async {
    final signed = signedQuery(<String, String>{'bid': bid});
    final url = Uri.parse(
      '$_kDjHost/zybk/api/detail/index?bid=$bid&source=detail&$signed&$_kDjDev',
    );
    final res = await _http
        .get(url, headers: const {'User-Agent': 'okhttp/3.12.1'})
        .timeout(const Duration(seconds: 12));
    final m = _decode(res);
    final body = m['body'];
    if (body is! Map) throw DejianException('得间详情为空');
    final info = (body['bookInfo'] as Map?)?.cast<String, dynamic>() ?? {};
    final attr = (info['attribute'] as Map?)?.cast<String, dynamic>() ?? {};
    final chapter = (body['chaperInfo'] as Map?)?.cast<String, dynamic>() ?? {};
    final commentsRaw = body['commentList'];
    final clist = commentsRaw is Map && commentsRaw['list'] is List
        ? commentsRaw['list'] as List
        : const [];
    final comments = <DjComment>[];
    for (final c in clist) {
      if (c is! Map) continue;
      final content = _plainText('${c['content'] ?? ''}');
      if (content.isEmpty) continue;
      comments.add(
        DjComment(
          nick: '${c['nick'] ?? c['name'] ?? '书友'}'.trim(),
          content: content,
          vote: (c['vote'] is num) ? (c['vote'] as num).toDouble() : 0,
          likeNum: (c['likeNum'] is num) ? (c['likeNum'] as num).toInt() : 0,
          replyNum: (c['replyNum'] is num)
              ? (c['replyNum'] as num).toInt()
              : 0,
          time: '${c['ts'] ?? ''}'.trim(),
        ),
      );
      if (comments.length >= 20) break;
    }
    final tags = <String>[];
    for (final k in ['categorys', 'subCategory', 'tagInfo']) {
      final v = info[k];
      if (v is String && v.trim().isNotEmpty) tags.add(v.trim());
    }
    final tagList = info['tagList'];
    if (tagList is List) {
      for (final t in tagList) {
        if (t is String && t.trim().isNotEmpty) tags.add(t.trim());
      }
    }
    return DjBookDetail(
      id: '${info['bookId'] ?? bid}',
      name: '${info['bookName'] ?? ''}'.trim().replaceAll(_kBookNameBracketsRe, ''),
      author: '${info['author'] ?? ''}'.trim(),
      cover: '${info['picUrl'] ?? ''}'.trim(),
      intro: _plainText('${info['desc'] ?? ''}').trim(),
      tags: tags,
      attribute: 'star=${attr['star'] ?? ''} total=${attr['voteNum'] ?? info['voteNum'] ?? 0}',
      rating: attr['star'] is num ? (attr['star'] as num).toDouble() : 0,
      wordCount: '${info['wordCount'] ?? info['wordNum'] ?? ''}'.trim(),
      complete: info['completeState'] == 'Y' ? '完结' : '连载中',
      latestChapter: '${chapter['chapterName'] ?? ''}'.trim(),
      voteNum: (info['voteNum'] is num)
          ? (info['voteNum'] as num).toInt()
          : (attr['popularityNum'] is num ? (attr['popularityNum'] as num).toInt() : 0),
      scoreMark: '${attr['scoreMark'] ?? ''}'.trim(),
      comments: comments,
    );
  }

  static String _plainText(String raw) {
    var s = raw
        .replaceAll(_kBrRe, '\n')
        .replaceAll(_kAnyTagRe, '')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"');
    s = s.replaceAll(_kBlankLinesRe, '\n\n');
    return s.trim();
  }
}
