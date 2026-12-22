import 'dart:convert' show base64Encode, utf8;
import 'dart:math' show Random;
import 'dart:typed_data' show ByteData, Endian, Uint8List;

import 'fanqie_crypto.dart' show FqBytes, FqSm3;
import 'fanqie_sign_native.dart' as fq_native;
import 'fanqie_tables.dart' show FqTables;

/// Result of signing a request: the encoded query string and all headers.
class FqSignedRequest {
  final String query;
  final Map<String, String> headers;

  FqSignedRequest(this.query, this.headers);
}

/// Port of the reference `sign/request.js` (plus gorgon/helios/medusa/f13).
class FqSign {
  FqSign._();

  static final Random _random = Random.secure();

  static Map<String, int> drawEntropy(int nowMillis) {
    final buf = List<int>.generate(16, (_) => _random.nextInt(256));
    final n = _readU64LE(buf, 0);
    return <String, int>{
      'EnvLaunch': 100 + (n % BigInt.from(21)).toInt(),
      'EnvPID': 10001 + (_readU16LE(buf, 8) % 2000),
      'NowSecs': nowMillis ~/ 1000,
      'MessageRandom': _readU32LE(buf, 0) & 0xffffffff,
      'Random': _readU32LE(buf, 4) & 0xffffffff,
      'PackedRandom': _readU32LE(buf, 8) & 0xffffffff,
      'GorgonRandom': _readU16LE(buf, 12),
      'HeliosRandom': _readU32LE(buf, 12) & 0xffffffff,
    };
  }

  static Map<String, int> _copyEntropy(Map<String, int>? entropy) {
    final src = entropy ?? drawEntropy(0);
    return <String, int>{
      'EnvLaunch': src['EnvLaunch'] ?? 0,
      'EnvPID': src['EnvPID'] ?? 0,
      'NowSecs': src['NowSecs'] ?? 0,
      'MessageRandom': src['MessageRandom'] ?? 0,
      'Random': src['Random'] ?? 0,
      'PackedRandom': src['PackedRandom'] ?? 0,
      'GorgonRandom': src['GorgonRandom'] ?? 0,
      'HeliosRandom': src['HeliosRandom'] ?? 0,
    };
  }

  static FqSignedRequest signRequest({
    required String path,
    required List<List<String>> pairs,
    required int nowMillis,
    required String deviceId,
    required String versionName,
    List<int>? body,
    Map<String, int>? entropy,
  }) {
    final ent = entropy == null
        ? drawEntropy(nowMillis)
        : _copyEntropy(entropy);
    // 原生优先：整套 query/分支/gorgon/helios/medusa 一次 FFI 算完；
    // 非 Android / so 未加载 / 失败返回 null，下面走原 Dart 实现。
    final native = fq_native.FqSignNative.signRequest(
      path: path,
      pairs: pairs,
      nowMillis: nowMillis,
      deviceId: deviceId,
      versionName: versionName,
      body: body,
      entropy: ent,
    );
    if (native != null) {
      final headers = <String, String>{
        'Accept': 'application/json; charset=utf-8,application/x-protobuf',
        'x-xs-from-web': '0',
        'x-ss-req-ticket': native.ticket,
        'x-tt-request-tag': 't=0;n=0',
        'sdk-version': '2',
        'passport-sdk-version': '50561',
        'x-vc-bdturing-sdk-version': '3.7.2.cn',
        'x-khronos': native.khronos,
        'x-ladon': native.ladon,
        'x-argus': native.argus,
        'x-gorgon': native.gorgon,
        'x-helios': native.helios,
        'x-medusa': native.medusa,
        'x-tt-dt': '',
      };
      if (body != null) {
        headers['Content-Type'] = 'application/json; charset=UTF-8';
        headers['x-ss-stub'] = native.stub;
      }
      return FqSignedRequest(native.query, headers);
    }
    return _signRequestDart(
      path: path,
      pairs: pairs,
      nowMillis: nowMillis,
      deviceId: deviceId,
      versionName: versionName,
      body: body,
      ent: ent,
    );
  }

  /// 纯 Dart 实现：与 Rust `sign_impl` 逐字节等价，原生不可用时回落。
  static FqSignedRequest _signRequestDart({
    required String path,
    required List<List<String>> pairs,
    required int nowMillis,
    required String deviceId,
    required String versionName,
    required List<int>? body,
    required Map<String, int> ent,
  }) {
    final hasBody = body != null;
    List<int> bodyMd5 = List<int>.filled(16, 0);
    if (hasBody) bodyMd5 = FqBytes.md5(body);

    final base = BigInt.from(nowMillis);
    var query = '';
    var ticket = BigInt.zero;
    var khronos = 0;
    for (
      var offset = BigInt.zero;
      offset < BigInt.from(32);
      offset += BigInt.one
    ) {
      ticket = base + offset;
      khronos = (ticket ~/ BigInt.from(1000)).toInt() & 0xffffffff;
      final withTicket = pairs.map((p) => <String>[p[0], p[1]]).toList();
      withTicket.add(<String>['ts', khronos.toString()]);
      withTicket.add(<String>['_rticket', ticket.toString()]);
      query = FqBytes.encodeQuery(withTicket);
      final sum = FqSm3.hash(utf8.encode(query));
      if (_branchOf(sum, bodyMd5, _le32(khronos)) != 1) break;
    }
    if (ent['NowSecs'] == 0) ent['NowSecs'] = khronos;

    final rawUrl = 'https://reading.snssdk.com$path?$query';
    final headers = <String, String>{
      'Accept': 'application/json; charset=utf-8,application/x-protobuf',
      'x-xs-from-web': '0',
      'x-ss-req-ticket': ticket.toString(),
      'x-tt-request-tag': 't=0;n=0',
      'sdk-version': '2',
      'passport-sdk-version': '50561',
      'x-vc-bdturing-sdk-version': '3.7.2.cn',
      'x-khronos': khronos.toString(),
      'x-ladon': FqBytes.base64(_be32(khronos)),
      'x-argus': FqBytes.base64(_le32(khronos)),
      'x-gorgon': _xGorgon(
        query,
        bodyMd5,
        khronos,
        ent['GorgonRandom']! & 0xffffffff,
      ),
      'x-helios': _assembleHelios(khronos, ent['HeliosRandom']! & 0xffffffff),
      'x-medusa': _assembleMedusa(rawUrl, bodyMd5, khronos, deviceId, versionName, ent),
      'x-tt-dt': '',
    };
    if (hasBody) {
      headers['Content-Type'] = 'application/json; charset=UTF-8';
      headers['x-ss-stub'] = FqBytes.hex(bodyMd5).toUpperCase();
    }
    return FqSignedRequest(query, headers);
  }

  /// Mirrors JS `signGET`: the search path is hard-coded regardless of intent.
  static FqSignedRequest get(
    List<List<String>> pairs, {
    required int nowMillis,
    required String deviceId,
    required String versionName,
    Map<String, int>? entropy,
  }) {
    return signRequest(
      path: '/reading/bookapi/search/tab/v',
      pairs: pairs,
      nowMillis: nowMillis,
      deviceId: deviceId,
      versionName: versionName,
      entropy: entropy,
    );
  }

  static FqSignedRequest post(
    String path,
    List<List<String>> pairs,
    List<int> body, {
    required int nowMillis,
    required String deviceId,
    required String versionName,
    Map<String, int>? entropy,
  }) {
    return signRequest(
      path: path,
      pairs: pairs,
      nowMillis: nowMillis,
      deviceId: deviceId,
      versionName: versionName,
      body: body,
      entropy: entropy,
    );
  }
}

// ---------------------------------------------------------------------------
// Primitive helpers (library-private).
// ---------------------------------------------------------------------------

final BigInt _mask64 = (BigInt.one << 64) - BigInt.one;

List<int> _le32(int value) {
  final v = value & 0xffffffff;
  return <int>[v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff];
}

List<int> _be32(int value) {
  final v = value & 0xffffffff;
  return <int>[(v >> 24) & 0xff, (v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff];
}

int _readU16LE(List<int> b, int off) => b[off] | (b[off + 1] << 8);

int _readU32LE(List<int> b, int off) =>
    (b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24)) &
    0xffffffff;

BigInt _readU64LE(List<int> b, int off) {
  var v = BigInt.zero;
  for (var i = 0; i < 8; i++) {
    v |= BigInt.from(b[off + i]) << (8 * i);
  }
  return v & _mask64;
}

BigInt _add64(BigInt a, BigInt b) => (a + b) & _mask64;

BigInt _ror64(BigInt value, int count) {
  final v = value & _mask64;
  final n = count & 63;
  if (n == 0) return v;
  return ((v >> n) | (v << (64 - n))) & _mask64;
}

int _bitReverse(int value) {
  var result = 0;
  for (var i = 0; i < 8; i++) {
    result = ((result << 1) | ((value >> i) & 1)) & 0xff;
  }
  return result;
}

BigInt _zigzag(BigInt value) {
  final left = (value << 1) & _mask64;
  final sign = value < BigInt.zero ? _mask64 : BigInt.zero;
  return left ^ sign;
}

List<int> _varint(BigInt value) {
  var v = value;
  final out = <int>[];
  while (v > BigInt.from(127)) {
    out.add(((v & BigInt.from(127)) | BigInt.from(128)).toInt());
    v >>= 7;
  }
  out.add(v.toInt());
  return out;
}

List<int> _protoKey(int tag, int wire) =>
    _varint(BigInt.from((tag << 3) | wire));

List<int> _protoBytes(int tag, List<int> body) {
  if (body.isEmpty) return <int>[];
  return <int>[
    ..._protoKey(tag, 2),
    ..._varint(BigInt.from(body.length)),
    ...body,
  ];
}

List<int> _protoString(int tag, String s) => _protoBytes(tag, utf8.encode(s));

List<int> _protoSInt(int tag, int value) => <int>[
  ..._protoKey(tag, 0),
  ..._varint(_zigzag(BigInt.from(value))),
];

List<int> _protoFloat(int tag, double value) {
  final bd = ByteData(4)..setFloat32(0, value, Endian.little);
  return <int>[..._protoKey(tag, 5), ...bd.buffer.asUint8List()];
}

int _getIV(int iv, List<int> data) {
  var value = iv & 0xffffffff;
  for (var i = 0; i < data.length; i++) {
    final b = data[i];
    if ((i & 1) == 0) {
      value = ((value >> 4) ^ value ^ (value << 6) ^ b) & 0xffffffff;
      continue;
    }
    final inner = ((value >> 7) ^ value ^ (b | (value << 12))) & 0xffffffff;
    value = (~inner) & 0xffffffff;
  }
  return value & 0xffffffff;
}

int _sumMD5(List<int> data) {
  var check = 0x20220420;
  for (var i = 0; i < 12; i++) {
    late final int temp;
    if ((i & 1) == 0) {
      temp = ((check >> 3) ^ check) & 0xffffffff;
      check = (data[i] ^ (check << 7)) & 0xffffffff;
    } else {
      temp = ((check >> 5) ^ check) & 0xffffffff;
      check = (~(data[i] | (check << 11))) & 0xffffffff;
    }
    check = (check ^ temp) & 0xffffffff;
  }
  return ((check | 4) ^ 0x01000000) & 0xffffffff;
}

int _branchOf(List<int> query, List<int> bodyMD5, List<int> ts) {
  var iv = _getIV(0x20230928, query);
  iv = _getIV(iv, bodyMD5);
  iv = _getIV(iv, ts);
  final low = iv & 15;
  return (low - (((low * 171) >> 9) * 3)) & 0xffffffff;
}

List<int> _expandWords(List<int> data) {
  final di = <int>[];
  for (var off = 0; off + 4 <= data.length; off += 4) {
    di.add(
      ((data[off] << 24) |
              (data[off + 1] << 16) |
              (data[off + 2] << 8) |
              data[off + 3]) &
          0xffffffff,
    );
  }
  var di0 = di[0];
  for (var i = 0; i < 112; i++) {
    final di1 = di[i + 1];
    final di14 = di[i + 14];
    final r1 =
        (FqBytes.rol32(di1, 14) ^ FqBytes.rol32(di1, 25) ^ (di1 >> 3)) &
        0xffffffff;
    final r2 =
        (FqBytes.rol32(di14, 13) ^ FqBytes.rol32(di14, 15) ^ (di14 >> 10)) &
        0xffffffff;
    di.add((di0 + di[i + 9] + r1 + r2) & 0xffffffff);
    di0 = di1;
  }
  return di;
}

List<int> _mixRounds(
  List<int> state,
  List<int> rounds,
  List<int> di,
  List<int> tt,
  int ivV1,
) {
  var s = List<int>.from(state);
  for (var i = 0; i < rounds[0]; i++) {
    final base = (ivV1 + i) & 0xffffffff;
    final w = di[base & 127];
    int idx(int k) => rounds[k];
    final n1 = (((s[idx(3)] ^ s[idx(4)]) & s[idx(1)]) ^ s[idx(3)]) & 0xffffffff;
    final n2 =
        (FqBytes.rol32(s[idx(1)], 26) ^
            FqBytes.rol32(s[idx(1)], 21) ^
            FqBytes.rol32(s[idx(1)], 7)) &
        0xffffffff;
    final n4 = (w + n1 + n2 + tt[base & 63] + s[idx(5)]) & 0xffffffff;
    final n5 =
        (FqBytes.rol32(s[idx(2)], 30) ^
            FqBytes.rol32(s[idx(2)], 19) ^
            FqBytes.rol32(s[idx(2)], 10)) &
        0xffffffff;
    final n6 =
        ((s[idx(2)] & s[idx(6)]) | ((s[idx(2)] | s[idx(6)]) & s[idx(7)])) &
        0xffffffff;
    final n7 = (n5 + n6) & 0xffffffff;
    final old = s[idx(9)];
    final last = s[s.length - 1];
    s = <int>[last, ...s.sublist(0, s.length - 1)];
    s[idx(10)] = (n7 + n4) & 0xffffffff;
    s[idx(8)] = (old + n4) & 0xffffffff;
  }
  return s;
}

List<int> _branch0F13(
  List<int> querySM3,
  List<int> bodyMD5,
  List<int> ts,
  int khronos,
  int ivV0,
) {
  final ivV1 =
      FqTables.branch0IV[ivV0.clamp(0, FqTables.branch0IV.length - 1)] &
      0xffffffff;
  final countV1 = (ivV1 + khronos + 1) & 255;
  final countV2 = (ivV1 + khronos) & 0xffffffff;
  final tt = FqTables.branch0TT.map((v) => FqBytes.ror32(v, countV1)).toList();
  final n0 = (countV2 + 2) & 7;
  final seed = <int>[0xfa, 0x45, 0x61, 0xd7];
  final pad = List<int>.filled(seed.length, 0);
  for (var i = 0; i < seed.length; i++) {
    final combined = seed[i] | (seed[i] << 8);
    pad[i] = (combined >> n0) & 255;
  }
  final data = <int>[
    ...querySM3,
    ...bodyMD5,
    ...ts,
    ...pad,
    ...FqBytes.fromHex('00000000000001a0'),
  ];
  final di = _expandWords(data);
  final init = FqTables.branch0Init
      .map((v) => FqBytes.ror32(v, countV2 & 31))
      .toList();
  final d = _mixRounds(
    List<int>.from(init),
    FqTables.branch0Rounds[ivV0.clamp(0, FqTables.branch0Rounds.length - 1)],
    di,
    tt,
    ivV1,
  );
  final ret = List<int>.filled(32, 0);
  for (var i = 0; i < 8; i++) {
    final val = (d[i] + init[i]) & 0xffffffff;
    ret[i * 4] = (val >> 24) & 0xff;
    ret[i * 4 + 1] = (val >> 16) & 0xff;
    ret[i * 4 + 2] = (val >> 8) & 0xff;
    ret[i * 4 + 3] = val & 0xff;
  }
  for (var i = 0; i < 16; i++) {
    ret[i] ^= ret[16 + i];
  }
  final head = ret.sublist(0, 16);
  return <int>[...head, ..._le32(_sumMD5(head))];
}

int _md5V3Step(
  int kind,
  int a,
  int b,
  int c,
  int d,
  int m,
  int shift,
  int constant,
) {
  late final int f;
  if (kind == 0) {
    f = ((b & c) | (~b & d)) & 0xffffffff;
  } else if (kind == 1) {
    f = ((b & d) | (c & ~d)) & 0xffffffff;
  } else if (kind == 2) {
    f = (b ^ c ^ d) & 0xffffffff;
  } else {
    f = (c ^ (b | ~d)) & 0xffffffff;
  }
  return (b + FqBytes.rol32((a + f + m + constant) & 0xffffffff, shift)) &
      0xffffffff;
}

List<int> _md5SumV3(
  List<int> message,
  int countV2,
  List<int> orders,
  int countV1,
) {
  final sv = FqTables.branch2SV.map((v) => FqBytes.ror32(v, countV1)).toList();
  final start = <int>[
    FqBytes.ror32(0x79e0f2fb, countV2),
    FqBytes.ror32(0xc8b52570, countV2),
    FqBytes.ror32(0xebc2f8cd, countV2),
    FqBytes.ror32(0x7c104d93, countV2),
  ];
  final endCount = (countV2 + 6) & 255;
  final end = <int>[
    FqBytes.ror32(0x19be4866, endCount),
    FqBytes.ror32(0xe85986b4, endCount),
    FqBytes.ror32(0xe19b326e, endCount),
    FqBytes.ror32(0x71d1d7d4, endCount),
  ];
  final m = List<int>.filled(16, 0);
  for (var i = 0; i < 16; i++) {
    m[i] = _readU32LE(message, i * 4);
  }
  var a = start[0], b = start[1], c = start[2], d = start[3];
  void run(int kind, List<int> shifts, int offset) {
    for (var i = 0; i < 16; i++) {
      final phase = i & 3;
      final w = m[orders[offset + i]];
      final k = sv[offset + i];
      if (phase == 0) {
        a = _md5V3Step(kind, a, b, c, d, w, shifts[i], k);
      } else if (phase == 1) {
        d = _md5V3Step(kind, d, a, b, c, w, shifts[i], k);
      } else if (phase == 2) {
        c = _md5V3Step(kind, c, d, a, b, w, shifts[i], k);
      } else {
        b = _md5V3Step(kind, b, c, d, a, w, shifts[i], k);
      }
    }
  }

  run(0, const <int>[
    7,
    12,
    17,
    22,
    7,
    12,
    17,
    22,
    7,
    12,
    17,
    22,
    7,
    12,
    17,
    22,
  ], 0);
  run(1, const <int>[
    5,
    9,
    14,
    20,
    5,
    9,
    14,
    20,
    5,
    9,
    14,
    20,
    5,
    9,
    14,
    20,
  ], 16);
  run(2, const <int>[
    4,
    11,
    16,
    23,
    4,
    11,
    16,
    23,
    4,
    11,
    16,
    23,
    4,
    11,
    16,
    23,
  ], 32);
  run(3, const <int>[
    6,
    10,
    15,
    21,
    6,
    10,
    15,
    21,
    6,
    10,
    15,
    21,
    6,
    10,
    15,
    21,
  ], 48);
  final words = <int>[
    ..._le32((((start[0] + a) & 0xffffffff) ^ end[0]) & 0xffffffff),
    ..._le32((((start[1] + b) & 0xffffffff) ^ end[1]) & 0xffffffff),
    ..._le32((((start[2] + c) & 0xffffffff) ^ end[2]) & 0xffffffff),
    ..._le32((((start[3] + d) & 0xffffffff) ^ end[3]) & 0xffffffff),
  ];
  return <int>[...words, ..._le32(_sumMD5(words))];
}

List<int> _branch2F13(
  int iv,
  List<int> querySM3,
  List<int> bodyMD5,
  List<int> ts,
  int khronos,
) {
  final v = (iv & 13) * 86;
  final ivV0 = (((v >> 15) & 255) + ((v >> 8) & 255)) & 0xffffffff;
  final n1s = <int>[0x8980f29b, 0xeb549c7f, 0xb08726db, 0xd40cb5e6, 0xe8f559e4];
  final n1 = n1s[ivV0.clamp(0, n1s.length - 1)] & 0xffffffff;
  final countV1 = (n1 + khronos + 1) & 255;
  final countV2 = (n1 + khronos) & 0xffffffff;
  final shift = (countV2 + 5) & 7;
  final seed = <int>[0x84, 0x96, 0x77, 0x9d, 0xd4, 0x15, 0x0b, 0xf8];
  final pad = List<int>.filled(seed.length, 0);
  for (var i = 0; i < seed.length; i++) {
    final combined = seed[i] | (seed[i] << 8);
    pad[i] = (combined >> shift) & 255;
  }
  final input = <int>[
    ...querySM3,
    ...bodyMD5,
    ...ts,
    ...pad,
    ...FqBytes.fromHex('a0010000'),
  ];
  final all = FqTables.branch2OrdersBytes();
  final begin = ivV0 << 6;
  return _md5SumV3(input, countV2, all.sublist(begin, begin + 64), countV1);
}

List<int> _hashF13(
  List<int> querySM3,
  List<int> bodyMD5,
  List<int> ts,
  int khronos,
) {
  var iv = _getIV(0x20230928, querySM3);
  iv = _getIV(iv, bodyMD5);
  iv = _getIV(iv, ts);
  final low = iv & 15;
  final ivV0 = (low * 171) >> 9;
  final branch = (low - ivV0 * 3) & 0xffffffff;
  if (branch == 2) {
    return _branch2F13(iv, querySM3, bodyMD5, ts, khronos & 0xffffffff);
  }
  if (branch != 0) {
    final summed = <int>[...querySM3, ...bodyMD5];
    return <int>[
      ...querySM3.sublist(0, 16),
      ...bodyMD5,
      ..._le32(_sumMD5(summed)),
    ];
  }
  return _branch0F13(querySM3, bodyMD5, ts, khronos & 0xffffffff, ivV0);
}

Uint8List _rc4Gorgon(List<int> data, List<int> key) {
  final s = List<int>.filled(256, 0);
  for (var i = 0; i < 256; i++) {
    s[i] = i;
  }
  var j = 0;
  for (var i = 0; i < 256; i++) {
    j = (j + s[i] + key[i % key.length]) & 255;
    s[i] = s[j];
  }
  final out = List<int>.filled(data.length, 0);
  var i = 0;
  j = 0;
  for (var n = 0; n < data.length; n++) {
    i++;
    final x = s[i & 255];
    j += x;
    final y = s[j & 255];
    s[i & 255] = y;
    out[n] = data[n] ^ s[(y + y) & 255];
  }
  return Uint8List.fromList(out);
}

String _xGorgon(
  String query,
  List<int> bodyMd5,
  int khronos,
  int random,
) {
  final queryMd5 = FqBytes.md5(utf8.encode(query));
  final input = <int>[
    ...queryMd5.sublist(0, 4),
    ...bodyMd5.sublist(0, 4),
    0,
    0,
    0,
    0,
    ..._le32(FqTables.gorgonSDKVersion),
    ..._be32(khronos & 0xffffffff),
  ];
  final r = random & 0xffffffff;
  final key = <int>[
    0x4a,
    0x40,
    0x16,
    (r >> 8) & 255,
    0x47,
    0x6c,
    0x01,
    r & 255,
  ];
  final out = _rc4Gorgon(input, key);
  final n = out.length;
  for (var i = 0; i < n; i++) {
    final value = out[i];
    final swapped = ((value >> 4) | (value << 4)) & 0xff;
    final next = i + 1 < n ? out[i + 1] : out[0];
    out[i] = (~(_bitReverse(next ^ swapped) ^ 20)) & 0xff;
  }
  final result = <int>[0x84, 0x04, r & 255, (r >> 8) & 255, 0x40, 0x01, ...out];
  return FqBytes.hex(result);
}

List<BigInt> _diffuse(List<BigInt> words) {
  final table = <BigInt>[words[0]];
  var b0 = words[0];
  var b8 = words[1];
  final queue = <BigInt>[...words.sublist(2)];
  for (var i = 0; i < 34; i++) {
    var x8 = _add64(_ror64(b8, 8), b0) ^ BigInt.from(i);
    queue.add(x8);
    x8 ^= _ror64(b0, 61);
    table.add(x8);
    b0 = x8;
    b8 = queue.removeAt(0);
  }
  return table;
}

Uint8List _heliosPad(int khronos) {
  final text = utf8.encode(
    '${khronos & 0xffffffff}-${FqTables.channelID}-${FqTables.appID}',
  );
  final fill = 16 - (text.length % 16);
  final size = ((text.length + 1 + 15) ~/ 16) * 16;
  final out = List<int>.filled(size, fill);
  for (var i = 0; i < text.length; i++) {
    out[i] = text[i];
  }
  return Uint8List.fromList(out);
}

String _assembleHelios(int khronos, int random) {
  final r = random & 0xffffffff;
  final seed = <int>[..._le32(r), ...utf8.encode(FqTables.appID)];
  final digest = FqBytes.md5(seed);
  final ascii = utf8.encode(FqBytes.hex(digest));
  final words = <BigInt>[];
  for (var i = 0; i < 4; i++) {
    words.add(_readU64LE(ascii, i * 8));
  }
  final table = _diffuse(words);
  final table34 = table.sublist(0, 34);
  final padded = _heliosPad(khronos);
  final output = <int>[];
  for (var off = 0; off < padded.length; off += 16) {
    var a = _readU64LE(padded, off);
    var b = _readU64LE(padded, off + 8);
    for (final t in table34) {
      b = t ^ _add64(a, _ror64(b, 8));
      a = b ^ _ror64(a, 61);
    }
    final ab = List<int>.filled(16, 0);
    final av = a & _mask64;
    final bv = b & _mask64;
    for (var i = 0; i < 8; i++) {
      ab[i] = ((av >> (8 * i)) & BigInt.from(0xff)).toInt();
      ab[8 + i] = ((bv >> (8 * i)) & BigInt.from(0xff)).toInt();
    }
    output.addAll(ab);
  }
  return base64Encode(<int>[..._le32(r), ...output]);
}

Uint8List _xmxor(List<int> data, List<int> key) {
  final n = data.length;
  final encoded = List<int>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final at = (i * 4) & 28;
    final d0 = key[at];
    final d1 = key[at + 1];
    var d2 = ((((data[i] << 4) | (data[i] >> 4)) & 0xff) + d0) & 0xff;
    d2 = ((~d2) & 0xff) ^ d1;
    d2 = ((d2 << 3) | (d2 >> 5)) & 0xff;
    d2 = (d2 + d1) & 0xff;
    d2 ^= d0;
    encoded[n - i - 1] = (~d2) & 0xff;
  }
  final last = encoded[n - 1] ^ encoded[n - 2];
  final first = encoded[0];
  encoded[0] = ((~last) + first) & 0xff;
  encoded[1] = ((encoded[0] ^ encoded[n - 1] ^ 254) + encoded[1]) & 0xff;
  final shifted = ((encoded[1] << 3) | (encoded[1] >> 5)) & 0xff;
  final fix2 = ((last - first) ^ (shifted ^ 2)) & 0xff;
  encoded[2] = (encoded[2] + fix2) & 0xff;
  for (var i = 0; i < n - 4; i++) {
    final sh = ((encoded[i + 2] << 3) | (encoded[i + 2] >> 5)) & 0xff;
    final temp = sh ^ encoded[i + 1] ^ ((i + 3) & 0xff);
    encoded[i + 3] = ((~temp) + encoded[i + 3]) & 0xff;
  }
  encoded[n - 1] ^= encoded[n - 2];
  var sum = 0;
  for (var i = 1; i < n; i++) {
    sum = (sum + encoded[i]) & 0xffffffff;
  }
  encoded[0] = ((encoded[0] ^ encoded[1]) + (sum & 0xff)) & 0xff;
  return Uint8List.fromList(encoded);
}

Map<String, dynamic> _keyHash(List<int> signKey, int random) {
  final r = random & 0xffffffff;
  final hash = FqSm3.hash(<int>[...signKey, ..._le32(r), ...signKey]);
  final d1 = (r >> 16) & 255;
  var d2 = ((d1 << 11) | (r >> 24)) & 0xffffffff;
  d2 = (d2 ^ (d1 >> 5)) & 0xffffffff;
  d2 = (d2 ^ d1) & 0xffffffff;
  d2 = (~d2) & 0xffffffff;
  return <String, dynamic>{'hash': hash, 'seed': _le32(d2)};
}

List<int> _deviceProto(String deviceID) {
  return <int>[
    ..._protoSInt(1, 1),
    ..._protoSInt(2, 2),
    ..._protoString(3, FqTables.appID),
    ..._protoString(4, deviceID),
    ..._protoString(5, 'Ai6svO3PyrwDOUSmO6ZcResxu'),
    ..._protoString(6, '!noperm!'),
    ..._protoSInt(7, -888888),
    ..._protoSInt(8, -888888),
    ..._protoSInt(9, 3),
    ..._protoSInt(10, -888888),
    ..._protoString(11, '!notset!'),
    ..._protoString(12, 'Asia/Shanghai,8'),
    ..._protoString(13, 'zh_CN'),
    ..._protoSInt(14, 4),
    ..._protoFloat(16, 255.24993896484375),
    ..._protoFloat(17, 35.58599090576172),
    ..._protoFloat(18, 3.467449188232422),
    ..._protoFloat(19, 3.467449188232422),
    ..._protoFloat(20, 255.1754913330078),
    ..._protoFloat(21, 42.17544174194336),
    ..._protoString(22, '16'),
    ..._protoSInt(23, 41),
    ..._protoSInt(24, 36),
    ..._protoSInt(25, 1728388016635),
    ..._protoSInt(26, 1728388016635),
    ..._protoSInt(27, 1728388016635),
    ..._protoSInt(28, 1728388016637),
    ..._protoSInt(29, -1),
    ..._protoString(30, '25053RT47C'),
    ..._protoString(31, 'Redmi'),
    ..._protoString(32, '25053RT47C'),
    ..._protoString(33, '25053RT47C'),
    ..._protoString(34, 'Xiaomi'),
    ..._protoString(35, 'Redmi'),
    ..._protoString(36, 'Redmi'),
    ..._protoSInt(38, 31),
  ];
}

int _indexByte(String s, int c) {
  for (var i = 0; i < s.length; i++) {
    if (s.codeUnitAt(i) == c) return i;
  }
  return -1;
}

String _assembleMedusa(
  String rawUrl,
  List<int> bodyMd5,
  int khronos,
  String deviceID,
  String versionName,
  Map<String, int> entropy,
) {
  final q = _indexByte(rawUrl, 0x3f);
  final queryRaw = q >= 0 ? rawUrl.substring(q + 1) : '';
  final querySM3 = FqSm3.hash(utf8.encode(queryRaw));
  final ts = _le32(khronos & 0xffffffff);
  final queryBodyTS = _hashF13(querySM3, bodyMd5, ts, khronos & 0xffffffff);
  final check =
      (((querySM3[0] & 63) << 14) | 0x18000001 | ((queryBodyTS[0] & 63) << 8)) &
      0xffffffff;

  final nested = <int>[
    ..._protoSInt(1, 111),
    ..._protoSInt(2, 10),
    ..._protoSInt(3, 694367),
    ..._protoSInt(5, 586952199),
  ];
  final nested13 = <int>[
    ..._protoSInt(1, entropy['NowSecs'] ?? 0),
    ..._protoSInt(2, -2),
    ..._protoSInt(4, 200),
  ];
  final env = <int>[
    ..._protoSInt(1, entropy['EnvLaunch'] ?? 0),
    ..._protoSInt(2, 146331399),
    ..._protoSInt(3, 146331396),
    ..._protoSInt(5, 7),
    ..._protoString(6, 'v04.06.04.03-bugfix'),
    ..._protoSInt(7, entropy['EnvPID'] ?? 0),
    ..._protoBytes(12, _deviceProto(deviceID)),
    ..._protoBytes(13, nested13),
    ..._protoString(14, versionName),
  ];
  final queryHash = FqSm3.hash(<int>[
    ...utf8.encode(queryRaw),
    ...bodyMd5,
    ...utf8.encode('none'),
  ]);
  final fixed1 = FqBytes.fromHex('f7e85ffad7d7dc3bd62ac87057cf6118');
  final fixed2 = FqBytes.fromHex('4001000000000000');
  final message = <int>[
    ..._protoBytes(1, fixed1),
    ..._protoSInt(2, 3),
    ..._protoSInt(3, (entropy['MessageRandom'] ?? 0) & 0xffffffff),
    ..._protoString(4, FqTables.appID),
    ..._protoString(5, deviceID),
    ..._protoString(6, FqTables.channelID),
    ..._protoString(7, versionName),
    ..._protoString(8, 'v04.06.04-ml-android'),
    ..._protoSInt(9, 67503104),
    ..._protoBytes(10, fixed2),
    ..._protoSInt(12, khronos & 0xffffffff),
    ..._protoBytes(13, queryBodyTS),
    ..._protoBytes(14, querySM3.sublist(0, 6)),
    ..._protoBytes(15, nested),
    ..._protoString(16, 'AXYQOS6n2m60x1fVZHIrH3iol'),
    ..._protoSInt(17, khronos & 0xffffffff),
    ..._protoBytes(19, queryHash),
    ..._protoString(20, 'none'),
    ..._protoSInt(21, 312),
    ..._protoBytes(23, env),
    ..._protoString(
      24,
      '{"cmr":16777216,"cmr2":16777216,"un_h":1879194040,"vpn":0,"kd":0,"fkd":3672518972,"pd":-1872573247,"dyn":"","do":0,"tk":true}',
    ),
  ];
  final kh = _keyHash(
    FqTables.medusaSignKeyBytes(),
    (entropy['Random'] ?? 0) & 0xffffffff,
  );
  final hash = kh['hash'] as Uint8List;
  final seed = kh['seed'] as List<int>;
  final transformed = <int>[...fixed2, ..._xmxor(message, hash)];
  for (var i = 0, j = transformed.length - 1; i < j; i++, j--) {
    final tmp = transformed[i];
    transformed[i] = transformed[j];
    transformed[j] = tmp;
  }
  for (var i = 0; i < transformed.length; i++) {
    transformed[i] ^= seed[(~i) & 3];
  }
  final random = (entropy['Random'] ?? 0) & 0xffffffff;
  final packed = <int>[
    0x35,
    ..._le32((entropy['PackedRandom'] ?? 0) & 0xffffffff),
    ..._le32(check),
    ...transformed,
    (random >> 16) & 255,
    (random >> 24) & 255,
  ];
  final encrypted = _encryptMedusa(packed, khronos & 0xffffffff);
  final version = FqBytes.fromHex('03000000f7e85ffad7d7dc3bd62ac87057cf6118');
  final prefix = <int>[];
  for (var i = 0; i < 5; i++) {
    final v = _readU32LE(version, i * 4);
    prefix.addAll(_le32((v ^ (khronos & 0xffffffff)) & 0xffffffff));
  }
  final out = <int>[
    ...prefix,
    random & 255,
    (random >> 8) & 255,
    0,
    1,
    ...encrypted,
  ];
  return base64Encode(out);
}

// ---- Medusa custom AES-V3 (aes.js) ----------------------------------------

class _AesV3 {
  _AesV3(this.box, this.con2, this.order, this.keys);

  final List<int> box;
  final List<int> con2;
  final List<int> order;
  final List<List<int>> keys;
}

_AesV3 _newAesV3(List<int> key, int khronos) {
  final word = khronos & 3;
  final all = FqTables.sboxBytes();
  return _AesV3(
    all.sublist(word * 256, word * 256 + 256),
    FqTables.aesCon2[word],
    FqTables.aesOrder[word],
    _expandAes(key, word),
  );
}

List<List<int>> _expandAes(List<int> key, int word) {
  final init = FqTables.aesInitWord[word] & 0xffffffff;
  final all = FqTables.sboxBytes();
  final box = all.sublist(word * 256, word * 256 + 256);
  final le = _le32(init);
  final initial = List<int>.filled(16, 0);
  for (var i = 0; i < 4; i++) {
    for (var j = 0; j < 4; j++) {
      initial[i * 4 + j] = le[j];
    }
  }
  final expanded = List<int>.filled(48, 0);
  for (var i = 0; i < 16; i++) {
    expanded[i] = initial[i] ^ key[i];
  }
  var rounds = 8;
  for (var i = 4; i < 12; i++) {
    final at = 4 * (i - 1);
    var a = expanded[at];
    var b = expanded[at + 1];
    var c = expanded[at + 2];
    var d = expanded[at + 3];
    if ((i & 3) == 0) {
      final t = ((init >> (rounds & 24)) ^ box[b]) & 255;
      b = box[c];
      c = box[d];
      d = box[a];
      a = t;
    }
    rounds = (rounds + 2) & 0xffffffff;
    expanded[at + 4] = a ^ expanded[at - 12];
    expanded[at + 5] = b ^ expanded[at - 11];
    expanded[at + 6] = c ^ expanded[at - 10];
    expanded[at + 7] = d ^ expanded[at - 9];
  }
  final keys = <List<int>>[];
  for (var i = 0; i < 12; i++) {
    keys.add(expanded.sublist(i * 4, i * 4 + 4));
  }
  return keys;
}

void _addCon(List<List<int>> state, List<List<int>> keys, List<int> con2) {
  for (var i = 0; i < 4; i++) {
    for (var j = 0; j < 4; j++) {
      state[i][j] ^= keys[i][con2[j]];
    }
  }
}

void _subBytesV3(_AesV3 a, List<List<int>> state) {
  for (var i = 0; i < 4; i++) {
    for (var j = 0; j < 4; j++) {
      state[i][j] = a.box[state[i][j]];
    }
  }
  final old = state.map((row) => List<int>.from(row)).toList();
  for (var i = 0; i < 4; i++) {
    state[i] = List<int>.from(old[a.con2[i]]);
  }
}

void _shiftV3(_AesV3 a, List<List<int>> state) {
  final flat = List<int>.filled(16, 0);
  for (var i = 0; i < 4; i++) {
    for (var j = 0; j < 4; j++) {
      flat[i * 4 + j] = state[i][j];
    }
  }
  for (var i = 0; i < 16; i++) {
    state[i ~/ 4][i % 4] = flat[a.order[i]];
  }
}

void _shiftCon(List<List<int>> state, List<int> con2) {
  final old = state.map((row) => List<int>.from(row)).toList();
  for (var i = 0; i < 4; i++) {
    for (var j = 0; j < 4; j++) {
      state[i][j] = old[i][con2[j]];
    }
  }
}

int _xt(int x) {
  var v = (x << 1) & 0xff;
  if ((x & 128) != 0) v ^= 0x1b;
  return v;
}

void _mixColumnsV3(List<List<int>> state) {
  for (var i = 0; i < 4; i++) {
    final t = state[0][i] ^ state[1][i] ^ state[2][i] ^ state[3][i];
    final u = state[0][i];
    state[0][i] ^= t ^ _xt(state[0][i] ^ state[1][i]);
    state[1][i] ^= t ^ _xt(state[1][i] ^ state[2][i]);
    state[2][i] ^= t ^ _xt(state[2][i] ^ state[3][i]);
    state[3][i] ^= t ^ _xt(state[3][i] ^ u);
  }
}

List<int> _aesBlockV3(_AesV3 a, List<int> value) {
  final state = List<List<int>>.generate(4, (_) => List<int>.filled(4, 0));
  for (var i = 0; i < 4; i++) {
    for (var j = 0; j < 4; j++) {
      state[i][j] = value[i * 4 + j];
    }
  }
  _addCon(state, a.keys.sublist(0, 4), a.con2);
  for (var i = 1; i < 3; i++) {
    _subBytesV3(a, state);
    _shiftV3(a, state);
    if (i == 1) {
      _shiftCon(state, a.con2);
      _mixColumnsV3(state);
    }
    _addCon(state, a.keys.sublist(i * 4, i * 4 + 4), a.con2);
  }
  for (var i = 0; i < 4; i++) {
    for (var j = 0; j < 4; j++) {
      state[i][j] ^= a.keys[4 + i][j];
    }
  }
  final out = List<int>.filled(16, 0);
  for (var i = 0; i < 4; i++) {
    for (var j = 0; j < 4; j++) {
      out[i * 4 + j] = state[i][j];
    }
  }
  return out;
}

List<int> _xorBytes(List<int> a, List<int> b) {
  final out = List<int>.from(a);
  for (var i = 0; i < out.length; i++) {
    out[i] ^= b[i % b.length];
  }
  return out;
}

List<int> _encryptMedusa(List<int> data, int khronos) {
  final source = List<int>.from(data);
  final plaintext = List<int>.filled(32, 0);
  for (var i = 0; i < 31; i++) {
    final at = i * 8;
    final n0 = (source[at] >> 4) & 2;
    final n1 = n0 | (source[at + 1] & 64);
    final n2 = n1 | ((source[at + 2] >> 2) & 1);
    final n3 = n2 | (((source[at + 3] << 3) & 0xff) & 128);
    final n4 = n3 | ((source[at + 4] >> 1) & 4);
    final n5 = n4 | (((source[at + 5] << 3) & 0xff) & 16);
    final n6 = n5 | (((source[at + 6] << 5) & 0xff) & 32);
    plaintext[i] = n6 | ((source[at + 7] >> 4) & 8);
  }
  plaintext[31] = 1;
  final aes = _newAesV3(FqTables.medusaAESKeyBytes(), khronos & 0xffffffff);
  var previous = List<int>.from(FqTables.medusaAESIVBytes());
  final blocks = <List<int>>[];
  for (var off = 0; off < 32; off += 16) {
    final value = _aesBlockV3(
      aes,
      _xorBytes(plaintext.sublist(off, off + 16), previous),
    );
    blocks.add(value);
    previous = value;
  }
  final blockBytes = <int>[...blocks[0], ...blocks[1]];
  final out = source;
  for (var i = 0; i < 31; i++) {
    final at = i * 8;
    final k = blockBytes[i];
    out[at] = (out[at] & 0xdf) | ((k << 4) & 32);
    out[at + 1] = (out[at + 1] & 0xbf) | (k & 64);
    out[at + 2] = (out[at + 2] & 0xfb) | ((k << 2) & 4);
    out[at + 3] = (out[at + 3] & 0xef) | ((k >> 3) & 16);
    out[at + 4] = (out[at + 4] & 0xf7) | (((k + k) & 0xff) & 8);
    out[at + 5] = (out[at + 5] & 0xfd) | ((k >> 3) & 2);
    out[at + 6] = (out[at + 6] & 0xfe) | ((k >> 5) & 1);
    out[at + 7] = (out[at + 7] & 0x7f) | ((k << 4) & 128);
  }
  return <int>[blockBytes[31], ...out];
}
