// 文献下载加固的回归测试。
//
// 用户看到的是「无法下载文献，会报错」。真实原因不止一个，这里逐条把它钉死：
//   ① 镜像出错时返回 200 + HTML 错误页 —— 必须报错，不能存成 .pdf；
//   ② 返回 200 但内容为空 —— 必须报错，不能留一个 0 字节文件；
//   ③ Content-Length 声明了却没下满 —— 必须报错并且不留残骸；
//   ④ 正常文件 —— 必须完整落盘，且不残留 `.part`。
//
// 全部对 127.0.0.1 上的临时服务跑，不依赖外网。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/lit/lit_net.dart';

late HttpServer _server;
late Directory _tmp;
late String _base;

/// 每条用例声明要怎么响应。
typedef Responder = Future<void> Function(HttpRequest req);

final Map<String, Responder> _routes = <String, Responder>{};

Future<void> main() async {
  // 会让 flutter_test 装上「所有 HTTP 都返回 400」的 mock HttpClient。
  // 这组用例必须连真 loopback，所以在 setUpAll 里把 overrides 清掉。
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // TestWidgetsFlutterBinding 会把所有 HTTP 请求拦成 400。这里要走真的
    // loopback 服务，否则测的只是那个 mock。
    HttpOverrides.global = null;

    _tmp = await Directory.systemTemp.createTemp('litnet_test');
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _base = 'http://127.0.0.1:${_server.port}';
    _server.listen((req) async {
      final r = _routes[req.uri.path];
      if (r == null) {
        req.response.statusCode = 404;
        await req.response.close();
        return;
      }
      await r(req);
    });
  });

  tearDownAll(() async {
    await _server.close(force: true);
    if (await _tmp.exists()) await _tmp.delete(recursive: true);
  });

  test('正常文件：完整落盘，.part 不残留', () async {
    final body = List<int>.generate(4096, (i) => i % 256);
    _routes['/ok'] = (req) async {
      req.response.headers.contentType = ContentType('application', 'pdf');
      req.response.headers.contentLength = body.length;
      req.response.add(body);
      await req.response.close();
    };

    final out = File('${_tmp.path}/good.pdf');
    var lastGot = 0;
    await LitNet.download(
      Uri.parse('$_base/ok'),
      out,
      onProgress: (got, total) {
        lastGot = got;
        expect(total, body.length);
      },
    );

    expect(await out.exists(), isTrue);
    expect(await out.length(), body.length);
    expect(lastGot, body.length);
    expect(await File('${out.path}.part').exists(), isFalse);
  });

  test('HTML 错误页：报错且不落盘', () async {
    _routes['/html'] = (req) async {
      req.response.headers.contentType = ContentType.html;
      req.response.write('<!doctype html><html><body>File not found</body></html>');
      await req.response.close();
    };

    final out = File('${_tmp.path}/bad.pdf');
    await expectLater(
      LitNet.download(Uri.parse('$_base/html'), out),
      throwsA(
        isA<LitNetException>().having(
          (e) => e.message,
          'message',
          contains('网页'),
        ),
      ),
    );
    expect(await out.exists(), isFalse);
    expect(await File('${out.path}.part').exists(), isFalse);
  });

  test('0 字节：报错且不留文件', () async {
    _routes['/empty'] = (req) async {
      req.response.headers.contentType = ContentType('application', 'pdf');
      req.response.headers.contentLength = 0;
      await req.response.close();
    };

    final out = File('${_tmp.path}/empty.pdf');
    await expectLater(
      LitNet.download(Uri.parse('$_base/empty'), out),
      throwsA(isA<LitNetException>()),
    );
    expect(await out.exists(), isFalse);
    expect(await File('${out.path}.part').exists(), isFalse);
  });

  test('声明长度大于实际：报错，但残骸必须留着给断点续传', () async {
    // 这条必须用裸 socket：dart:io 的 HttpServer 会拒绝「少写」，
    // 而真实的 CDN 掐断连接就是这个样子 —— 声明 99999，只给 1024 就断。
    final raw = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    raw.listen((socket) async {
      socket.listen((_) {}, onError: (Object _) {});
      socket.add(
        utf8.encode(
          'HTTP/1.1 200 OK\r\n'
          'Content-Type: application/pdf\r\n'
          'Content-Length: 99999\r\n'
          'ETag: "v1"\r\n'
          'Connection: close\r\n\r\n',
        ),
      );
      socket.add(List<int>.filled(1024, 7));
      await socket.flush();
      await socket.close();
      await socket.done.catchError((Object _) {});
    });

    final out = File('${_tmp.path}/short.pdf');
    await expectLater(
      LitNet.download(Uri.parse('http://127.0.0.1:${raw.port}/short'), out),
      throwsA(isA<LitNetException>()),
    );
    expect(await out.exists(), isFalse, reason: '正式文件不能出现');

    // 【断点续传的契约】已经收到的 1024 字节必须留在 .part 里，
    // 否则大文件一断就得从 0 重来。
    final part = File('${out.path}.part');
    expect(await part.exists(), isTrue, reason: '断掉就删残骸 = 没有续传');
    expect(await part.length(), 1024);
    // 校验值也要记下：下次靠它发 If-Range，服务端换文件时不拼坏
    final meta = File('${out.path}.part.meta');
    expect(await meta.exists(), isTrue);
    expect(await meta.readAsString(), contains('"v1"'));

    await raw.close();
  });

  test('过小的响应体：当成错误页拒绝', () async {
    _routes['/tiny'] = (req) async {
      req.response.headers.contentType = ContentType('application', 'octet-stream');
      req.response.add(utf8.encode('nope'));
      await req.response.close();
    };

    final out = File('${_tmp.path}/tiny.pdf');
    await expectLater(
      LitNet.download(Uri.parse('$_base/tiny'), out),
      throwsA(isA<LitNetException>()),
    );
    expect(await out.exists(), isFalse);
  });

  test('probe 只读响应头，不把整个响应体读进内存', () async {
    // 服务端在拿到 probe 之后还会继续吐数据；probe 必须立刻断开。
    _routes['/big'] = (req) async {
      req.response.headers.contentType = ContentType('application', 'pdf');
      req.response.headers.contentLength = 8 * 1024 * 1024;
      try {
        for (var i = 0; i < 64; i++) {
          req.response.add(List<int>.filled(128 * 1024, 1));
          await req.response.flush();
        }
        await req.response.close();
      } catch (_) {
        // 客户端先断开是预期行为。
      }
    };

    final sw = Stopwatch()..start();
    final res = await LitNet.probe(Uri.parse('$_base/big'));
    sw.stop();

    expect(res.status, 200);
    expect(res.body, isEmpty);
    expect(res.contentType, contains('pdf'));
    expect(res.length, 8 * 1024 * 1024);
    // probe 的关键是「不读 body」——真读了 8MB 会明显慢得多。这里给一个宽松
    // 上限（4s）：本意是抓「整份读了」的回归，不是测本机速度；高并发跑全量
    // 测试时环回也会被 CPU 争用拖慢，2s 的卡尺太紧会误报。（v1.26.72）
    expect(sw.elapsedMilliseconds, lessThan(4000));
  });

  // Libgen 的下载票据是一次性的：对 `get.php?key=` 发过任何请求（连只读
  // 响应头也算）之后再下就是 500。以前的实现先 probe 拿 Location、再单独
  // 下一次，用户看到的就是「下不下来」。
  //
  // 这里用一个「票据只能用一次」的假镜像把这条钉死：ticket 被请求两次就
  // 回 500，一次走到底（跳转自己改写）必须拿到完整文件。
  test('一次性票据：不能先探测再下，必须一次请求走到底', () async {
    final payload = List<int>.generate(2048, (i) => (i * 7) % 256);
    var ticketHits = 0;

    // 票据页：302 → CDN（模拟 libgen.bz/get.php）
    _routes['/get.php'] = (req) async {
      ticketHits++;
      if (ticketHits > 1) {
        req.response.statusCode = 500;
        await req.response.close();
        return;
      }
      req.response.statusCode = 302;
      // 故意指向 https —— 客户端必须把它改写成 http 才连得上
      req.response.headers.set(
        'location',
        'https://127.0.0.1:${_server.port}/cdn/file.pdf',
      );
      await req.response.close();
    };
    // CDN：200 + 真文件
    _routes['/cdn/file.pdf'] = (req) async {
      req.response.headers.contentType = ContentType('application', 'pdf');
      req.response.headers.contentLength = payload.length;
      req.response.add(payload);
      await req.response.close();
    };

    final out = File('${_tmp.path}/ticket.pdf');
    await LitNet.download(
      Uri.parse('$_base/get.php?md5=x&key=Y'),
      out,
      // CDN 的 https 不可用 → 真实实现里 LibgenSource.rewriteHop 会改 scheme
      rewriteRedirect: (next) => next.replace(scheme: 'http'),
    );

    expect(ticketHits, 1, reason: '票据被请求了 $ticketHits 次，一次性票据会失效');
    expect(await out.length(), payload.length);
    expect(await File('${out.path}.part').exists(), isFalse);
  });

  // ---------- 断点续传 ----------
  //
  // 大 PDF 下到 80% 被网络掐断，用户重来一次不该从 0 开始。
  //
  // 三条契约：
  //   ① 残骸里的字节必须留在 .part，且带 Range 续；
  //   ② 服务端忽略 Range 回 200 时，必须从 0 重写（不能把全量接在残骸后面）；
  //   ③ 服务端换过文件时（If-Range 不匹配 → 回 200），也要从 0 重写。

  /// 起一个支持 Range 的假 CDN，返回 (base, 收到的 Range 头列表)。
  Future<(String, List<String?>)> rangedServer(
    List<int> body, {
    String etag = '"v1"',
    bool honourRange = true,
  }) async {
    final ranges = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final range = req.headers.value(HttpHeaders.rangeHeader);
      ranges.add(range);
      req.response.headers.set(HttpHeaders.etagHeader, etag);
      // 模拟服务端文件变过：客户端带的 If-Range 与当前 ETag 不同就不给续
      final ifRange = req.headers.value('if-range');
      final canResume =
          honourRange &&
          range != null &&
          (ifRange == null || ifRange == etag);
      if (canResume) {
        final start = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
        if (start >= body.length) {
          req.response.statusCode = 416;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes */${body.length}',
          );
          await req.response.close();
          return;
        }
        req.response.statusCode = 206;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${body.length - 1}/${body.length}',
        );
        req.response.headers.contentType = ContentType('application', 'pdf');
        final slice = body.sublist(start);
        req.response.headers.contentLength = slice.length;
        req.response.add(slice);
      } else {
        req.response.headers.contentType = ContentType('application', 'pdf');
        req.response.headers.contentLength = body.length;
        req.response.add(body);
      }
      await req.response.close();
    });
    return ('http://127.0.0.1:${server.port}', ranges);
  }

  test('断点续传：.part 里已有字节 → 发 Range 续传，只补后半段', () async {
    final body = List<int>.generate(3000, (i) => (i * 3) % 256);
    final (base, ranges) = await rangedServer(body);

    final out = File('${_tmp.path}/resume.pdf');
    final part = File('${out.path}.part');
    // 假装上次下到 1800 字节就断了
    await part.writeAsBytes(body.sublist(0, 1800));
    await File('${out.path}.part.meta').writeAsString(
      '3000\n"v1"\n\n',
    );

    var reported = 0;
    await LitNet.download(
      Uri.parse('$base/f'),
      out,
      onProgress: (got, _) => reported = got,
    );

    expect(ranges.first, 'bytes=1800-', reason: '没有发 Range，等于整本重下');
    expect(await out.length(), body.length);
    // 拼出来的必须是完整的原文件，不是「后半段覆盖前半段」
    expect(await out.readAsBytes(), equals(body));
    // 进度要从总进度（1800 + 补的）报，不能从 0 开始跳一下再涨
    expect(reported, body.length);
    expect(await part.exists(), isFalse);
    expect(await File('${out.path}.part.meta').exists(), isFalse);
  });

  test('服务端忽略 Range（回 200）→ 从 0 重写，不拼接', () async {
    final body = List<int>.generate(2000, (i) => i % 256);
    final (base, ranges) = await rangedServer(body, honourRange: false);

    final out = File('${_tmp.path}/noresume.pdf');
    await File('${out.path}.part').writeAsBytes(List<int>.filled(500, 9));
    await File('${out.path}.part.meta').writeAsString('2000\n"v1"\n\n');

    await LitNet.download(Uri.parse('$base/f'), out);

    expect(ranges.first, 'bytes=500-');
    // 关键：结果必须与原始文件逐字节相同。若错误地 append，文件会是
    // 500 个 9 + 整份 body，长度 2500 且内容错乱。
    expect(await out.readAsBytes(), equals(body));
    expect(await out.length(), body.length);
  });

  test('服务端换了文件（If-Range 失配）→ 回 200 全量，结果仍是新文件', () async {
    final body = List<int>.generate(2000, (i) => (i * 11) % 256);
    // 服务端现在的 ETag 是 v2，而残骸记的是 v1 → 不给续
    final (base, _) = await rangedServer(body, etag: '"v2"');

    final out = File('${_tmp.path}/changed.pdf');
    await File('${out.path}.part').writeAsBytes(List<int>.filled(700, 1));
    await File('${out.path}.part.meta').writeAsString('2000\n"v1"\n\n');

    await LitNet.download(Uri.parse('$base/f'), out);
    expect(await out.readAsBytes(), equals(body));
  });

  test('416 且残骸长度正好等于服务端总长 → 直接收工', () async {
    final body = List<int>.generate(1200, (i) => i % 256);
    final (base, _) = await rangedServer(body);

    final out = File('${_tmp.path}/already.pdf');
    // 上次其实全下完了，只差 rename
    await File('${out.path}.part').writeAsBytes(body);
    await File('${out.path}.part.meta').writeAsString('1200\n"v1"\n\n');

    await LitNet.download(Uri.parse('$base/f'), out);
    expect(await out.readAsBytes(), equals(body));
    expect(await File('${out.path}.part').exists(), isFalse);
  });

  // 一次性票据的源（Libgen）不能重放同一个地址：用完的 key 再请求就是 500。
  // 所以自动重试必须先向调用方要一张**新票据**，而不是重试旧 URI。
  test('自动重试会换新票据（replay），而不是重放用完的 key', () async {
    final body = List<int>.generate(1500, (i) => (i * 5) % 256);
    var usedKeys = <String>[];
    // 第一次只给 600 字节就掐断（声明 1500），第二次给全量
    var call = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final key = req.uri.queryParameters['key'] ?? '';
      usedKeys.add(key);
      call++;
      if (call == 1) {
        // 声明 1500 但只给 600 再断开：dart:io 的 HttpResponse 不允许
        // 「少写」，所以接管原始 socket 自己发这段残缺响应。
        final socket = await req.response.detachSocket(writeHeaders: false);
        socket.add(
          utf8.encode(
            'HTTP/1.1 200 OK\r\n'
            'Content-Type: application/pdf\r\n'
            'Content-Length: ${body.length}\r\n'
            'Connection: close\r\n\r\n',
          ),
        );
        socket.add(body.sublist(0, 600));
        await socket.flush();
        await socket.close();
        await socket.done.catchError((Object _) {});
        return;
      }
      // 第二次带 Range，从 600 续上
      final range = req.headers.value(HttpHeaders.rangeHeader);
      final start = range == null
          ? 0
          : int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
      req.response.statusCode = range == null ? 200 : 206;
      req.response.headers.contentType = ContentType('application', 'pdf');
      if (range != null) {
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${body.length - 1}/${body.length}',
        );
      }
      final slice = body.sublist(start);
      req.response.headers.contentLength = slice.length;
      req.response.add(slice);
      await req.response.close();
    });
    final base = 'http://127.0.0.1:${server.port}';

    var ticketSeq = 0;
    final out = File('${_tmp.path}/retry.pdf');
    await LitNet.download(
      Uri.parse('$base/get.php?key=k0'),
      out,
      retries: 2,
      replay: () async {
        ticketSeq++;
        return Uri.parse('$base/get.php?key=k$ticketSeq');
      },
    );

    expect(await out.readAsBytes(), equals(body));
    // 两次请求必须用不同的 key —— 重放同一个 key 在真 Libgen 上就是 500
    expect(usedKeys, ['k0', 'k1']);
    await server.close(force: true);
  });

  test('硬失败不重试：拿到网页就立刻报错，不做无意义的重试', () async {
    var hits = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      hits++;
      req.response.headers.contentType = ContentType.html;
      req.response.write('<html><body>File not found</body></html>');
      await req.response.close();
    });

    final out = File('${_tmp.path}/nope.pdf');
    await expectLater(
      LitNet.download(
        Uri.parse('http://127.0.0.1:${server.port}/x'),
        out,
        retries: 3,
      ),
      throwsA(isA<LitNetException>()),
    );
    expect(hits, 1, reason: '硬失败被重试了 $hits 次，用户白等');
    await server.close(force: true);
  });

  // 「下载了转半天不出结果」的根因：CDN 发完响应头就不再吐数据，而流读取
  // 用的是 10 分钟的 timeout —— 于是干等十分钟，配上重试就是半小时转圈。
  // 有了 stallTimeout，几秒内就判定这条链死了、把已收字节留在 .part。
  test('停在半路（发完头不吐数据）：stallTimeout 内放弃，不干等', () async {
    final raw = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    raw.listen((socket) async {
      socket.listen((_) {}, onError: (Object _) {});
      socket.add(
        utf8.encode(
          'HTTP/1.1 200 OK\r\n'
          'Content-Type: application/pdf\r\n'
          'Content-Length: 1048576\r\n'
          'Connection: close\r\n\r\n',
        ),
      );
      // 先给 512 字节，然后装死（连接不关、也不再发）
      socket.add(List<int>.filled(512, 3));
      await socket.flush();
      // 不 close：模拟 CDN 卡在那里
      await Future<void>.delayed(const Duration(seconds: 6));
      await socket.close().catchError((Object _) {});
    });

    final out = File('${_tmp.path}/stall.pdf');
    final sw = Stopwatch()..start();
    await expectLater(
      LitNet.download(
        Uri.parse('http://127.0.0.1:${raw.port}/stall'),
        out,
        stallTimeout: const Duration(milliseconds: 600),
        retries: 0,
      ),
      throwsA(isA<LitNetException>()),
    );
    sw.stop();
    // 停滞 600ms 就该放手，绝不能等满 10 分钟。上限放到 6s：本意是抓「完全
    // 没做停滞检测、干等十分钟」的回归，而不是测本机精确耗时；高并发全量跑
    // 时环回也会被 CPU 争用拖慢，4s 的卡尺偏紧。（v1.26.72）
    expect(sw.elapsedMilliseconds, lessThan(6000), reason: '停滞检测没生效，干等了 ${sw.elapsedMilliseconds}ms');
    // 已收到的 512 字节必须留着续传
    final part = File('${out.path}.part');
    expect(await part.exists(), isTrue);
    expect(await part.length(), 512);
    await raw.close();
  });

  // 服务端不给 Content-Length：进度百分比是 null，但**字节数必须报上来**，
  // 否则界面只能显示一条永远不动的不确定条，用户看不出到底在不在下载。
  test('无 Content-Length：进度回调仍报已下载字节数', () async {
    final chunk = List<int>.generate(3000, (i) => i % 256);
    _routes['/nolength'] = (req) async {
      req.response.headers.contentType = ContentType('application', 'pdf');
      // 关键：不设 contentLength → chunked，total 会是 -1
      req.response.add(chunk);
      await req.response.close();
    };

    final out = File('${_tmp.path}/nolength.pdf');
    var maxGot = 0;
    final totals = <int>{};
    await LitNet.download(
      Uri.parse('$_base/nolength'),
      out,
      onProgress: (got, total) {
        maxGot = got;
        totals.add(total);
      },
    );

    expect(await out.length(), chunk.length);
    expect(maxGot, chunk.length, reason: '没有长度时也得报已下载字节');
    // total 应该是 -1（或 ≤0），不是被错算成正数
    expect(totals.every((t) => t <= 0), isTrue);
  });
}