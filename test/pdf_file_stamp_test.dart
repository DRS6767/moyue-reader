import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/pdf_bridge.dart';
import 'package:moyue_reader/ui/pdf_render_scheduler.dart';

/// B2 遗留项「同路径换文件的磁盘旧图防护」测试。
///
/// 覆盖：
/// a. 同路径 stamp A→B：B 读不到 A 的图，trim 清掉 A 的图；
/// b. 调度器 docId 含 stamp 时，开 A 关 A 开 B 的迟到结果被丢弃；
/// c. `PdfBridge.open` 解析 `stamp` 字段；
/// d. 无 stamp 兼容旧路径（老格式可读写，trim 清旧宽度 / 老老格式）；
/// e. `trimPages` 文件命名匹配（临时目录真实文件）。
///
/// 磁盘缓存走真实 `PdfPageCache`：目录落在系统临时目录下的唯一书指纹子目录，
/// 不依赖 Android 原生通道（`Native.filesDir()` 在通道不可用时退回临时目录）。

String _bookKey() => 'stamp-${DateTime.now().microsecondsSinceEpoch}-$pid';

Future<void> _pump([int times = 6]) async {
  for (var i = 0; i < times; i++) {
    await Future<void>(() {});
  }
}

class _FakeRenderSink implements PdfRenderSink {
  final List<PdfRequest> submitted = [];
  Completer<Uint8List>? hang;

  @override
  Future<Uint8List> render(PdfRequest request) {
    submitted.add(request);
    final h = hang;
    if (h != null) return h.future;
    return Future.value(
      Uint8List(16)..fillRange(0, 16, request.index & 0xff),
    );
  }
}

class _FakeDiskSink implements PdfDiskSink {
  final Map<int, Uint8List> store = {};

  @override
  Future<Uint8List?> read(PdfRequest request) async => store[request.index];

  @override
  Future<void> write(PdfRequest request, Uint8List bytes) async {
    store[request.index] = bytes;
  }

  @override
  Future<void> trim(
    String docId,
    Set<int> keep, {
    required int pixelWidth,
  }) async {
    store.removeWhere((k, _) => !keep.contains(k));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pdfChannel = MethodChannel('moyue/pdf');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pdfChannel, null);
  });

  test('c. PdfBridge.open 解析 stamp 字段，会话与页数一并回填', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pdfChannel, (call) async {
      if (call.method == 'open') {
        return <String, dynamic>{
          'pageCount': 5,
          'width': 595,
          'height': 842,
          'session': 3,
          'stamp': '1700000000000-12345',
        };
      }
      return null;
    });

    final doc = await PdfBridge.open('/tmp/x.pdf');
    expect(doc.fileStamp, '1700000000000-12345');
    expect(doc.session, 3);
    expect(doc.pageCount, 5);
  });

  test('c. PdfBridge.open 通道未返回 stamp 时退化为兼容空串', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pdfChannel, (call) async {
      if (call.method == 'open') {
        return <String, dynamic>{
          'pageCount': 2,
          'width': 595,
          'height': 842,
          'session': 1,
        };
      }
      return null;
    });

    final doc = await PdfBridge.open('/tmp/y.pdf');
    expect(doc.fileStamp, '');
  });

  test('a. 同路径 stamp A→B：B 读不到 A 的图，trim 清掉 A 的图', () async {
    final key = _bookKey();
    final cacheA = PdfPageCache(key, fileStamp: '111-100');
    final bytesA = Uint8List(16)..fillRange(0, 16, 0xAA);
    await cacheA.write(0, bytesA, width: 1000);

    // 同签名能读到自己写的图。
    expect(await cacheA.read(0, width: 1000), equals(bytesA));

    // 同一路径被替换成新文件：换上 B 签名。
    final cacheB = PdfPageCache(key, fileStamp: '222-200');
    expect(
      await cacheB.read(0, width: 1000),
      isNull,
      reason: 'B 不能读到 A 留下的页图',
    );

    final bytesB = Uint8List(16)..fillRange(0, 16, 0xBB);
    await cacheB.write(0, bytesB, width: 1000);
    expect(await cacheB.read(0, width: 1000), equals(bytesB));

    // trim 按 B 签名保留：A 的孤儿文件必须被清掉。
    await cacheB.trimPages({0}, width: 1000);

    final dir = await cacheB.dir();
    final names = await dir.list().map((e) => e.uri.pathSegments.last).toList();
    expect(names, contains('0_w1000_s222-200.png'));
    expect(
      names,
      isNot(contains('0_w1000_s111-100.png')),
      reason: '旧签名孤儿图已被 trim 清掉',
    );
  });

  test('d. 无 stamp 兼容旧路径：老格式可读写，trim 清旧宽度与老老格式', () async {
    final key = _bookKey();
    final cache = PdfPageCache(key); // fileStamp 缺省 ''，走老格式
    final bytes = Uint8List(16)..fillRange(0, 16, 0x01);
    await cache.write(1, bytes, width: 1000);
    expect(await cache.read(1, width: 1000), equals(bytes));

    // 旧宽度图 + 老老格式（无宽度）文件。
    await cache.write(
      1,
      Uint8List(16)..fillRange(0, 16, 0x02),
      width: 1600,
    );
    final dir = await cache.dir();
    await File('${dir.path}/2.png').writeAsBytes(Uint8List(8));

    await cache.trimPages({1}, width: 1000);

    final names = await dir.list().map((e) => e.uri.pathSegments.last).toList();
    expect(names, contains('1_w1000.png'));
    expect(names, isNot(contains('1_w1600.png')));
    expect(names, isNot(contains('2.png')));
  });

  test('e. trimPages 按命名区分新签名 / 旧签名 / 旧宽度 / 老格式', () async {
    final key = _bookKey();
    final cache = PdfPageCache(key, fileStamp: 'A-stamp');
    final dir = await cache.dir();

    final fixtures = <String, bool>{
      // 保留：当前页 + 当前宽度 + 当前签名。
      '0_w1000_sA-stamp.png': true,
      // 删除：旧签名。
      '0_w1000_sB-stamp.png': false,
      // 删除：旧宽度。
      '0_w1600_sA-stamp.png': false,
      // 删除：不在 keep 集合。
      '1_w1000_sA-stamp.png': false,
      // 删除：老宽度格式（当前有签名）。
      '0_w1000.png': false,
      // 删除：老老格式（无宽度）。
      '0.png': false,
      // 非 png / 无法解析：不动。
      'notes.txt': true,
    };
    for (final name in fixtures.keys) {
      await File('${dir.path}/$name').writeAsBytes(Uint8List(4));
    }

    await cache.trimPages({0}, width: 1000);

    final names = await dir.list().map((e) => e.uri.pathSegments.last).toSet();
    fixtures.forEach((name, keep) {
      expect(
        names.contains(name),
        keep,
        reason: '文件 $name 应 ${keep ? '保留' : '删除'}',
      );
    });
  });

  test('b. 调度器 docId 含 stamp：开 A 关 A 开 B，A 的迟到结果被丢弃', () async {
    final sinkA = _FakeRenderSink();
    final a = PdfRenderScheduler(
      docId: '/x.pdf|stampA',
      renderSink: sinkA,
      diskSink: _FakeDiskSink(),
    );
    a.configureDoc(count: 10);

    final hangA = Completer<Uint8List>();
    sinkA.hang = hangA;
    a.updateViewport(visible: [3], neighbors: const [], pixelWidth: 1000);
    await _pump();
    expect(sinkA.submitted.length, 1);
    expect(sinkA.submitted.first.docId, '/x.pdf|stampA');

    a.close();

    final sinkB = _FakeRenderSink();
    final b = PdfRenderScheduler(
      docId: '/x.pdf|stampB',
      renderSink: sinkB,
      diskSink: _FakeDiskSink(),
    );
    b.configureDoc(count: 10);
    final readyB = <int>[];
    b.onReady = (i, _) => readyB.add(i);
    b.updateViewport(visible: [3], neighbors: const [], pixelWidth: 1000);
    await _pump();
    expect(sinkB.submitted.length, 1);
    expect(sinkB.submitted.first.docId, '/x.pdf|stampB');

    hangA.complete(Uint8List(16));
    await _pump();

    expect(a.renderDiscardedCount, 1);
    expect(readyB, contains(3));
    expect(b.residentPages, contains(3));
  });
}
