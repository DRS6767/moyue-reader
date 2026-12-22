/// JS 规则执行引擎：QuickJS 运行时（隔离在后台 isolate）+ 宿主调用重放。
///
/// 背景：Legado 的 `@js:` / `<js>` 脚本跑在 Android 的 Rhino 上，脚本里会同步调用
/// Java API（`java.ajax` / `java.getString` / `java.md5Encode` …）。Dart 没有这种
/// 能力，而且 Dart 的网络本身是异步的，无法在 JS 求值中途 await。
///
/// 这里的做法是**重放（replay）**：
///   1. JS 侧的宿主函数先查本地缓存；命中就直接返回，未命中就抛出
///      `{__moyue_host__:true, name, args}`；
///   2. Dart 捕获这个标记，去真正执行（发请求 / 跑 CSS 选择器），把结果写进缓存；
///   3. 重新执行整段脚本。第 2 轮开始这些调用全部命中缓存，脚本一路跑到底。
///
/// 因此一次脚本执行可能跑 1~N 轮，N = 不同宿主调用的个数。脚本必须是「可重放」的：
/// 只要它只依赖 `result`/`baseUrl`/缓存，重放结果就一致。`java.put/get` 的值存在
/// JS 侧常驻 KV 里（跨轮次、跨脚本共享，等价 Legado 的全局 cache），不参与重放。
///
/// 隔离在后台 isolate 的原因：任何一条第三方脚本里的死循环都会卡死主 isolate，
/// 而 QuickJS 没有暴露中断接口。放到 worker 里就能用 `Isolate.kill()` 硬超时。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_js/flutter_js.dart';

/// 宿主调用解析器：由调用方提供「网络 / CSS」的真实实现。
///
/// 返回值会被原样（JSON 化后）回填给 JS 的同一次调用。
/// 返回 `null` 表示这次调用失败，JS 侧会拿到 `''`。
typedef JsHostResolver = Future<Object?> Function(
  String name,
  List<Object?> args,
);

/// 一次脚本执行的结果。
class JsResult {
  const JsResult({required this.value, this.error, this.rounds = 0});

  /// 脚本返回值（字符串；数组/对象已 JSON 化）。
  final String value;

  /// 非空表示脚本执行失败。
  final String? error;

  /// 实际重放轮数（= 宿主调用数 + 1），用于诊断。
  final int rounds;

  bool get ok => error == null;
}

/// 脚本执行引擎（进程内单例）。
///
/// 线程模型：所有脚本串行执行。QuickJS 上下文是单线程的，且规则解析本身就是
/// 串行链路，没必要并发。
class JsEngine {
  JsEngine._();

  static final JsEngine instance = JsEngine._();

  Isolate? _worker;
  SendPort? _toWorker;
  ReceivePort? _fromWorker;
  StreamController<Map<String, dynamic>>? _replies;
  int _seq = 0;
  Future<void> _serial = Future<void>.value();

  /// 每轮最多执行多少个宿主调用就放弃（防止环环相扣的重放把内存吃光）。
  static const int maxRounds = 48;

  /// 单轮执行上限。真机上 30 万字正文过一遍正则通常 <50ms，3 秒足够宽松；
  /// 超时说明脚本里有死循环，直接杀掉 worker 重来。
  static const Duration roundTimeout = Duration(seconds: 3);

  /// 运行时是否初始化成功。false 时所有 JS 规则按「不支持」处理。
  bool get available => _available;
  bool _available = true;

  /// 预热：显式拉起 worker。返回是否可用。
  ///
  /// 宿主环境（`flutter test`）需要 quickjs 动态库在 PATH 里，
  /// 拿不到就会返回 false，调用方应当降级而不是崩溃。
  Future<bool> warmUp() async {
    if (_worker != null) return true;
    return _ensureWorker();
  }

  /// 已确认无解的能力（webView / 浏览器跳转之类），记下来避免反复重试。
  final Set<String> _deadHosts = <String>{};

  /// 执行一段脚本。
  ///
  /// [vars] 会先注入成同名全局变量（`result` / `baseUrl` / `bookName` …）。
  /// 值可以是任意 JSON 类型——`page` 这类必须是**数字**，否则
  /// `(page-1)*20` 会变成字符串拼接，Legado 源的分页地址直接错。
  /// [host] 负责把 JS 里的宿主调用翻译成 Dart 行为。
  Future<JsResult> run(
    String script, {
    Map<String, Object?> vars = const {},
    String prelude = '',
    required JsHostResolver host,
  }) async {
    if (!_available) {
      return const JsResult(value: '', error: 'JS 运行时不可用');
    }

    final cache = <String, Object?>{};
    var rounds = 0;

    while (rounds < maxRounds) {
      rounds++;
      final code = _wrap(script, vars, cache, prelude: prelude);
      final raw = await _eval(code);
      if (raw == null) {
        return JsResult(value: '', error: 'JS 运行时无响应', rounds: rounds);
      }

      Map<String, dynamic> decoded;
      try {
        decoded = jsonDecode(raw) as Map<String, dynamic>;
      } catch (_) {
        return JsResult(value: raw, rounds: rounds);
      }

      if (decoded['ok'] != null) {
        return JsResult(value: '${decoded['ok']}', rounds: rounds);
      }
      if (decoded['err'] != null) {
        return JsResult(
          value: '',
          error: '${decoded['err']}'.split('\n').first,
          rounds: rounds,
        );
      }

      final need = decoded['need'] as Map<String, dynamic>?;
      if (need == null) return JsResult(value: '', rounds: rounds);

      final name = '${need['name']}';
      final key = '${need['key']}';
      final args = (need['args'] as List?) ?? const [];

      if (_deadHosts.contains(name)) {
        cache[key] = '';
        continue;
      }

      Object? resolved;
      try {
        resolved = await host(name, args);
      } catch (e) {
        resolved = '';
      }
      // 宿主明确「做不了」的能力：记下来，后续同脚本直接给空，别反复撞。
      if (identical(resolved, JsEngine.unsupportedHost)) {
        _deadHosts.add(name);
        resolved = '';
      }
      cache[key] = resolved;
    }

    return JsResult(
      value: '',
      error: '脚本重放轮数超限（$maxRounds），可能引用了无法满足的网络调用',
      rounds: rounds,
    );
  }

  /// 宿主解析器返回这个哨兵表示「该能力永久不支持」。
  static const Object unsupportedHost = _UnsupportedHost();

  /// 串行执行，避免多个源同时搜索时抢同一个 QuickJS 上下文。
  Future<String?> _eval(String code) {
    final task = _serial.then((_) => _evalInner(code));
    _serial = task.then((_) {}, onError: (_) {});
    return task;
  }

  Future<String?> _evalInner(String code) async {
    final started = await _ensureWorker();
    if (!started) return null;

    final id = ++_seq;
    final completer = Completer<String?>();
    late StreamSubscription<Map<String, dynamic>> sub;

    sub = _replies!.stream.listen((msg) {
      if (msg['id'] != id) return;
      if (!completer.isCompleted) completer.complete('${msg['result']}');
    });

    _toWorker!.send({'id': id, 'code': code});

    try {
      return await completer.future.timeout(roundTimeout);
    } on TimeoutException {
      // 死循环：杀掉 worker，下次调用重建。
      await _killWorker();
      return null;
    } finally {
      await sub.cancel();
    }
  }

  Future<bool> _ensureWorker() async {
    if (_worker != null && _toWorker != null) return true;
    ReceivePort? rp;
    Isolate? isolate;
    try {
      rp = ReceivePort();
      final ready = Completer<SendPort?>();
      final ctrl = StreamController<Map<String, dynamic>>.broadcast();

      isolate = await Isolate.spawn(
        _workerMain,
        rp.sendPort,
        debugName: 'moyue-js',
        errorsAreFatal: false,
      );

      final sub = rp.listen(
        (msg) {
          if (msg is Map && msg['init'] == true) {
            if (!ready.isCompleted) {
              ready.complete(
                msg['ok'] == true ? msg['port'] as SendPort? : null,
              );
            }
            return;
          }
          if (msg is Map) ctrl.add(Map<String, dynamic>.from(msg));
        },
        onError: (_) {
          if (!ready.isCompleted) ready.complete(null);
        },
      );

      final port = await ready.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () => null,
      );

      if (port == null) {
        await sub.cancel();
        rp.close();
        isolate.kill(priority: Isolate.immediate);
        _available = false;
        return false;
      }

      _worker = isolate;
      _toWorker = port;
      _fromWorker = rp;
      _replies = ctrl;
      _initSub = sub;
      return true;
    } catch (_) {
      try {
        isolate?.kill(priority: Isolate.immediate);
      } catch (_) {}
      try {
        rp?.close();
      } catch (_) {}
      _available = false;
      return false;
    }
  }

  StreamSubscription? _initSub;

  Future<void> _killWorker() async {
    try {
      _worker?.kill(priority: Isolate.immediate);
    } catch (_) {}
    _worker = null;
    _toWorker = null;
    try {
      await _initSub?.cancel();
    } catch (_) {}
    _initSub = null;
    try {
      await _replies?.close();
    } catch (_) {}
    _replies = null;
    try {
      _fromWorker?.close();
    } catch (_) {}
    _fromWorker = null;
  }

  /// 退出前释放（App 生命周期结束时调用；不调用也只是多占几 MB）。
  Future<void> dispose() async {
    await _killWorker();
    _available = true;
    _deadHosts.clear();
  }

  /// 把用户脚本包进一段可重放的执行外壳。
  static String _wrap(
    String script,
    Map<String, Object?> vars,
    Map<String, Object?> cache, {
    String prelude = '',
  }) {
    final sb = StringBuffer();
    sb.write('__moyueResetHost(');
    sb.write(jsonEncode(jsonEncode(cache)));
    sb.write(');\n');
    for (final e in vars.entries) {
      sb.write('globalThis[');
      sb.write(jsonEncode(e.key));
      sb.write('] = ');
      sb.write(jsonEncode(e.value));
      sb.write(';\n');
    }
    // Legado 的 `{{source.key}}` / `source.getUrl()`：把宿主已知的 baseUrl
    // 当作源地址塞进去，模板拼地址、脚本里读 source.key 都能用。
    sb.write(
      'globalThis.source = {'
      'key: globalThis.baseUrl || \'\', '
      'url: globalThis.baseUrl || \'\', '
      'name: globalThis.sourceName || \'\', '
      'group: \'\', '
      'getKey: function () { return this.key; }, '
      'getUrl: function () { return this.url; }'
      '};\n',
    );
    sb.write('__moyueRun(');
    // 源级 jsLib 先跑：它定义的工具函数（tzs 之类）是后面脚本的前提
    sb.write(jsonEncode(prelude.isEmpty ? script : '$prelude\n$script'));
    sb.write(')');
    return sb.toString();
  }
}

class _UnsupportedHost {
  const _UnsupportedHost();
}

// ---------------- worker isolate ----------------

void _workerMain(SendPort mainPort) {
  final rp = ReceivePort();
  dynamic runtime;
  try {
    runtime = getJavascriptRuntime(xhr: false);
    runtime.evaluate(_preamble);
    mainPort.send({'init': true, 'ok': true, 'port': rp.sendPort});
  } catch (e) {
    mainPort.send({'init': true, 'ok': false, 'err': '$e'});
    rp.close();
    return;
  }

  rp.listen((msg) {
    if (msg is! Map) return;
    final id = msg['id'];
    final code = '${msg['code']}';
    String out;
    try {
      final r = runtime.evaluate(code) as JsEvalResult;
      final v = r.stringResult;
      out = v == 'null' ? '' : v;
    } catch (e) {
      out = jsonEncode({'err': '$e'});
    }
    mainPort.send({'id': id, 'result': out});
  });
}

/// JS 侧前置代码：宿主函数的占位实现 + 纯计算 `java.*`（不产生重放）。
const String _preamble = r'''
(function () {
  if (globalThis.__moyueReady) return;
  globalThis.__moyueReady = true;

  var HOST_CACHE = {};
  var KV = {};
  var LOGS = [];

  function key(name, args) {
    var head = name + '|';
    try { return head + JSON.stringify(args); } catch (e) { return head + String(args); }
  }

  function hash(s) {
    var h = 5381;
    s = String(s);
    for (var i = 0; i < s.length; i++) h = ((h << 5) + h + s.charCodeAt(i)) | 0;
    return (h >>> 0).toString(36);
  }

  function host(name, args) {
    var k = key(name, args);
    if (Object.prototype.hasOwnProperty.call(HOST_CACHE, k)) return HOST_CACHE[k];
    throw { __moyue_host__: true, name: name, args: args, key: k };
  }

  globalThis.__moyueResetHost = function (json) {
    try { HOST_CACHE = JSON.parse(json) || {}; } catch (e) { HOST_CACHE = {}; }
    LOGS = [];
  };

  globalThis.__moyueLogs = function () {
    return JSON.stringify(LOGS.map(function (x) { return String(x); }));
  };

  globalThis.__moyueRun = function (src) {
    var out;
    try {
      out = eval(src);
    } catch (e) {
      if (e && e.__moyue_host__) return JSON.stringify({ need: e });
      var msg = '';
      try { msg = String((e && (e.message || e.name)) || e); } catch (e2) { msg = '脚本执行失败'; }
      var stk = '';
      try { stk = String((e && e.stack) || ''); } catch (e3) {}
      return JSON.stringify({ err: msg, stack: stk });
    }
    if (out === undefined || out === null) out = globalThis.result;
    if (out === undefined || out === null) out = '';
    if (typeof out === 'string') return JSON.stringify({ ok: out });
    try { return JSON.stringify({ ok: JSON.stringify(out) }); }
    catch (e2) { return JSON.stringify({ ok: String(out) }); }
  };

  /* ---- 纯计算部分（全部在 JS 内完成，不产生重放） ---- */

  var B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

  function utf8Bytes(s) {
    var out = [];
    s = String(s);
    for (var i = 0; i < s.length; i++) {
      var c = s.charCodeAt(i);
      if (c < 0x80) out.push(c);
      else if (c < 0x800) out.push(0xc0 | (c >> 6), 0x80 | (c & 63));
      else if (c < 0xd800 || c >= 0xe000) out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
      else {
        i++;
        var c2 = s.charCodeAt(i);
        var cp = 0x10000 + ((c - 0xd800) << 10) + (c2 - 0xdc00);
        out.push(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 63), 0x80 | ((cp >> 6) & 63), 0x80 | (cp & 63));
      }
    }
    return out;
  }

  function bytesToStr(b) {
    var s = '';
    for (var i = 0; i < b.length; i++) s += String.fromCharCode(b[i] & 255);
    return s;
  }

  function b64encode(str) {
    var b = utf8Bytes(str), out = '', i;
    for (i = 0; i + 2 < b.length; i += 3) {
      var n = (b[i] << 16) | (b[i + 1] << 8) | b[i + 2];
      out += B64[(n >> 18) & 63] + B64[(n >> 12) & 63] + B64[(n >> 6) & 63] + B64[n & 63];
    }
    if (i < b.length) {
      var rem = b.length - i;
      var n2 = (b[i] << 16) | ((rem > 1 ? b[i + 1] : 0) << 8);
      out += B64[(n2 >> 18) & 63] + B64[(n2 >> 12) & 63];
      out += rem > 1 ? B64[(n2 >> 6) & 63] : '=';
      out += '=';
    }
    return out;
  }

  function b64decode(str) {
    var s = String(str).replace(/[^A-Za-z0-9+/=]/g, '');
    var out = [], i = 0;
    while (i < s.length) {
      var e1 = B64.indexOf(s[i++]), e2 = B64.indexOf(s[i++]), e3 = B64.indexOf(s[i++]), e4 = B64.indexOf(s[i++]);
      if (e1 < 0) break;
      out.push((e1 << 2) | (e2 >> 4));
      if (e3 >= 0) out.push(((e2 & 15) << 4) | (e3 >> 2));
      if (e4 >= 0) out.push(((e3 & 3) << 6) | e4);
    }
    var res = '', k = 0;
    while (k < out.length) {
      var c = out[k++];
      if (c < 0x80) res += String.fromCharCode(c);
      else if (c < 0xe0) res += String.fromCharCode(((c & 31) << 6) | (out[k++] & 63));
      else if (c < 0xf0) res += String.fromCharCode(((c & 15) << 12) | ((out[k++] & 63) << 6) | (out[k++] & 63));
      else {
        var cp = ((c & 7) << 18) | ((out[k++] & 63) << 12) | ((out[k++] & 63) << 6) | (out[k++] & 63);
        cp -= 0x10000;
        res += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 1023));
      }
    }
    return res;
  }

  function hex(bytes) {
    var s = '';
    for (var i = 0; i < bytes.length; i++) s += ('0' + (bytes[i] & 255).toString(16)).slice(-2);
    return s;
  }

  function unhex(h) {
    h = String(h).replace(/[^0-9a-fA-F]/g, '');
    var b = [];
    for (var i = 0; i + 1 < h.length; i += 2) b.push(parseInt(h.substr(i, 2), 16));
    return b;
  }

  function md5(str) {
    function add32(a, b) { return (a + b) & 0xFFFFFFFF; }
    function cmn(q, a, b, x, s, t) {
      a = add32(add32(a, q), add32(x, t));
      return add32((a << s) | (a >>> (32 - s)), b);
    }
    function ff(a, b, c, d, x, s, t) { return cmn((b & c) | (~b & d), a, b, x, s, t); }
    function gg(a, b, c, d, x, s, t) { return cmn((b & d) | (c & ~d), a, b, x, s, t); }
    function hh(a, b, c, d, x, s, t) { return cmn(b ^ c ^ d, a, b, x, s, t); }
    function ii(a, b, c, d, x, s, t) { return cmn(c ^ (b | ~d), a, b, x, s, t); }

    var bytes = utf8Bytes(str);
    var n = bytes.length;
    var bitLen = n * 8;
    bytes.push(0x80);
    while (bytes.length % 64 !== 56) bytes.push(0);
    // 注意：JS 的 `>>>` 位移超过 32 位会按 32 取模，循环写法会把长度低 4 字节
    // 重复写两遍，x[15] 被污染 → 非空输入的 md5 全错（空串恰好全 0 才蒙对）。
    bytes.push(bitLen & 255, (bitLen >>> 8) & 255, (bitLen >>> 16) & 255,
               (bitLen >>> 24) & 255, 0, 0, 0, 0);

    var a = 1732584193, b = -271733879, c = -1732584194, d = 271733878;
    var x = [];
    for (var off = 0; off < bytes.length; off += 64) {
      for (var j = 0; j < 16; j++) {
        x[j] = bytes[off + j * 4] | (bytes[off + j * 4 + 1] << 8) |
               (bytes[off + j * 4 + 2] << 16) | (bytes[off + j * 4 + 3] << 24);
      }
      var oa = a, ob = b, oc = c, od = d;
      a = ff(a, b, c, d, x[0], 7, -680876936); d = ff(d, a, b, c, x[1], 12, -389564586);
      c = ff(c, d, a, b, x[2], 17, 606105819); b = ff(b, c, d, a, x[3], 22, -1044525330);
      a = ff(a, b, c, d, x[4], 7, -176418897); d = ff(d, a, b, c, x[5], 12, 1200080426);
      c = ff(c, d, a, b, x[6], 17, -1473231341); b = ff(b, c, d, a, x[7], 22, -45705983);
      a = ff(a, b, c, d, x[8], 7, 1770035416); d = ff(d, a, b, c, x[9], 12, -1958414417);
      c = ff(c, d, a, b, x[10], 17, -42063); b = ff(b, c, d, a, x[11], 22, -1990404162);
      a = ff(a, b, c, d, x[12], 7, 1804603682); d = ff(d, a, b, c, x[13], 12, -40341101);
      c = ff(c, d, a, b, x[14], 17, -1502002290); b = ff(b, c, d, a, x[15], 22, 1236535329);
      a = gg(a, b, c, d, x[1], 5, -165796510); d = gg(d, a, b, c, x[6], 9, -1069501632);
      c = gg(c, d, a, b, x[11], 14, 643717713); b = gg(b, c, d, a, x[0], 20, -373897302);
      a = gg(a, b, c, d, x[5], 5, -701558691); d = gg(d, a, b, c, x[10], 9, 38016083);
      c = gg(c, d, a, b, x[15], 14, -660478335); b = gg(b, c, d, a, x[4], 20, -405537848);
      a = gg(a, b, c, d, x[9], 5, 568446438); d = gg(d, a, b, c, x[14], 9, -1019803690);
      c = gg(c, d, a, b, x[3], 14, -187363961); b = gg(b, c, d, a, x[8], 20, 1163531501);
      a = gg(a, b, c, d, x[13], 5, -1444681467); d = gg(d, a, b, c, x[2], 9, -51403784);
      c = gg(c, d, a, b, x[7], 14, 1735328473); b = gg(b, c, d, a, x[12], 20, -1926607734);
      a = hh(a, b, c, d, x[5], 4, -378558); d = hh(d, a, b, c, x[8], 11, -2022574463);
      c = hh(c, d, a, b, x[11], 16, 1839030562); b = hh(b, c, d, a, x[14], 23, -35309556);
      a = hh(a, b, c, d, x[1], 4, -1530992060); d = hh(d, a, b, c, x[4], 11, 1272893353);
      c = hh(c, d, a, b, x[7], 16, -155497632); b = hh(b, c, d, a, x[10], 23, -1094730640);
      a = hh(a, b, c, d, x[13], 4, 681279174); d = hh(d, a, b, c, x[0], 11, -358537222);
      c = hh(c, d, a, b, x[3], 16, -722521979); b = hh(b, c, d, a, x[6], 23, 76029189);
      a = hh(a, b, c, d, x[9], 4, -640364487); d = hh(d, a, b, c, x[12], 11, -421815835);
      c = hh(c, d, a, b, x[15], 16, 530742520); b = hh(b, c, d, a, x[2], 23, -995338651);
      a = ii(a, b, c, d, x[0], 6, -198630844); d = ii(d, a, b, c, x[7], 10, 1126891415);
      c = ii(c, d, a, b, x[14], 15, -1416354905); b = ii(b, c, d, a, x[5], 21, -57434055);
      a = ii(a, b, c, d, x[12], 6, 1700485571); d = ii(d, a, b, c, x[3], 10, -1894986606);
      c = ii(c, d, a, b, x[10], 15, -1051523); b = ii(b, c, d, a, x[1], 21, -2054922799);
      a = ii(a, b, c, d, x[8], 6, 1873313359); d = ii(d, a, b, c, x[15], 10, -30611744);
      c = ii(c, d, a, b, x[6], 15, -1560198380); b = ii(b, c, d, a, x[13], 21, 1309151649);
      a = ii(a, b, c, d, x[4], 6, -145523070); d = ii(d, a, b, c, x[11], 10, -1120210379);
      c = ii(c, d, a, b, x[2], 15, 718787259); b = ii(b, c, d, a, x[9], 21, -343485551);
      a = add32(a, oa); b = add32(b, ob); c = add32(c, oc); d = add32(d, od);
    }
    function le(v) {
      return hex([v & 255, (v >>> 8) & 255, (v >>> 16) & 255, (v >>> 24) & 255]);
    }
    return le(a) + le(b) + le(c) + le(d);
  }

  function pad(n) { return (n < 10 ? '0' : '') + n; }

  function timeFormat(fmt, ts) {
    var d = ts === undefined || ts === null || ts === '' ? new Date() : new Date(Number(ts));
    if (isNaN(d.getTime())) return '';
    return String(fmt)
      .replace(/yyyy/g, d.getFullYear())
      .replace(/yy/g, String(d.getFullYear()).slice(-2))
      .replace(/MM/g, pad(d.getMonth() + 1))
      .replace(/dd/g, pad(d.getDate()))
      .replace(/HH/g, pad(d.getHours()))
      .replace(/mm/g, pad(d.getMinutes()))
      .replace(/ss/g, pad(d.getSeconds()));
  }

  var java = {
    ajax: function (url, opts) { return host('ajax', [String(url), opts ? JSON.stringify(opts) : null]); },
    post: function (url, body, headers) { return host('post', [String(url), String(body == null ? '' : body), headers ? JSON.stringify(headers) : null]); },
    connect: function (url, opts) { return host('connect', [String(url), opts ? JSON.stringify(opts) : null]); },
    head: function (url, opts) { return host('head', [String(url), opts ? JSON.stringify(opts) : null]); },
    ajaxAll: function (urls, opts) { return host('ajaxAll', [JSON.stringify(urls), opts ? JSON.stringify(opts) : null]); },
    getString: function (rule) { return host('getString', [String(rule), String(globalThis.result || '')]); },
    getStringList: function (rule) { return host('getStringList', [String(rule), String(globalThis.result || '')]); },
    getElements: function (rule) { return host('getElements', [String(rule), String(globalThis.result || '')]); },
    getElement: function (rule) { return host('getElement', [String(rule), String(globalThis.result || '')]); },

    md5Encode: function (s) { return md5(s); },
    md5Encode16: function (s) { return md5(s).substring(8, 24); },
    digestHex: function (s) { return md5(s); },
    base64Encode: function (s) { return b64encode(s == null ? '' : String(s)); },
    base64Decode: function (s) { return b64decode(s == null ? '' : String(s)); },
    base64DecodeToByteArray: function (s) { return unhex(hex(utf8Bytes(b64decode(s)))); },
    strToBytes: function (s) { return utf8Bytes(s); },
    hexEncodeToString: function (s) { return hex(utf8Bytes(s)); },
    hexDecodeToString: function (s) { return bytesToStr(unhex(s)); },
    hexDecodeToByteArray: function (s) { return unhex(s); },
    encodeURI: function (s) { return encodeURIComponent(s); },

    timeFormat: function (fmt, ts) { return timeFormat(fmt, ts); },
    timeFormatUTC: function (fmt, ts) { return timeFormat(fmt, ts); },
    randomUUID: function () {
      return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, function (c) {
        var r = Math.random() * 16 | 0;
        return (c === 'x' ? r : (r & 3 | 8)).toString(16);
      });
    },
    t2s: function (s) { return s; },
    toNumChapter: function (s) { var m = String(s).match(/[\d.]+/); return m ? m[0] : ''; },
    log: function (s) { LOGS.push(s); },
    toast: function (s) { LOGS.push(s); },
    longToast: function (s) { LOGS.push(s); },
    put: function (k, v) { KV[String(k)] = v; return v; },
    get: function (k) { return Object.prototype.hasOwnProperty.call(KV, String(k)) ? KV[String(k)] : ''; },
    startBrowser: function (u) { return host('webView', [String(u == null ? '' : u)]); },
    startBrowserAwait: function (u) { return host('webView', [String(u == null ? '' : u)]); },
    webView: function (u) { return host('webView', [String(u == null ? '' : u)]); },
    getWebViewUA: function () { return 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36'; },
    androidId: function () { return 'moyue'; },
    importScript: function (s) { return host('importScript', [String(s == null ? '' : s)]); },
    createSymmetricCrypto: function (t, m, k) { return host('aes', [String(t), String(m), String(k)]); }
  };

  var cache = {
    get: function (k) { return java.get(k); },
    put: function (k, v) { return java.put(k, v); },
    getFromMemory: function (k) { return java.get(k); },
    putMemory: function (k, v) { return java.put(k, v); }
  };

  globalThis.java = java;
  globalThis.cache = cache;
  globalThis.source = { getKey: function () { return ''; } };
})();
''';
