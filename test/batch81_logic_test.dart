/// 批 81 · 非 UI 逻辑层回归测试（离线、不依赖真网 / 平台通道）。
///
/// 覆盖本轮审查修复的真实逻辑 bug：
///   1. ReadingStats：退后台 / 切生命周期立即落盘（旧代码只靠 20s 防抖，
///      被杀 / 关窗丢最后一段）；并发 flush 串行 + 原子写不产生截断 JSON。
///   2. SpeechPlan.calibratedMsPerChar：markMissing 的 0 时长段不得稀释语速校准。
///   3. SessionStore：并发落盘不损坏会话 JSON；删除会话后在途写不得把文件重建。
///   4. ArtifactStore：index.json 原子落盘，reload 后产物列表完整。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/artifact_store.dart';
import 'package:moyue_reader/assistant/core/context_compactor.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';
import 'package:moyue_reader/assistant/core/session.dart';
import 'package:moyue_reader/assistant/core/session_store.dart';
import 'package:moyue_reader/data/reading_stats.dart';
import 'package:moyue_reader/lit/lit_fingerprint.dart';
import 'package:moyue_reader/tts/chapter_plan.dart';

/// 轮询等待统计文件出现且 total 等于期望值（原子 rename 后文件即完整）。
Future<Map<String, dynamic>> waitForStatsFile(File f, int expectedTotal) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    if (await f.exists()) {
      try {
        final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        if (m['total'] == expectedTotal) return m;
      } catch (_) {
        // 原子写正常情况下不会读到半截；这里容错轮询。
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('等待统计文件 total=$expectedTotal 超时：${f.path}');
}

void main() {
  // ------------------------------------------------------------------ //
  // ReadingStats
  // ------------------------------------------------------------------ //
  group('ReadingStats 生命周期落盘与并发写', () {
    final stats = ReadingStats.instance;
    late Directory dir;

    setUp(() async {
      await stats.resetForTest();
      dir = await Directory.systemTemp.createTemp('b81_rs_');
      await stats.init(dir);
    });

    tearDown(() async {
      await stats.resetForTest();
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });

    test('退后台时立即落盘，且包含阅读页观察者随后同步结算的最后一段', () async {
      final f = File(
        '${dir.path}${Platform.pathSeparator}${ReadingStats.fileName}',
      );

      // 先累计 10 秒（只触发 20s 防抖，不立即写）。
      stats.addSeconds(10, book: '书A');

      // 模拟观察者注册顺序：ReadingStats 在 main 启动时注册（更早），
      // 它的回调只调度 microtask；阅读页观察者随后同步 force 结算最后一段。
      stats.didChangeAppLifecycleState(AppLifecycleState.paused);
      stats.addSeconds(32, book: '书A'); // 等价 reader_page._tickStats(force:true)

      // 旧代码这里不会立刻写盘（要等 20s 防抖），本用例会超时失败。
      final m = await waitForStatsFile(f, 42);
      expect(m['total'], 42);
      expect((m['days'] as Map).values.first, 42);
      expect((m['books'] as Map)['书A'], 42);
    });

    test('非 resumed 之外的状态（inactive/hidden/detached）也触发落盘', () async {
      final f = File(
        '${dir.path}${Platform.pathSeparator}${ReadingStats.fileName}',
      );
      stats.addSeconds(7, book: '书B');
      stats.didChangeAppLifecycleState(AppLifecycleState.detached);
      final m = await waitForStatsFile(f, 7);
      expect(m['total'], 7);
    });

    test('并发 flush 串行化：最终文件是合法 JSON 且总数不丢', () async {
      final f = File(
        '${dir.path}${Platform.pathSeparator}${ReadingStats.fileName}',
      );
      final futures = <Future<void>>[];
      for (var i = 0; i < 30; i++) {
        stats.addSeconds(1, book: '书C');
        futures.add(stats.flush());
      }
      await Future.wait(futures);
      stats.addSeconds(7, book: '书C');
      await stats.flush();

      final m = await waitForStatsFile(f, 37);
      expect(m['total'], 37);
      expect((m['books'] as Map)['书C'], 37);
      // 再读一次确认文件可被重新解析（原子写不留截断 JSON）。
      expect(jsonDecode(await f.readAsString()) is Map, isTrue);
    });

    test('resetForTest 清空内存态并回到未加载', () async {
      stats.addSeconds(123, book: '书D');
      await stats.resetForTest();
      expect(stats.loaded, isFalse);
      expect(stats.totalSeconds, 0);
      expect(stats.todaySeconds, 0);
      expect(stats.bookSeconds('书D'), 0);
    });
  });

  // ------------------------------------------------------------------ //
  // SpeechPlan 语速校准
  // ------------------------------------------------------------------ //
  group('SpeechPlan.calibratedMsPerChar', () {
    test('markMissing 的 0 时长段不稀释每字毫秒数', () {
      // 20 段，每段固定 10 个汉字。
      final plan = SpeechPlan(
        List<String>.filled(20, '一二三四五六七八九十'),
        msPerChar: 200,
      );
      // 18 段合成成功：每段 2000ms = 200ms/字。
      for (var i = 0; i < 18; i++) {
        plan.applyReal(i, 2000);
      }
      // 最后 2 段合成失败：markMissing 标成真实但时长 0。
      plan.markMissing(18);
      plan.markMissing(19);

      // 修复后只按 18 段真实字数（180 字 / 36000ms）= 200ms/字。
      // 旧实现把 2 个 0ms 缺失段的字数也算进分母，得到 180。
      expect(plan.calibratedMsPerChar(), 200);
    });

    test('全部段真实时校准值不变（对照组）', () {
      final plan = SpeechPlan(
        List<String>.filled(20, '一二三四五六七八九十'),
        msPerChar: 200,
      );
      for (var i = 0; i < 20; i++) {
        plan.applyReal(i, 2000);
      }
      expect(plan.calibratedMsPerChar(), 200);
    });
  });

  // ------------------------------------------------------------------ //
  // SessionStore
  // ------------------------------------------------------------------ //
  group('SessionStore 并发落盘与删除', () {
    final store = SessionStore.instance;
    late Directory dir;

    setUp(() async {
      await store.resetForTest();
      dir = await Directory.systemTemp.createTemp('b81_ss_');
      await store.load(dir);
    });

    tearDown(() async {
      await store.resetForTest();
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });

    test('并发追加后会话文件是合法 JSON 且消息不丢', () async {
      final s = store.newSession();
      final futures = <Future<void>>[];
      for (var i = 0; i < 20; i++) {
        futures.add(
          store.append(ChatMessage.assistant('消息$i'), sessionId: s.id),
        );
      }
      await Future.wait(futures);

      final f = File(
        '${dir.path}${Platform.pathSeparator}assistant'
        '${Platform.pathSeparator}sessions${Platform.pathSeparator}${s.id}.json',
      );
      expect(await f.exists(), isTrue);
      final loaded = AssistantSession.fromJson(
        jsonDecode(await f.readAsString()) as Map<String, dynamic>,
      );
      expect(loaded.turns, hasLength(1));
      expect(loaded.turns.last.current.messages, hasLength(20));
    });

    test('删除会话后，在途落盘不会把文件重建', () async {
      final s = store.newSession();
      await store.append(ChatMessage.user('q'), sessionId: s.id);
      await store.append(ChatMessage.assistant('a'), sessionId: s.id);
      final f = File(
        '${dir.path}${Platform.pathSeparator}assistant'
        '${Platform.pathSeparator}sessions${Platform.pathSeparator}${s.id}.json',
      );
      expect(await f.exists(), isTrue);

      // 触发一次在途写但不 await，紧接着删除（deleteSession 会排空写链）。
      final inFlight = store.append(
        ChatMessage.assistant('late'),
        sessionId: s.id,
      );
      await store.deleteSession(s.id);
      await inFlight;
      // 再给事件循环一点时间，确认没有迟到的重建。
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(store.byId(s.id), isNull);
      expect(await f.exists(), isFalse, reason: '删除后文件不应被在途写重建');
    });

    test('删除后再 reload，磁盘上不会复活该会话', () async {
      final s = store.newSession();
      await store.append(ChatMessage.user('q'), sessionId: s.id);
      await store.deleteSession(s.id);

      // 模拟下次启动：清空内存后从磁盘重新加载。
      await store.resetForTest();
      await store.load(dir);
      expect(store.byId(s.id), isNull);
      expect(store.sessions, isEmpty);
    });
  });

  // ------------------------------------------------------------------ //
  // ArtifactStore
  // ------------------------------------------------------------------ //
  group('ArtifactStore 索引原子落盘', () {
    final store = ArtifactStore.instance;
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('b81_art_');
      await store.useDirForTest(dir);
    });

    tearDown(() async {
      store.resetForTest();
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });

    test('save 后 reload，索引与产物文件完整恢复', () async {
      final a = await store.save(name: '第1章.md', content: '内容A');
      final b = await store.save(name: '第2章.md', content: '内容B');

      await store.reloadForTest();

      expect(store.items, hasLength(2));
      final ids = store.items.map((e) => e.id).toSet();
      expect(ids, containsAll(<String>[a.id, b.id]));

      final idx = File('${dir.path}${Platform.pathSeparator}index.json');
      final list = jsonDecode(await idx.readAsString()) as List;
      expect(list, hasLength(2));
    });

    test('并发 save 后索引仍是合法 JSON 且不丢条目', () async {
      final futures = <Future<void>>[];
      for (var i = 0; i < 10; i++) {
        futures.add(store.save(name: 'f$i.md', content: 'c$i'));
      }
      await Future.wait(futures);

      await store.reloadForTest();
      expect(store.items, hasLength(10));

      final idx = File('${dir.path}${Platform.pathSeparator}index.json');
      final list = jsonDecode(await idx.readAsString()) as List;
      expect(list, hasLength(10));
    });
  });

  // ------------------------------------------------------------------ //
  // ContextSummaryStore
  // ------------------------------------------------------------------ //
  group('ContextSummaryStore 原子落盘', () {
    final store = ContextSummaryStore.instance;
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('b81_ctx_');
      await store.useDirForTest(dir);
    });

    tearDown(() async {
      store.resetForTest();
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });

    test('并发 put/drop 后 summaries.json 仍是合法 JSON 且最终状态正确', () async {
      final futures = <Future<void>>[];
      for (var i = 0; i < 20; i++) {
        futures.add(
          store.put(
            's$i',
            ContextSummary(covered: i, text: '摘要$i', hash: i, at: i),
          ),
        );
      }
      for (var i = 0; i < 10; i++) {
        futures.add(store.drop('s$i'));
      }
      await Future.wait(futures);

      final f = File(
        '${dir.path}${Platform.pathSeparator}summaries.json',
      );
      expect(await f.exists(), isTrue);
      final m = jsonDecode(await f.readAsString()) as Map;
      // 20 条 put 后删掉 s0..s9，只剩 s10..s19。
      expect(m.length, 10);
      for (var i = 10; i < 20; i++) {
        expect(m.containsKey('s$i'), isTrue);
      }
      for (var i = 0; i < 10; i++) {
        expect(m.containsKey('s$i'), isFalse);
      }
    });
  });

  // ------------------------------------------------------------------ //
  // litFingerprint
  // ------------------------------------------------------------------ //
  group('litFingerprint 大小写归一', () {
    test('大写 md5 与小写 md5 得到同一个前 12 位指纹', () {
      const lower = '0123456789abcdef0123456789abcdef';
      const upper = '0123456789ABCDEF0123456789ABCDEF';
      expect(litFingerprint(upper), litFingerprint(lower));
      expect(litFingerprint(upper), '0123456789ab');
    });

    test('非 md5 的普通 id 仍走 sha1，不受大小写归一影响', () {
      // 普通 DOI 含非十六进制字符，不会被误判成 md5。
      expect(litFingerprint('10.1016/j.cell.2020.01.001').length, 12);
      expect(
        litFingerprint('10.1016/j.cell.2020.01.001'),
        isNot(litFingerprint('10.1016/j.cell.2020.01.002')),
      );
    });
  });
}
