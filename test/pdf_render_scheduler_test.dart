import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/pdf_render_scheduler.dart';

/// B2 调度器测试：假桥接 / 假渲染器直接驱动真实 `PdfRenderScheduler`。
/// 计数全部是确定性的，不伪造真机耗时。

class FakeRenderSink implements PdfRenderSink {
  FakeRenderSink({this.pageSize = 1024, this.shouldFail});

  final int pageSize;
  final bool Function(int index)? shouldFail;
  final List<PdfRequest> submitted = [];
  int failCount = 0;

  /// 非空时首个（以及后续所有）渲染挂起，直到测试放行。
  Completer<Uint8List>? hang;

  @override
  Future<Uint8List> render(PdfRequest request) {
    submitted.add(request);
    final h = hang;
    if (h != null) return h.future;
    if (shouldFail != null && shouldFail!(request.index)) {
      failCount++;
      return Future.error(FormatException('boom ${request.index}'));
    }
    return Future.value(
      Uint8List(pageSize)..fillRange(0, pageSize, request.index & 0xff),
    );
  }
}

class DiskEntry {
  DiskEntry(this.bytes, this.width);
  final Uint8List bytes;
  final int width;
}

class FakeDiskSink implements PdfDiskSink {
  final Map<int, DiskEntry> store = {};
  final Set<int> corrupt = {};
  final List<int> writes = [];
  bool writeFails = false;

  @override
  Future<Uint8List?> read(PdfRequest request) async {
    await Future<void>(() {});
    if (corrupt.contains(request.index)) {
      throw Exception('corrupt ${request.index}');
    }
    final e = store[request.index];
    if (e == null || e.width != request.pixelWidth) return null;
    return e.bytes;
  }

  @override
  Future<void> write(PdfRequest request, Uint8List bytes) async {
    await Future<void>(() {});
    if (writeFails) throw Exception('disk full');
    writes.add(request.index);
    store[request.index] = DiskEntry(bytes, request.pixelWidth);
  }

  @override
  Future<void> trim(String docId, Set<int> keep, {required int pixelWidth}) async {
    store.removeWhere((k, e) => !keep.contains(k) || e.width != pixelWidth);
  }
}

Future<void> _pump([int times = 6]) async {
  for (var i = 0; i < times; i++) {
    await Future<void>(() {});
  }
}

PdfRenderScheduler _make({
  int pages = 1000,
  FakeRenderSink? sink,
  FakeDiskSink? disk,
  PdfSchedulerConfig? config,
}) {
  final s = sink ?? FakeRenderSink();
  final d = disk ?? FakeDiskSink();
  final sc = PdfRenderScheduler(
    docId: 'doc',
    renderSink: s,
    diskSink: d,
    config: config ?? const PdfSchedulerConfig(),
  );
  sc.configureDoc(count: pages);
  return sc;
}

void main() {
  test('挂起期间只提交 1 个原生渲染，放行后先出最后目标页', () async {
    final sink = FakeRenderSink();
    final s = _make(sink: sink);
    final ready = <int>[];
    s.onReady = (i, _) => ready.add(i);

    final hang = Completer<Uint8List>();
    sink.hang = hang;

    var last = 0;
    for (var i = 0; i < 200; i++) {
      last = (i * 5 + 3) % 1000;
      s.updateViewport(visible: [last], neighbors: const [], pixelWidth: 1000);
    }
    await _pump();

    expect(sink.submitted.length, 1, reason: '挂起期间原生闸门只放行 1 个');
    expect(
      sink.submitted.first.index,
      last,
      reason: '过时中间页已出队，在飞的就是当前目标页',
    );
    expect(s.pendingCount, lessThanOrEqualTo(1));
    expect(s.residentPageCount, 0);

    hang.complete(Uint8List(1024));
    sink.hang = null;
    await _pump();

    expect(sink.submitted.length, 1, reason: '没有中间页抢在目标前提交');
    expect(sink.submitted.every((r) => r.index == last), isTrue);
    expect(ready, contains(last));
  });

  test('连续读 500 页，常驻页数与字节不随页数线性增长', () async {
    final sink = FakeRenderSink(pageSize: 2048);
    final cfg = PdfSchedulerConfig(
      maxResidentPages: 6,
      maxResidentBytes: 1 << 30,
    );
    final s = _make(sink: sink, config: cfg);

    for (var i = 0; i < 500; i++) {
      final neighbors = <int>[
        if (i - 1 >= 0) i - 1,
        i + 1,
        if (i - 2 >= 0) i - 2,
        i + 2,
      ];
      s.updateViewport(visible: [i], neighbors: neighbors, pixelWidth: 1000);
      await _pump(2);
    }

    expect(s.residentPageCount, lessThanOrEqualTo(cfg.maxResidentPages + 1));
    expect(s.residentBytes, lessThan(500 * 2048));
    expect(s.peakResidentBytes, greaterThan(0));
  });

  test('当前页优先，双页伙伴紧随其后', () async {
    final sink = FakeRenderSink();
    final s = _make(sink: sink);
    s.updateViewport(
      visible: [10, 11],
      neighbors: [9, 12, 8, 13],
      pixelWidth: 1000,
    );
    await _pump();

    expect(sink.submitted.length, greaterThanOrEqualTo(2));
    expect(sink.submitted[0].index, 10);
    expect(sink.submitted[1].index, 11);
  });

  test('损坏缓存只失效对应条目，回退原生渲染', () async {
    final disk = FakeDiskSink()..corrupt.add(5);
    final sink = FakeRenderSink();
    final s = _make(sink: sink, disk: disk);
    final ready = <int>[];
    s.onReady = (i, _) => ready.add(i);

    s.updateViewport(visible: [5], neighbors: const [], pixelWidth: 1000);
    await _pump();

    expect(sink.submitted.map((r) => r.index), contains(5));
    expect(ready, contains(5));
  });

  test('写盘失败不挡住已渲染页面', () async {
    final disk = FakeDiskSink()..writeFails = true;
    final sink = FakeRenderSink();
    final s = _make(sink: sink, disk: disk);
    final ready = <int>[];
    s.onReady = (i, _) => ready.add(i);

    s.updateViewport(visible: [7], neighbors: const [], pixelWidth: 1000);
    await _pump();

    expect(ready, contains(7));
    expect(s.residentPages, contains(7));
  });

  test('开 A 关 A 开 B：A 的迟到结果不串到 B', () async {
    final sinkA = FakeRenderSink();
    final a = _make(sink: sinkA);
    final hangA = Completer<Uint8List>();
    sinkA.hang = hangA;
    a.updateViewport(visible: [3], neighbors: const [], pixelWidth: 1000);
    await _pump();
    expect(sinkA.submitted.length, 1);

    a.close();

    final sinkB = FakeRenderSink();
    final b = _make(sink: sinkB);
    final readyB = <int>[];
    b.onReady = (i, _) => readyB.add(i);
    b.updateViewport(visible: [3], neighbors: const [], pixelWidth: 1000);
    await _pump();
    expect(sinkB.submitted.length, 1);

    hangA.complete(Uint8List(512));
    await _pump();

    expect(a.renderDiscardedCount, 1);
    expect(readyB, contains(3));
    expect(b.residentPages, contains(3));
  });

  test('宽度变化不复用旧画质，按新宽度重渲染', () async {
    final sink = FakeRenderSink();
    final s = _make(sink: sink);

    s.updateViewport(visible: [7], neighbors: const [], pixelWidth: 1000);
    await _pump();
    expect(sink.submitted.last.pixelWidth, 1000);

    s.updateViewport(visible: [7], neighbors: const [], pixelWidth: 1600);
    await _pump();

    expect(sink.submitted.length, 2);
    expect(sink.submitted.last.pixelWidth, 1600);
    expect(s.residentImage(7)?.pixelWidth, 1600);
  });

  test('失败页可重试', () async {
    var fail = true;
    final sink = FakeRenderSink(shouldFail: (_) => fail);
    final s = _make(sink: sink);
    final ready = <int>[];
    s.onReady = (i, _) => ready.add(i);

    s.updateViewport(visible: [4], neighbors: const [], pixelWidth: 1000);
    await _pump();
    expect(ready, isEmpty);
    expect(sink.failCount, 1);

    fail = false;
    s.updateViewport(visible: [4], neighbors: const [], pixelWidth: 1000);
    await _pump();
    expect(ready, contains(4));
  });

  test('离开视口的迟到结果不展示', () async {
    final sink = FakeRenderSink();
    final s = _make(sink: sink);
    final ready = <int>[];
    s.onReady = (i, _) => ready.add(i);
    final hang = Completer<Uint8List>();
    sink.hang = hang;

    s.updateViewport(visible: [2], neighbors: const [], pixelWidth: 1000);
    await _pump();
    s.updateViewport(visible: [5], neighbors: const [], pixelWidth: 1000);
    await _pump();

    hang.complete(Uint8List(512));
    sink.hang = null;
    await _pump();

    expect(ready, isNot(contains(2)));
    expect(ready, contains(5));
    expect(s.renderDiscardedCount, 1);
    expect(s.loadingCount, 0);
  });

  test('越界页号直接丢弃，不提交；奇数末页伙伴被夹掉', () async {
    final sink = FakeRenderSink();
    final s = _make(pages: 10, sink: sink);

    s.updateViewport(
      visible: [20, -1, 3, 9, 10],
      neighbors: [99, -4],
      pixelWidth: 1000,
    );
    await _pump();

    expect(sink.submitted.map((r) => r.index), [3, 9]);
  });

  test('关闭后不再交付结果', () async {
    final sink = FakeRenderSink();
    final s = _make(sink: sink);
    final ready = <int>[];
    s.onReady = (i, _) => ready.add(i);
    final hang = Completer<Uint8List>();
    sink.hang = hang;

    s.updateViewport(visible: [1], neighbors: const [], pixelWidth: 1000);
    await _pump();
    s.close();
    hang.complete(Uint8List(512));
    await _pump();

    expect(ready, isEmpty);
    expect(s.residentPageCount, 0);
  });
}
