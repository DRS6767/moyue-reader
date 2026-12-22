/// 文献源的网络层：可控重定向、可控编码、可控超时。
///
/// 为什么要绕开 `package:http`：Libgen 的下载链是
/// `libgen.bz/get.php` → 302 → `cdn5.booksdl.lc`，而该 CDN 的 **HTTPS 被
/// SNI 阻断、HTTP 却是通的**。所以必须能"不跟随重定向"，拿到 Location 之后
/// 自己把 scheme 改写成 http 再下。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/atomic_io.dart';

class LitRes {
  final int status;

  /// 不跟随重定向时，这里是 `Location`。
  final String? location;

  /// 空表示「只探测了响应头」（见 [LitNet.probe]）。
  final List<int> body;

  /// 响应体类型与长度（探测时才知道文件是不是真的来了）。
  final String contentType;
  final int length;

  const LitRes(
    this.status,
    this.location,
    this.body, {
    this.contentType = '',
    this.length = -1,
  });

  /// 先用 UTF-8，失败再退回 latin1（部分镜像的表单页是俄文 1251，字符不会崩，只是乱码）。
  String get text {
    try {
      return utf8.decode(body);
    } catch (_) {
      return latin1.decode(body, allowInvalid: true);
    }
  }

  bool get ok => status >= 200 && status < 300;
}

class LitNet {
  static const ua =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

  static final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..autoUncompress = true
    ..userAgent = ua;

  static final RegExp _kRangeTotalRe = RegExp(r'/\s*(\d+)\s*$');
  static final RegExp _kContentRangeRe = RegExp(r'bytes\s+(\d+)-(\d+)/(\d+|\*)');

  static Map<String, String> baseHeaders({String? referer}) => {
    'User-Agent': ua,
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
    'Referer': ?referer,
  };

  /// GET 整个响应体。`follow: false` 时不跟随 302，直接返回 Location。
  static Future<LitRes> get(
    Uri uri, {
    Map<String, String>? headers,
    bool follow = true,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final req = await _client
        .getUrl(uri)
        .timeout(timeout, onTimeout: () => throw TimeoutException('连接超时'));
    req
      ..followRedirects = follow
      ..maxRedirects = 5;
    (headers ?? baseHeaders()).forEach(req.headers.set);
    final res = await req.close().timeout(timeout);
    final bytes = await res
        .fold<List<int>>(<int>[], (a, b) => a..addAll(b))
        .timeout(timeout);
    final loc = res.headers.value(HttpHeaders.locationHeader);
    return LitRes(
      res.statusCode,
      loc,
      bytes,
      contentType: res.headers.value(HttpHeaders.contentTypeHeader) ?? '',
      length: res.contentLength,
    );
  }

  /// 只拿响应头：不读 body。用于「探测跳转 / 判断能不能下」。
  ///
  /// 为什么不能复用 [get]：Libgen 的 `get.php` 有时会**直接返回整个文件**
  /// （200 + 几 MB 二进制）。用 [get] 探测就会把整本 PDF 读进内存再丢掉，
  /// 然后 [download] 再下一次——大书直接 OOM / 超时，用户看到的就是
  /// 「下载失败」。这里拿完 header 立刻关连接。
  static Future<LitRes> probe(
    Uri uri, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final req = await _client
        .getUrl(uri)
        .timeout(timeout, onTimeout: () => throw TimeoutException('连接超时'));
    req
      ..followRedirects = false
      ..maxRedirects = 0;
    (headers ?? baseHeaders()).forEach(req.headers.set);
    final res = await req.close().timeout(timeout);
    final loc = res.headers.value(HttpHeaders.locationHeader);
    final type = res.headers.value(HttpHeaders.contentTypeHeader) ?? '';
    final len = res.contentLength;
    // 关键：不读 body。直接丢弃，连接立刻释放。
    await _drainQuiet(res, timeout);
    return LitRes(
      res.statusCode,
      loc,
      const <int>[],
      contentType: type,
      length: len,
    );
  }

  /// 带失败重试的 GET。文献站普遍有 CDN 抖动，一次失败不代表源坏了。
  static Future<LitRes> getRetry(
    Uri uri, {
    Map<String, String>? headers,
    bool follow = true,
    int tries = 3,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    Object? last;
    for (var i = 0; i < tries; i++) {
      try {
        final r = await get(
          uri,
          headers: headers,
          follow: follow,
          timeout: timeout,
        );
        // 307/308 也会出现（Libgen 的 get.php 就是 307），只要带 Location 都算成功。
        if (r.ok || (r.status >= 300 && r.status < 400 && r.location != null)) {
          return r;
        }
        last = 'HTTP ${r.status}';
      } catch (e) {
        last = e;
      }
      if (i < tries - 1) {
        await Future<void>.delayed(Duration(milliseconds: 400 * (i + 1)));
      }
    }
    throw LitNetException('请求失败：$uri（$last）');
  }

  /// 流式落盘，边写边回报进度（`total <= 0` 表示服务端没给长度）。
  ///
  /// 三条防线，缺一条用户就会看到「下载失败」：
  ///   1. **content-type 白名单**：Libgen 的 CDN 出错时返回 200 + HTML 错误页，
  ///      不校验就会把一张网页存成 .pdf，打开时才发现是坏文件；
  ///   2. **失败即清场**：中途异常 / 0 字节 / 类型不对，都把半截文件删掉，
  ///      否则下次「已下载」判定会命中这个残骸；
  ///   3. **长度核对**：服务端给了 Content-Length 就必须下满，短了就重试逻辑
  ///      能看出失败，而不是静默留一个截断的 PDF。
  ///
  /// [rewriteRedirect] 传了就改成**手动跟跳**：每一跳都交给你改写目标再发下一次。
  /// Libgen 必须这么做——它的票据是**一次性**的，一旦对 `get.php?key=` 发过请求
  /// （哪怕只读响应头），再用同一个 key 就是 500。所以不能「先探测拿 Location，
  /// 再单独下一次」，只能一次请求走到底：拿到 302 就地改写 scheme 接着走，
  /// 拿到 200 就把**同一个响应体**流到磁盘。
  ///
  /// 【断点续传】中断后重来时 `.part` 里已有的字节不会被丢：
  ///   - 先看 `.part` 的长度当续传点，发 `Range: bytes=N-`；
  ///   - 服务端回 206 就接在后面写，回 200 说明它不支持 Range（或文件变了），
  ///     老老实实从 0 重写；
  ///   - 同时把 ETag / Last-Modified 记进 `.part.meta`，下次续传带 `If-Range`，
  ///     服务端文件一旦变化就会退回 200 全量，**不会把新文件的头接在旧文件的尾上**
  ///     拼出一个能打开但内容错乱的文件；
  ///   - 回 416 且本地长度正好等于服务端总长，说明上次其实已经下完了（只是没来得及
  ///     rename），直接收工。
  ///
  /// [retries] > 0 时对「可恢复」的失败（网络断、HTTP 5xx、下不完整）自动重来，
  /// 每次重来都从新位置续。一次性票据不能重放同一个地址，所以 [replay] 存在时
  /// 每次重试都会先问调用方要一个新地址。
  ///
  /// [stallTimeout] 是**停滞上限**：连接建立后，如果这么长时间一个字节都没来，
  /// 就判定这条链死了、抛 [_Incomplete] 让外层续传重试。
  ///
  /// 为什么必须单独抽出来：原来这里用的是 [timeout]（默认 10 分钟）当
  /// 「两个 chunk 之间」的超时 —— 而 `Stream.timeout` 恰恰就是管事件间隔的。
  /// 于是 CDN 发完响应头就不动（Libgen 的 booksdl 深夜很常见）时，用户要
  /// 干等 10 分钟，配上 `retries: 2` 就是半小时的「下载中…转圈」，既不算失败
  /// 也没进展 —— 用户报的「下载了转半天不出结果」就是它。改成 25 秒停滞即
  /// 放弃本次尝试（已落盘的字节留在 `.part`，下一次从断点续，不白等）。
  static Future<void> download(
    Uri uri,
    File out, {
    Map<String, String>? headers,
    void Function(int received, int total)? onProgress,
    Duration timeout = const Duration(minutes: 10),
    Duration stallTimeout = const Duration(seconds: 25),
    Uri Function(Uri next)? rewriteRedirect,
    bool resume = true,
    int retries = 0,
    Future<Uri> Function()? replay,
    LitCancel? cancel,

    /// 【v1.26.40】允许 `text/plain` 通过类型闸门。
    ///
    /// 默认不允许：`text/plain` 与「错误页」在 header 上无法区分，
    /// 而 Libgen 那类镜像出错时正好会回一张纯文本页面。
    /// 但 GitHub 的 raw 链接对 `.txt` 书**就是** `text/plain`（且 404
    /// 会给状态码，不是 200 的伪装页），所以只有走 GitHub 那条路才放开。
    bool allowPlainText = false,
  }) async {
    final part = File('${out.path}.part');
    final metaFile = File('${out.path}.part.meta');
    var target = uri;
    var attempt = 0;
    while (true) {
      try {
        await _fetch(
          target,
          out,
          part,
          metaFile,
          headers: headers,
          onProgress: onProgress,
          timeout: timeout,
          stallTimeout: stallTimeout,
          rewriteRedirect: rewriteRedirect,
          resume: resume,
          cancel: cancel,
          allowPlainText: allowPlainText,
        );
        return;
      } catch (e) {
        // 用户主动取消：残骸留着，但不重试也不当失败
        if (cancel?.isCancelled ?? false) {
          throw LitNetException('已取消下载（已下部分保留，可继续）');
        }
        // 不可恢复的失败（拿到网页 / 0 字节 / 文件太小）直接抛，重试没意义
        if (e is! _Incomplete) rethrow;
        if (attempt >= retries) throw LitNetException('$e');
        attempt++;
        if (replay != null) {
          // 一次性票据：必须换一张新的，重放旧地址只会继续 500
          target = await replay();
        }
        await Future<void>.delayed(Duration(milliseconds: 400 * attempt));
      }
    }
  }

  /// 一次下载尝试（含跟跳）。正常返回 = 文件已经落到 [out]。
  ///
  /// 中途断掉时抛 [_Incomplete] 而**不删** `.part`——那是续传的本钱。
  static Future<void> _fetch(
    Uri uri,
    File out,
    File part,
    File metaFile, {
    Map<String, String>? headers,
    void Function(int received, int total)? onProgress,
    required Duration timeout,
    required Duration stallTimeout,
    Uri Function(Uri next)? rewriteRedirect,
    required bool resume,
    LitCancel? cancel,
    bool allowPlainText = false,
  }) async {
    // 续传点：.part 里已经有几个字节就从哪儿接着要
    var offset = 0;
    if (resume && await part.exists()) {
      offset = await part.length();
      if (offset < 0) offset = 0;
    }
    // 上次记下的校验值，用来发 If-Range
    final prev = offset > 0 ? await LitPartial.read(metaFile) : null;

    var target = uri;
    var hops = 0;
    while (true) {
      final req = await _client
          .getUrl(target)
          .timeout(const Duration(seconds: 20));
      req
        ..followRedirects = rewriteRedirect == null
        ..maxRedirects = 5;
      (headers ?? baseHeaders()).forEach(req.headers.set);
      if (offset > 0) {
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
        final v = prev?.ifRange ?? '';
        // 服务端文件变了就退 200，不会拿新头接旧尾拼出坏文件
        if (v.isNotEmpty) req.headers.set('If-Range', v);
      }

      final res = await req.close().timeout(const Duration(seconds: 40));
      final loc = res.headers.value(HttpHeaders.locationHeader);

      if (rewriteRedirect != null &&
          res.statusCode >= 300 &&
          res.statusCode < 400 &&
          loc != null) {
        await _drainQuiet(res, stallTimeout);
        if (++hops > 6) throw LitNetException('跳转次数过多（>6）');
        final raw = Uri.parse(loc);
        final next = raw.hasScheme ? raw : target.resolveUri(raw);
        target = rewriteRedirect(next);
        continue;
      }

      // 416：要的范围超过了文件长度。两种可能——残骸其实已经完整（收工），
      // 或者本地残骸比服务端文件还长（丢掉重下）。
      if (res.statusCode == 416) {
        final cr = res.headers.value(HttpHeaders.contentRangeHeader) ?? '';
        final t =
            int.tryParse(
              _kRangeTotalRe.firstMatch(cr)?.group(1) ?? '',
            ) ??
            -1;
        await _drainQuiet(res, stallTimeout);
        if (t > 0 && offset == t) {
          await _commit(part, out, metaFile);
          return;
        }
        await _discard(part);
        await _discard(metaFile);
        throw _Incomplete('续传点无效（HTTP 416），已从头重下');
      }

      if (res.statusCode < 200 || res.statusCode >= 300) {
        await _drainQuiet(res, stallTimeout);
        throw _Incomplete('下载失败：HTTP ${res.statusCode}');
      }

      // ① 类型闸门：HTML / JSON / 纯文本都不是书。
      final type = (res.headers.value(HttpHeaders.contentTypeHeader) ?? '')
          .toLowerCase();
      final blocked = allowPlainText
          // 放开纯文本时，仍然拦真正的网页与 JSON（它们才是一眼可辨的错误页）
          ? _htmlTypes.where((t) => t != 'text/plain')
          : _htmlTypes;
      if (blocked.any(type.contains)) {
        final page = await res
            .transform(const Utf8Decoder(allowMalformed: true))
            .join()
            .timeout(const Duration(seconds: 15))
            .catchError((Object _) => '');
        // 拿到网页 = 链接彻底失效，残骸留着也没用
        await _discard(part);
        await _discard(metaFile);
        throw LitNetException(
          '下载失败：拿到的是一张网页，不是文件'
          '${_hintFromHtml(page)}',
        );
      }

      // 206 = 服务端接了 Range；200 = 忽略 Range（或本来就没续传），从头写
      var appending = res.statusCode == 206 && offset > 0;
      var total = res.contentLength;
      if (appending) {
        final cr = res.headers.value(HttpHeaders.contentRangeHeader) ?? '';
        final m = _kContentRangeRe.firstMatch(cr);
        if (m == null || int.tryParse(m.group(1)!) != offset) {
          // 服务端给的起点和我们要求的不一致：不敢接，重来
          await _drainQuiet(res, stallTimeout);
          await _discard(part);
          await _discard(metaFile);
          throw _Incomplete('服务端返回的续传区间异常，已从头重下');
        }
        final t = m.group(3);
        total = t == '*' ? -1 : (int.tryParse(t ?? '') ?? -1);
      } else {
        offset = 0;
      }

      await out.parent.create(recursive: true);

      // 校验值要在**开始写之前**记下：中途断掉时这份 meta 就是下次
      // 发 If-Range 的依据。写晚一步（下完才写）等于永远没有 If-Range，
      // 服务端换了文件就会把新头接到旧尾上。
      await LitPartial.write(
        metaFile,
        LitPartial(
          total: total,
          etag: res.headers.value(HttpHeaders.etagHeader) ?? '',
          lastModified: res.headers.value(HttpHeaders.lastModifiedHeader) ?? '',
        ),
      );

      // 先写 .part，写完整了再 rename：中途被杀进程也不会留下「看起来下好了」的残骸。
      final sink = part.openWrite(
        mode: appending ? FileMode.append : FileMode.write,
      );
      var got = 0;
      var flushed = 0;
      try {
        // 关键：这里用 [stallTimeout] 而不是 [timeout]。`Stream.timeout`
        // 管的是「两个事件之间」的间隔，用 10 分钟的 timeout 等于「CDN 发完
        // 响应头就不动时要干等 10 分钟」。改成 25 秒停滞即中断本次尝试，
        // 已收字节留在 .part，外层续传重试即可 —— 这才叫「转一会儿就有结果
        // （要么继续下、要么报错让你重试）」，而不是无限转圈。
        await for (final chunk in res.timeout(stallTimeout)) {
          // 取消要在**写下一个 chunk 之前**看：这样已经落盘的字节是干净的
          // 前缀，续传点不会落在半个 chunk 上。
          if (cancel?.isCancelled ?? false) {
            await sink.flush();
            await sink.close().catchError((Object _) {});
            throw _Incomplete('已取消');
          }
          sink.add(chunk);
          got += chunk.length;
          onProgress?.call(offset + got, total);
          // 每 1MB 落一次盘：进程被杀时最多丢这 1MB，不用整本重来
          if (got - flushed >= 1 << 20) {
            await sink.flush();
            flushed = got;
          }
        }
        await sink.flush();
      } catch (e) {
        await sink.close().catchError((Object _) {});
        // 已经收到的字节**留着**，下次从这里续
        throw _Incomplete('下载中断：$e');
      }
      await sink.close();

      final size = offset + got;

      // ② 空文件 / 短文件都不算成功。
      if (size == 0) {
        await _discard(part);
        await _discard(metaFile);
        throw LitNetException('下载到 0 字节');
      }
      if (got == 0) throw _Incomplete('这次一个字节都没收到');
      if (total > 0 && size < total) {
        // 没下满：残骸有用，下次续
        throw _Incomplete('下载不完整：$size / $total 字节');
      }
      if (size < 512) {
        await _discard(part);
        await _discard(metaFile);
        throw LitNetException('文件过小（$size 字节），不是有效文献');
      }

      // 记下校验值：下次续传靠 If-Range 判断服务端文件有没有变
      // （本次已在下笔前写过，这里不再重复）
      await _commit(part, out, metaFile);
      return;
    }
  }

  /// `.part` → 正式文件名。
  static Future<void> _commit(File part, File out, File metaFile) async {
    if (await out.exists()) await out.delete();
    await part.rename(out.path);
    await _discard(metaFile);
  }

  /// 错误页里经常写着原因（"not found" / "daily limit"），抓出来给用户看。
  static String _hintFromHtml(String page) {
    if (page.isEmpty) return '';
    final lower = page.toLowerCase();
    if (lower.contains('not found') || lower.contains('file not exist')) {
      return '（文件已从镜像移除）';
    }
    if (lower.contains('limit') || lower.contains('too many')) {
      return '（镜像限流，稍后重试）';
    }
    return '';
  }

  /// 丢掉响应体时也必须设上限：只回响应头再卡住 body 的镜像/错误页
  /// 会让 `drain()` 永远等下去。超时后主动取消订阅并断开这条连接。
  static Future<void> _drainQuiet(
    HttpClientResponse res,
    Duration timeout,
  ) async {
    final done = Completer<void>();
    final sub = res.listen(
      (_) {},
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
      onError: (Object _) {
        if (!done.isCompleted) done.complete();
      },
      cancelOnError: true,
    );
    try {
      await done.future.timeout(timeout);
    } catch (_) {
      await sub.cancel().catchError((Object _) {});
    }
  }

  static Future<void> _discard(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// 会被当成「错误页」的 content-type。
  static const List<String> _htmlTypes = <String>[
    'text/html',
    'application/xhtml',
    'application/json',
    'text/plain',
  ];
}

/// 取消下载：由调用方持有，传进 [LitNet.download] 的 [cancel]。
///
/// 为什么不用 Future.cancel：dart:io 的 `HttpClientRequest` 没有中止 API，
/// 能打断的只有「正在等数据的 for 循环」。所以放弃时立刻抛，由 `_fetch`
/// 把**已收到的字节留在 `.part`**——取消 ≠ 白下，下次点继续还是从断点起。
class LitCancel {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

class LitNetException implements Exception {
  final String message;

  /// 失败时**还值得让用户点一下**的页面地址（原文落地页 / 详情页）。
  ///
  /// 为什么单独存一个字段、而不是塞进 [message] 让界面去正则抠：文案是要给人
  /// 读的，链接是要给按钮用的，两者的生命周期不一样（文案会被改写、翻译、
  /// 拼接，链接不能）。以前放在文案里，界面只能靠「有没有 http 子串」猜，
  /// 一旦文案里多出一句镜像说明，就会抠到错的那条。
  ///
  /// 为 null 表示这次失败没有可去的页面（超时、404、格式不对）。
  final String? landingUrl;

  LitNetException(this.message, {this.landingUrl});

  @override
  String toString() => message;
}

/// 「这次没下完，但残骸还能续」——只有这种情况才值得自动重试。
///
/// 和 [LitNetException] 分开：拿到网页 / 0 字节 / 文件太小是**硬失败**，
/// 重试只会把同样的错误再跑一遍；网络断、5xx、没下满才是可恢复的。
class _Incomplete implements Exception {
  final String message;
  _Incomplete(this.message);
  @override
  String toString() => message;
}

/// `.part.meta` 的内容：续传时用来发 `If-Range`，判断服务端文件有没有换过。
class LitPartial {
  final int total;

  /// ETag 优先（更强），没有就退回 Last-Modified。
  final String etag;
  final String lastModified;

  const LitPartial({
    required this.total,
    this.etag = '',
    this.lastModified = '',
  });

  /// If-Range 只接受单个强校验值：强 ETag 用它，否则用日期。
  String get ifRange {
    final e = etag.trim();
    if (e.isNotEmpty && !e.startsWith('W/')) return e;
    return lastModified.trim();
  }

  static Future<LitPartial?> read(File f) async {
    try {
      if (!await f.exists()) return null;
      final text = await f.readAsString();
      final lines = text.split('\n');
      if (lines.length < 4) return null;
      return LitPartial(
        total: int.tryParse(lines[0]) ?? -1,
        etag: lines[1],
        lastModified: lines[2],
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> write(File f, LitPartial p) async {
    try {
      await atomicWriteString(
        f,
        '${p.total}\n${p.etag}\n${p.lastModified}\n${DateTime.now().toIso8601String()}\n',
      );
    } catch (_) {
      // 记不下校验值不影响本次下载成功，只是下次续传退化成全量
    }
  }
}
