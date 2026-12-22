/// 性能卡 C3：会话正文冷启动懒加载。
///
/// 守的规矩：
///  1. 启动期只做 [SessionStore.prepare]（登记 / 创建目录、重置内存态），
///     此刻会话正文读取数必须为 0；
///  2. 进入 AI / 发起一轮前走统一就绪入口 [SessionStore.ensureLoaded]，
///     读完所有会话正文；
///  3. 并发就绪共用同一次读盘，`_loadOnce` 只跑一遍；
///  4. 重复就绪幂等，不二次读盘；
///  5. 兼容旧入口 `load(dir)`：就绪后才返回，重复调用不重读。
///
/// 全部离线：临时目录写死构造的会话 JSON，不联网、不碰 Native 通道。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/session.dart';
import 'package:moyue_reader/assistant/core/session_store.dart';

AssistantSession _session(String id, int updatedAt) => AssistantSession(
      id: id,
      title: '会话$id',
      createdAt: updatedAt - 1,
      updatedAt: updatedAt,
    );

void main() {
  final store = SessionStore.instance;
  late Directory baseDir;

  setUp(() async {
    await store.resetForTest();
    baseDir = await Directory.systemTemp.createTemp('c3_ss_');
  });

  tearDown(() async {
    await store.resetForTest();
    try {
      await baseDir.delete(recursive: true);
    } catch (_) {}
  });

  /// 在 `assistant/sessions/` 下写 n 条会话 JSON（模拟下次启动要读的盘）。
  Future<void> writeSessions(int n) async {
    final sessionsDir = Directory('${baseDir.path}/assistant/sessions');
    if (!await sessionsDir.exists()) {
      await sessionsDir.create(recursive: true);
    }
    for (var i = 0; i < n; i++) {
      final s = _session('c3_$i', 2000 + i);
      await File('${sessionsDir.path}/c3_$i.json')
          .writeAsString(jsonEncode(s.toJson()));
    }
  }

  test('prepare 只登记目录，不读任何会话正文', () async {
    await writeSessions(5);

    await store.prepare(baseDir);

    expect(store.loaded, isFalse, reason: 'prepare 后尚未读盘');
    expect(store.debugSessionFilesListed, 0, reason: '没有 list 目录');
    expect(store.debugSessionFilesRead, 0, reason: '没有 readAsString 正文');
    expect(store.sessions, isEmpty);
  });

  test('ensureLoaded 后读入全部会话正文', () async {
    await writeSessions(3);
    await store.prepare(baseDir);

    await store.ensureLoaded();

    expect(store.loaded, isTrue);
    expect(store.debugSessionFilesListed, 3);
    expect(store.debugSessionFilesRead, 3);
    expect(store.sessions, hasLength(3));
    expect(store.byId('c3_1'), isNotNull);
    expect(store.byId('不存在'), isNull);
  });

  test('测量：30 条会话正文读入耗时（离线估算，非真机）', () async {
    await writeSessions(30);
    await store.prepare(baseDir);
    final sw = Stopwatch()..start();
    await store.ensureLoaded();
    sw.stop();
    // 离线口径：临时目录并发读 + jsonDecode；只用于估算量级，不代表真机帧时间。
    // ignore: avoid_print
    print(
      'C3 测量: listed=${store.debugSessionFilesListed} '
      'read=${store.debugSessionFilesRead} '
      'loadOnce=${store.debugLoadOnceCount} '
      'storeElapsed=${store.debugLoadElapsed.inMicroseconds}us '
      'wall=${sw.elapsedMicroseconds}us',
    );
    expect(store.debugSessionFilesRead, 30);
  });

  test('并发 ensureLoaded 共用同一次读盘，只读一遍', () async {
    await writeSessions(4);
    await store.prepare(baseDir);

    await Future.wait([
      store.ensureLoaded(),
      store.ensureLoaded(),
      store.ensureLoaded(),
    ]);

    expect(store.debugLoadOnceCount, 1, reason: '三次并发只应触发一次 _loadOnce');
    expect(store.debugSessionFilesRead, 4);
    expect(store.sessions, hasLength(4));
  });

  test('重复 ensureLoaded 幂等，不二次读盘', () async {
    await writeSessions(2);
    await store.prepare(baseDir);

    await store.ensureLoaded();
    await store.ensureLoaded();
    await store.ensureLoaded();

    expect(store.debugLoadOnceCount, 1, reason: '已就绪后重复调用不应再读盘');
    expect(store.debugSessionFilesRead, 2);
    expect(store.sessions, hasLength(2));
  });

  test('兼容入口 load：就绪后才返回，重复调用不重读', () async {
    await writeSessions(2);

    await store.load(baseDir);

    expect(store.loaded, isTrue);
    expect(store.sessions, hasLength(2));
    final once = store.debugLoadOnceCount;

    await store.load(baseDir);

    expect(store.debugLoadOnceCount, once, reason: '已加载后 load 是 no-op');
    expect(store.sessions, hasLength(2));
  });

  test('未 prepare 的纯内存路径：newSession / byId 不抛异常', () async {
    // resetForTest 之后 `_dir` 为 null：模拟不经过启动准备的纯内存用法。
    final s = store.newSession();

    expect(store.byId(s.id), same(s));
    expect(store.current?.id, s.id);
  });
}
