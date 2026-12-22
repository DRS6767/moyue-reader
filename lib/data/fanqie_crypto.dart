import 'dart:convert' show base64Decode, base64Encode, jsonEncode, utf8;
import 'dart:io' show gzip;
import 'dart:math' show Random;
import 'dart:typed_data' show Uint8List;

import 'package:crypto/crypto.dart' as crypto;

import '../core/cipher_native.dart' as cn;
import '../core/codec_native.dart' as codec_native;
import 'fanqie_markup_native.dart';
import 'fanqie_tables.dart' show FqTables;

/// Byte/hash/encoding primitives used by the Fanqie signing layer.
class FqBytes {
  FqBytes._();

  /// JS `encodeQuery`: RFC-3986-ish component encoding with an explicit
  /// unreserved set that differs from Dart's `Uri.encodeComponent`.
  static String encodeQuery(List<List<String>> pairs) {
    final sb = StringBuffer();
    for (var i = 0; i < pairs.length; i++) {
      if (i > 0) sb.write('&');
      sb.write(_encodeComponent(pairs[i][0]));
      sb.write('=');
      sb.write(_encodeComponent(pairs[i][1]));
    }
    return sb.toString();
  }

  static bool _isUnreserved(int c) =>
      (c >= 0x41 && c <= 0x5a) ||
      (c >= 0x61 && c <= 0x7a) ||
      (c >= 0x30 && c <= 0x39) ||
      c == 0x2d || // -
      c == 0x5f || // _
      c == 0x2e || // .
      c == 0x21 || // !
      c == 0x7e || // ~
      c == 0x2a || // *
      c == 0x27 || // '
      c == 0x28 || // (
      c == 0x29; // )

  static String _encodeComponent(String value) {
    final bytes = utf8.encode(value);
    final sb = StringBuffer();
    for (final c in bytes) {
      if (_isUnreserved(c)) {
        sb.writeCharCode(c);
      } else {
        sb.write('%');
        sb.write(c.toRadixString(16).toUpperCase().padLeft(2, '0'));
      }
    }
    return sb.toString();
  }

  static Uint8List md5(List<int> data) =>
      Uint8List.fromList(crypto.md5.convert(data).bytes);

  static Uint8List sha512(List<int> data) =>
      Uint8List.fromList(_sha512.convert(data).bytes);

  // Imported under a prefix so the static methods above do not shadow it.
  static final crypto.Hash _sha512 = crypto.sha512;

  static Uint8List gzipEncode(List<int> data) =>
      Uint8List.fromList(gzip.encode(data));

  static Uint8List gzipDecode(List<int> data) =>
      codec_native.nativeGzipDecompress(data) ??
      Uint8List.fromList(gzip.decode(data));

  /// Standard AES-128/192/256 CBC. [pad] controls PKCS#7 padding.
  static Uint8List aesCbcEncrypt(
    List<int> plain,
    List<int> key,
    List<int> iv, {
    bool pad = true,
  }) {
    // 原生优先（仅默认补齐语义）；结果与 Dart 逐字节一致。
    if (pad) {
      final fast = cn.nativeAesCbcEncrypt(
        Uint8List.fromList(key),
        Uint8List.fromList(iv),
        Uint8List.fromList(plain),
      );
      if (fast != null) return fast;
    }
    final aes = _StdAES(key);
    final data = List<int>.from(plain);
    if (pad) {
      final p = 16 - (data.length % 16);
      data.addAll(List<int>.filled(p, p));
    }
    if (data.isEmpty || data.length % 16 != 0) {
      throw ArgumentError(
        'AES-CBC input must be a non-empty multiple of 16 when pad=false',
      );
    }
    final out = <int>[];
    var previous = List<int>.from(iv);
    for (var off = 0; off < data.length; off += 16) {
      final block = data.sublist(off, off + 16);
      final xored = List<int>.generate(16, (i) => block[i] ^ previous[i]);
      final enc = aes.encryptBlock(xored);
      out.addAll(enc);
      previous = enc;
    }
    return Uint8List.fromList(out);
  }

  static Uint8List aesCbcDecrypt(
    List<int> cipher,
    List<int> key,
    List<int> iv, {
    bool unpad = true,
  }) {
    // 原生优先：AES 是本章最贵的纯计算（实测 2.66ms/KB，一章 16KB 要
    // 42.5ms 卡在主 isolate），Rust 版约 0.064ms/KB。结果逐字节一致
    // （387 条 golden 验证过，含 Dart 式宽松去填充）。
    // 只有 `unpad: true` 时走原生 —— 原生实现的就是"默认去填充"语义；
    // `unpad: false`（ttEncrypt 内部用）没有调用点走这里，但仍保守回落 Dart。
    if (unpad) {
      final fast = cn.nativeAesCbcDecrypt(
        Uint8List.fromList(key),
        Uint8List.fromList(iv),
        Uint8List.fromList(cipher),
      );
      if (fast != null) return fast;
    }
    final aes = _StdAES(key);
    if (cipher.isEmpty || cipher.length % 16 != 0) {
      throw ArgumentError('AES-CBC input must be a non-empty multiple of 16');
    }
    final out = <int>[];
    var previous = List<int>.from(iv);
    for (var off = 0; off < cipher.length; off += 16) {
      final block = cipher.sublist(off, off + 16);
      final dec = aes.decryptBlock(block);
      out.addAll(List<int>.generate(16, (i) => dec[i] ^ previous[i]));
      previous = block;
    }
    if (unpad && out.isNotEmpty) {
      final p = out.last;
      if (p > 0 && p <= 16 && p <= out.length) {
        out.length = out.length - p;
      }
    }
    return Uint8List.fromList(out);
  }

  /// protocol/ttEncrypt.js: SHA-512 derived key/IV, manual PKCS#7, AES-128-CBC.
  static Uint8List ttEncrypt(List<int> input) {
    final prefix = FqTables.ttEncryptPrefixBytes();
    final prefixHash = _sha512.convert(prefix).bytes;
    final keyIv = _sha512.convert(<int>[
      ...prefixHash,
      ...FqTables.ttEncryptConstantBytes(),
    ]).bytes;
    final digest = _sha512.convert(input).bytes;
    final plain = <int>[...digest, ...input];
    final padding = 16 - (plain.length % 16);
    final padded = <int>[...plain, ...List<int>.filled(padding, padding)];
    final encrypted = aesCbcEncrypt(
      padded,
      keyIv.sublist(0, 16),
      keyIv.sublist(16, 32),
      pad: false,
    );
    return Uint8List.fromList(<int>[
      0x74,
      0x63,
      0x05,
      0x10,
      0x00,
      0x00,
      ...prefix,
      ...encrypted,
    ]);
  }

  static String base64(List<int> bytes) => base64Encode(bytes);

  static Uint8List fromBase64(String s) =>
      codec_native.nativeBase64Decode(s) ?? Uint8List.fromList(base64Decode(s));

  static Uint8List fromHex(String s) {
    final out = <int>[];
    for (var i = 0; i + 1 < s.length; i += 2) {
      out.add(
        (_hexNibble(s.codeUnitAt(i)) << 4) | _hexNibble(s.codeUnitAt(i + 1)),
      );
    }
    return Uint8List.fromList(out);
  }

  /// Lowercase hex, matching Node `Buffer.toString("hex")`.
  static String hex(List<int> bytes) {
    const digits = '0123456789abcdef';
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(digits[(b >> 4) & 0xf]);
      sb.write(digits[b & 0xf]);
    }
    return sb.toString();
  }

  static int _hexNibble(int c) {
    if (c >= 0x30 && c <= 0x39) return c - 0x30;
    if (c >= 0x41 && c <= 0x46) return c - 0x41 + 10;
    if (c >= 0x61 && c <= 0x66) return c - 0x61 + 10;
    return 0;
  }

  static int u32(int v) => v & 0xffffffff;

  static int rol32(int v, int n) {
    final c = n & 31;
    final x = v & 0xffffffff;
    if (c == 0) return x;
    return ((x << c) | (x >> (32 - c))) & 0xffffffff;
  }

  static int ror32(int v, int n) {
    final c = n & 31;
    final x = v & 0xffffffff;
    if (c == 0) return x;
    return ((x >> c) | (x << (32 - c))) & 0xffffffff;
  }
}

/// Standard SM3 (GM/T 0004-2012), ported from sign/sm3.js.
class FqSm3 {
  FqSm3._();

  static Uint8List hash(List<int> msg) {
    // 原生优先。SM3 单次只有 0.24ms，收益不如 AES 明显，但它和 AES 共用
    // 一个 .so，顺手接上：请求签名路径（fanqie_sign）会连着算好几次。
    final fast = cn.nativeSm3(Uint8List.fromList(msg));
    if (fast != null) return fast;
    final h = <int>[
      0x7380166f,
      0x4914b2b9,
      0x172442d7,
      0xda8a0600,
      0xa96f30bc,
      0x163138aa,
      0xe38dee4d,
      0xb0fb0e4e,
    ];
    final padded = _pad(msg);
    final w = List<int>.filled(68, 0);
    final wp = List<int>.filled(64, 0);
    for (var off = 0; off < padded.length; off += 64) {
      for (var i = 0; i < 16; i++) {
        w[i] = _readU32BE(padded, off + i * 4);
      }
      for (var j = 16; j < 68; j++) {
        final x =
            (w[j - 16] ^ w[j - 9] ^ FqBytes.rol32(w[j - 3], 15)) & 0xffffffff;
        w[j] = (_p1(x) ^ FqBytes.rol32(w[j - 13], 7) ^ w[j - 6]) & 0xffffffff;
      }
      for (var j = 0; j < 64; j++) {
        wp[j] = (w[j] ^ w[j + 4]) & 0xffffffff;
      }

      var a = h[0], b = h[1], c = h[2], d = h[3];
      var e = h[4], f = h[5], g = h[6], hh = h[7];
      for (var j = 0; j < 64; j++) {
        final tj = j < 16 ? 0x79cc4519 : 0x7a879d8a;
        final a12 = FqBytes.rol32(a, 12);
        final ss1 = FqBytes.rol32(
          (a12 + e + FqBytes.rol32(tj, j)) & 0xffffffff,
          7,
        );
        final ss2 = (ss1 ^ a12) & 0xffffffff;
        final tt1 = (_ff(j, a, b, c) + d + ss2 + wp[j]) & 0xffffffff;
        final tt2 = (_gg(j, e, f, g) + hh + ss1 + w[j]) & 0xffffffff;
        d = c;
        c = FqBytes.rol32(b, 9);
        b = a;
        a = tt1;
        hh = g;
        g = FqBytes.rol32(f, 19);
        f = e;
        e = _p0(tt2);
      }
      h[0] ^= a;
      h[1] ^= b;
      h[2] ^= c;
      h[3] ^= d;
      h[4] ^= e;
      h[5] ^= f;
      h[6] ^= g;
      h[7] ^= hh;
      for (var i = 0; i < 8; i++) {
        h[i] &= 0xffffffff;
      }
    }
    final out = List<int>.filled(32, 0);
    for (var i = 0; i < 8; i++) {
      _writeU32BE(out, h[i], i * 4);
    }
    return Uint8List.fromList(out);
  }

  static List<int> _pad(List<int> msg) {
    final bitLen = BigInt.from(msg.length) * BigInt.from(8);
    final out = <int>[...msg, 0x80];
    while ((out.length + 8) % 64 != 0) {
      out.add(0);
    }
    final lenb = List<int>.filled(8, 0);
    final v = bitLen & BigInt.parse('0xffffffffffffffff');
    for (var i = 0; i < 8; i++) {
      lenb[7 - i] = ((v >> (8 * i)) & BigInt.from(0xff)).toInt();
    }
    return <int>[...out, ...lenb];
  }

  static int _ff(int j, int x, int y, int z) => j < 16
      ? (x ^ y ^ z) & 0xffffffff
      : ((x & y) | (x & z) | (y & z)) & 0xffffffff;

  static int _gg(int j, int x, int y, int z) =>
      j < 16 ? (x ^ y ^ z) & 0xffffffff : ((x & y) | (~x & z)) & 0xffffffff;

  static int _p0(int x) =>
      (x ^ FqBytes.rol32(x, 9) ^ FqBytes.rol32(x, 17)) & 0xffffffff;

  static int _p1(int x) =>
      (x ^ FqBytes.rol32(x, 15) ^ FqBytes.rol32(x, 23)) & 0xffffffff;

  static int _readU32BE(List<int> b, int off) =>
      ((b[off] << 24) | (b[off + 1] << 16) | (b[off + 2] << 8) | b[off + 3]) &
      0xffffffff;

  static void _writeU32BE(List<int> b, int v, int off) {
    b[off] = (v >> 24) & 0xff;
    b[off + 1] = (v >> 16) & 0xff;
    b[off + 2] = (v >> 8) & 0xff;
    b[off + 3] = v & 0xff;
  }
}

/// Device identity helpers, ported from protocol/device.js + protocol/query.js.
class FqDevice {
  FqDevice._();

  static const Map<String, dynamic> _defaultDevice = <String, dynamic>{
    'brand': 'Xiaomi',
    'model': '23127PN0CC',
    'osVersion': '14',
    'osApi': 34,
    'build': 'UKQ1.230804.001',
    'resolution': '1200*2670',
    'dpi': 460,
    'channel': 'xiaomi_1967_64',
  };

  static final Random _rnd = Random.secure();

  static String _uuidV4() {
    final b = List<int>.generate(16, (_) => _rnd.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = FqBytes.hex(b);
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
        '${h.substring(16, 20)}-${h.substring(20)}';
  }

  static Map<String, dynamic> newInstallIdentity() {
    return <String, dynamic>{
      'cdid': _uuidV4(),
      'openudid': FqBytes.hex(List<int>.generate(8, (_) => _rnd.nextInt(256))),
      'clientudid': _uuidV4(),
      'oaid': _uuidV4(),
      'reqId': _uuidV4(),
    };
  }

  static Map<String, dynamic> resolveDevice([Map? device]) {
    final d = Map<String, dynamic>.from(_defaultDevice);
    if (device != null) {
      for (final entry in device.entries) {
        final v = entry.value;
        if (v != null && v != '') d[entry.key as String] = v;
      }
    }
    return d;
  }

  static String userAgent(Map device) {
    final d = resolveDevice(device);
    return 'com.dragon.read/61732 (Linux; U; Android ${d['osVersion']}; zh_CN; '
        '${d['model']}; Build/${d['build']}; '
        'Cronet/TTNetVersion:8d40f833 2026-03-03 QuicVersion:21ac1950 2025-11-18)';
  }

  static List<List<String>> queryPairs(Map identity) {
    final d = resolveDevice(identity['device'] as Map?);
    String s(dynamic v) => v == null ? '' : v.toString();
    return <List<String>>[
      <String>['iid', s(identity['installId'])],
      <String>['device_id', s(identity['deviceId'])],
      <String>['ac', 'wifi'],
      <String>['channel', s(d['channel'])],
      <String>['aid', FqTables.appID],
      <String>['app_name', 'novelapp'],
      <String>['cdid', s(identity['cdid'])],
      <String>['version_code', '61732'],
      <String>['version_name', '6.1.7.32'],
      <String>['device_platform', 'android'],
      <String>['os', 'android'],
      <String>['ssmix', 'a'],
      <String>['device_type', s(d['model'])],
      <String>['device_brand', s(d['brand'])],
      <String>['language', 'zh'],
      <String>['os_api', s(d['osApi'])],
      <String>['os_version', s(d['osVersion'])],
      <String>['manifest_version_code', '61732'],
      <String>['resolution', s(d['resolution'])],
      <String>['dpi', s(d['dpi'])],
      <String>['update_version_code', '61732'],
      <String>['host_abi', 'arm64-v8a'],
      <String>['dragon_device_type', 'phone'],
      <String>['pv_player', '61732'],
      <String>['compliance_status', '0'],
      <String>['need_personal_recommend', '1'],
      <String>['player_so_load', '1'],
      <String>['is_android_pad_screen', '0'],
      <String>['openudid', s(identity['openudid'])],
    ];
  }

  static String readingRequestId(int ticketMillis, int randomInt) =>
      '$ticketMillis-${randomInt.abs()}';
}

/// Device-register helpers, ported from protocol/register.js + crypt/book.js.
class FqRegister {
  FqRegister._();

  static const List<String> _headerOrder = <String>[
    'display_name',
    'update_version_code',
    'manifest_version_code',
    'app_version_minor',
    'aid',
    'channel',
    'package',
    'app_version',
    'version_code',
    'os',
    'os_version',
    'os_api',
    'device_model',
    'device_brand',
    'device_manufacturer',
    'cpu_abi',
    'language',
    'timezone',
    'access',
    'region',
    'tz_name',
    'tz_offset',
    'cdid',
    'openudid',
    'clientudid',
    'ipv6_list',
    'sim_serial_number',
    'oaid',
    'oaid_may_support',
    'req_id',
    'device_platform',
    'guest_mode',
    'is_system_app',
    'sdk_flavor',
    'device_id',
    'install_id',
  ];

  static String contentMd5(List<int> body) =>
      FqBytes.hex(FqBytes.md5(body)).toUpperCase();

  static Map<String, dynamic> _bootstrapOaid(dynamic id, int issuedAtMillis) {
    return <String, dynamic>{
      'req_id': id,
      'hw_id_version_code': '0',
      'take_ms': '6',
      'is_track_limited': 'false',
      'query_times': '1',
      'id': id,
      'time': issuedAtMillis.toString(),
    };
  }

  static Map<String, dynamic> _registerHeader(Map profile, int nowMillis) {
    final d = FqDevice.resolveDevice(profile['device'] as Map?);
    return <String, dynamic>{
      'display_name': '番茄免费小说',
      'update_version_code': 61732,
      'manifest_version_code': 61732,
      'app_version_minor': '6.1.7.32',
      'aid': 1967,
      'channel': d['channel'],
      'package': 'com.dragon.read',
      'app_version': '6.1.7.32',
      'version_code': 61732,
      'os': 'Android',
      'os_version': d['osVersion'],
      'os_api': d['osApi'],
      'device_model': d['model'],
      'device_brand': d['brand'],
      'device_manufacturer': d['brand'],
      'cpu_abi': 'arm64-v8a',
      'language': 'zh',
      'timezone': 8,
      'access': 'wifi',
      'region': 'CN',
      'tz_name': 'Asia/Shanghai',
      'tz_offset': 28800,
      'cdid': profile['cdid'],
      'openudid': profile['openudid'],
      'clientudid': profile['clientudid'],
      'ipv6_list': <dynamic>[],
      'sim_serial_number': <dynamic>[],
      'oaid': _bootstrapOaid(profile['oaid'], nowMillis - 200),
      'oaid_may_support': true,
      'req_id': profile['reqId'],
      'device_platform': 'android',
      'guest_mode': 0,
      'is_system_app': 0,
      'sdk_flavor': 'china',
      'device_id': '0',
      'install_id': '0',
    };
  }

  static String _orderedJson(
    Map<String, dynamic> values,
    List<String> preferred,
  ) {
    final keys = <String>[];
    final seen = <String>{};
    for (final k in preferred) {
      if (values.containsKey(k)) {
        keys.add(k);
        seen.add(k);
      }
    }
    final rest = values.keys.where((k) => !seen.contains(k)).toList()..sort();
    final all = <String>[...keys, ...rest];
    return '{${all.map((k) => '${jsonEncode(k)}:${jsonEncode(values[k])}').join(',')}}';
  }

  /// registerHeader + orderedJSON + gzip(level 6) + ttEncrypt.
  static List<int> buildBody(Map profile, int nowMillis) {
    final header = _registerHeader(profile, nowMillis);
    final copy = Map<String, dynamic>.from(header);
    copy.putIfAbsent('ipv6_list', () => <dynamic>[]);
    copy.putIfAbsent('sim_serial_number', () => <dynamic>[]);
    final plain = utf8.encode(
      '{"magic_tag":"ss_app_log","header":${_orderedJson(copy, _headerOrder)},'
      '"_gen_time":$nowMillis}',
    );
    return FqBytes.ttEncrypt(FqBytes.gzipEncode(plain));
  }

  static List<int> _le64(dynamic value) {
    var v = value is BigInt ? value : BigInt.parse(value.toString());
    v &= (BigInt.one << 64) - BigInt.one;
    return List<int>.generate(
      8,
      (i) => ((v >> (8 * i)) & BigInt.from(0xff)).toInt(),
    );
  }

  static List<int> _pad16Utf8(String s) {
    var t = s;
    while (t.length < 16) {
      t += '0';
    }
    if (t.length > 16) t = t.substring(0, 16);
    return utf8.encode(t);
  }

  static List<int> _hexToKey(String s) {
    final raw = FqBytes.fromHex(s);
    if (raw.length == 16 || raw.length == 32) return raw;
    return _pad16Utf8(s).sublist(0, 16);
  }

  /// Base64( iv(16 ascii) || AES-CBC( LE64(deviceId) || LE64(userId) ) ).
  /// Fixed register key; IV is random 16 ascii chars and is embedded in output.
  static String buildKeyContent(String deviceId, String userId) {
    final plain = <int>[..._le64(deviceId), ..._le64(userId)];
    final ivStr = FqDevice._uuidV4().substring(0, 16);
    final ct = FqBytes.aesCbcEncrypt(
      plain,
      FqTables.registerKeyBytes(),
      utf8.encode(ivStr),
    );
    return base64Encode(<int>[...utf8.encode(ivStr), ...ct]);
  }

  /// Base64( iv(16 bytes) || AES-CBC(uppercase-hex content key) ).
  static String decryptKey(String keyB64) {
    final raw = FqBytes.fromBase64(keyB64);
    if (raw.length <= 16) throw ArgumentError('registerkey: key too short');
    final iv = raw.sublist(0, 16);
    final ct = raw.sublist(16);
    final plain = FqBytes.aesCbcDecrypt(ct, FqTables.registerKeyBytes(), iv);
    return FqBytes.hex(plain).toUpperCase();
  }
}

/// Chapter-content decryption and markup flattening, from crypt/book.js.
class FqBookCrypto {
  FqBookCrypto._();

  static String decryptChapterContent(
    String contentB64,
    String contentKeyHex,
    int compressStatus,
  ) {
    final raw = FqBytes.fromBase64(contentB64);
    if (raw.length <= 16) throw ArgumentError('chapter: content too short');
    final iv = raw.sublist(0, 16);
    final ct = raw.sublist(16);
    var plain = FqBytes.aesCbcDecrypt(
      ct,
      FqRegister._hexToKey(contentKeyHex),
      iv,
    );
    if (compressStatus == 1) {
      try {
        plain = FqBytes.gzipDecode(plain);
      } catch (_) {
        // Some chapters are not actually compressed.
      }
    }
    return utf8.decode(plain);
  }

  static const Map<String, String> _named = <String, String>{
    'amp': '&',
    'lt': '<',
    'gt': '>',
    'quot': '"',
    'apos': "'",
    'nbsp': ' ',
    'ldquo': '“',
    'rdquo': '”',
    'lsquo': '‘',
    'rsquo': '’',
    'hellip': '…',
    'mdash': '—',
    'ndash': '–',
    'middot': '·',
  };

  static final RegExp _entityRe = RegExp(
    r'&(?:#(\d{1,7})|#x([0-9a-f]{1,6})|([a-z]{2,8}));',
    caseSensitive: false,
  );

  static String decodeEntities(String s) {
    return s.replaceAllMapped(_entityRe, (m) {
      final name = m.group(3);
      if (name != null) return _named[name.toLowerCase()] ?? m.group(0)!;
      final dec = m.group(1);
      final hex = m.group(2);
      final code = dec != null ? int.parse(dec) : int.parse(hex!, radix: 16);
      if (code > 0 && code <= 0x10ffff) return _fromCodePoint(code);
      return m.group(0)!;
    });
  }

  static String _fromCodePoint(int cp) {
    if (cp <= 0xffff) return String.fromCharCode(cp);
    final v = cp - 0x10000;
    return String.fromCharCodes(<int>[
      0xd800 + (v >> 10),
      0xdc00 + (v & 0x3ff),
    ]);
  }

  static final RegExp _paragraphRe = RegExp(r'<p\b[^>]*>([\s\S]*?)</p>');
  static final RegExp _tagRe = RegExp(r'<[^>]+>');
  static final RegExp _newlinesRe = RegExp(r'\n+');

  static List<String> markupToText(String markup) {
    final fast = FanqieMarkupNative.markupToText(markup);
    if (fast != null) return fast;
    final paragraphs = <String>[];
    for (final m in _paragraphRe.allMatches(markup)) {
      final text = decodeEntities(m.group(1)!.replaceAll(_tagRe, '')).trim();
      if (text.isNotEmpty) paragraphs.add(text);
    }
    if (paragraphs.isEmpty) {
      final text = decodeEntities(markup.replaceAll(_tagRe, '')).trim();
      if (text.isNotEmpty) {
        paragraphs.addAll(text.split(_newlinesRe).where((p) => p.isNotEmpty));
      }
    }
    return paragraphs;
  }
}

/// Minimal standard AES block cipher (ECB primitive) used for CBC mode.
/// Supports 128/192/256-bit keys. Pure Dart, no platform dependencies.
class _StdAES {
  late final int _nr;
  late final List<List<int>> _roundKeys;

  _StdAES(List<int> key) {
    if (key.length != 16 && key.length != 24 && key.length != 32) {
      throw ArgumentError('AES key must be 16, 24 or 32 bytes');
    }
    final nk = key.length ~/ 4;
    _nr = nk + 6;
    final total = 4 * (_nr + 1);
    final w = List<List<int>>.generate(total, (_) => List<int>.filled(4, 0));
    for (var i = 0; i < nk; i++) {
      for (var j = 0; j < 4; j++) {
        w[i][j] = key[i * 4 + j];
      }
    }
    for (var i = nk; i < total; i++) {
      final temp = List<int>.from(w[i - 1]);
      if (i % nk == 0) {
        temp.add(temp.removeAt(0));
        for (var j = 0; j < 4; j++) {
          temp[j] = _sbox[temp[j]];
        }
        temp[0] ^= _rcon[(i ~/ nk) - 1];
      } else if (nk > 6 && i % nk == 4) {
        for (var j = 0; j < 4; j++) {
          temp[j] = _sbox[temp[j]];
        }
      }
      for (var j = 0; j < 4; j++) {
        w[i][j] = w[i - nk][j] ^ temp[j];
      }
    }
    _roundKeys = List<List<int>>.generate(_nr + 1, (r) {
      final k = <int>[];
      for (var c = 0; c < 4; c++) {
        k.addAll(w[4 * r + c]);
      }
      return k;
    });
  }

  List<int> encryptBlock(List<int> input) {
    final s = List<int>.from(input);
    _addRoundKey(s, 0);
    for (var round = 1; round < _nr; round++) {
      _subBytes(s, _sbox);
      _shiftRows(s, false);
      _mixColumns(s, false);
      _addRoundKey(s, round);
    }
    _subBytes(s, _sbox);
    _shiftRows(s, false);
    _addRoundKey(s, _nr);
    return s;
  }

  List<int> decryptBlock(List<int> input) {
    final s = List<int>.from(input);
    _addRoundKey(s, _nr);
    for (var round = _nr - 1; round >= 1; round--) {
      _shiftRows(s, true);
      _subBytes(s, _invSbox);
      _addRoundKey(s, round);
      _mixColumns(s, true);
    }
    _shiftRows(s, true);
    _subBytes(s, _invSbox);
    _addRoundKey(s, 0);
    return s;
  }

  void _addRoundKey(List<int> s, int round) {
    final k = _roundKeys[round];
    for (var i = 0; i < 16; i++) {
      s[i] ^= k[i];
    }
  }

  static void _subBytes(List<int> s, List<int> box) {
    for (var i = 0; i < 16; i++) {
      s[i] = box[s[i]];
    }
  }

  static void _shiftRows(List<int> s, bool inverse) {
    final t = List<int>.from(s);
    for (var r = 1; r < 4; r++) {
      for (var c = 0; c < 4; c++) {
        final srcCol = inverse ? (c - r + 4) % 4 : (c + r) % 4;
        s[r + 4 * c] = t[r + 4 * srcCol];
      }
    }
  }

  static void _mixColumns(List<int> s, bool inverse) {
    for (var c = 0; c < 4; c++) {
      final i = 4 * c;
      final a0 = s[i], a1 = s[i + 1], a2 = s[i + 2], a3 = s[i + 3];
      if (!inverse) {
        s[i] = _gmul(a0, 2) ^ _gmul(a1, 3) ^ a2 ^ a3;
        s[i + 1] = a0 ^ _gmul(a1, 2) ^ _gmul(a2, 3) ^ a3;
        s[i + 2] = a0 ^ a1 ^ _gmul(a2, 2) ^ _gmul(a3, 3);
        s[i + 3] = _gmul(a0, 3) ^ a1 ^ a2 ^ _gmul(a3, 2);
      } else {
        s[i] = _gmul(a0, 14) ^ _gmul(a1, 11) ^ _gmul(a2, 13) ^ _gmul(a3, 9);
        s[i + 1] = _gmul(a0, 9) ^ _gmul(a1, 14) ^ _gmul(a2, 11) ^ _gmul(a3, 13);
        s[i + 2] = _gmul(a0, 13) ^ _gmul(a1, 9) ^ _gmul(a2, 14) ^ _gmul(a3, 11);
        s[i + 3] = _gmul(a0, 11) ^ _gmul(a1, 13) ^ _gmul(a2, 9) ^ _gmul(a3, 14);
      }
    }
  }

  static int _gmul(int a, int b) {
    var p = 0;
    var x = a;
    var y = b;
    for (var i = 0; i < 8; i++) {
      if ((y & 1) != 0) p ^= x;
      final hi = (x & 0x80) != 0;
      x = (x << 1) & 0xff;
      if (hi) x ^= 0x1b;
      y >>= 1;
    }
    return p;
  }

  static final List<int> _sbox = _parseHex(
    '637c777bf26b6fc53001672bfed7ab76'
    'ca82c97dfa5947f0add4a2af9ca472c0'
    'b7fd9326363ff7cc34a5e5f171d83115'
    '04c723c31896059a071280e2eb27b275'
    '09832c1a1b6e5aa0523bd6b329e32f84'
    '53d100ed20fcb15b6acbbe394a4c58cf'
    'd0efaafb434d338545f9027f503c9fa8'
    '51a3408f929d38f5bcb6da2110fff3d2'
    'cd0c13ec5f974417c4a77e3d645d1973'
    '60814fdc222a908846eeb814de5e0bdb'
    'e0323a0a4906245cc2d3ac629195e479'
    'e7c8376d8dd54ea96c56f4ea657aae08'
    'ba78252e1ca6b4c6e8dd741f4bbd8b8a'
    '703eb5664803f60e613557b986c11d9e'
    'e1f8981169d98e949b1e87e9ce5528df'
    '8ca1890dbfe6426841992d0fb054bb16',
  );

  static final List<int> _invSbox = _makeInvSbox();

  static List<int> _makeInvSbox() {
    final inv = List<int>.filled(256, 0);
    for (var i = 0; i < 256; i++) {
      inv[_sbox[i]] = i;
    }
    return inv;
  }

  static const List<int> _rcon = <int>[
    0x01,
    0x02,
    0x04,
    0x08,
    0x10,
    0x20,
    0x40,
    0x80,
    0x1b,
    0x36,
    0x6c,
    0xd8,
    0xab,
    0x4d,
    0x9a,
  ];

  static List<int> _parseHex(String s) {
    final out = <int>[];
    for (var i = 0; i < s.length; i += 2) {
      out.add((_nibble(s.codeUnitAt(i)) << 4) | _nibble(s.codeUnitAt(i + 1)));
    }
    return out;
  }

  static int _nibble(int c) {
    if (c >= 0x30 && c <= 0x39) return c - 0x30;
    if (c >= 0x61 && c <= 0x66) return c - 0x61 + 10;
    if (c >= 0x41 && c <= 0x46) return c - 0x41 + 10;
    return 0;
  }
}
