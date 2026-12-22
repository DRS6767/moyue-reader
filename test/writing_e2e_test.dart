/// 写作模块 · 端到端：模拟一次 AI 从建书到改段的完整链路。
///
/// 用真的 `WritingStore`（临时目录真落盘）+ 真的工具实例（`WritingTools.tools()`），
/// 以「模型调工具」的方式按顺序调：create_work → create_chapter → write_chapter
/// → chapter_outline → revise_paragraph → read_chapter，断言只有第 2 段变了。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/novel_writing_tools.dart';
import 'package:moyue_reader/assistant/tools/tool.dart';
import 'package:moyue_reader/writing/models.dart';
import 'package:moyue_reader/writing/paragraphs.dart';
import 'package:moyue_reader/writing/store.dart';

void main() {
  late Directory dir;
  late WritingStore store;
  late Map<String, Tool> tools;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('writing_e2e_test');
    store = WritingStore(root: dir);
    await store.loadAll();
    tools = {
      for (final t in WritingTools(store: store).tools()) t.name: t,
    };
  });

  tearDown(() {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<OpResult> call(String name, Map<String, dynamic> args) async {
    final t = tools[name];
    expect(t, isNotNull, reason: '工具 $name 不存在');
    return t!.run(ToolArgs(args));
  }

  test('11 个工具都在，名字与说明不为空', () {
    expect(tools.length, 11);
    const names = [
      'writing_list_works',
      'writing_get_work',
      'writing_read_chapter',
      'writing_chapter_outline',
      'writing_create_work',
      'writing_create_chapter',
      'writing_write_chapter',
      'writing_revise_paragraph',
      'writing_manage_chapter',
      'writing_update_context',
      'writing_get_context',
    ];
    for (final n in names) {
      expect(tools.containsKey(n), isTrue, reason: '缺工具 $n');
      expect(tools[n]!.description.trim().isNotEmpty, isTrue);
    }
  });

  test('端到端：建 5 章规划 → 建章 → 写正文 → 改第 2 段 → 其他段字节不变', () async {
    // 1) 新建作品（规划 5 章）
    final r1 = await call('writing_create_work', {
      'title': '长夜行者',
      'genre': '都市异能',
      'type': 'long',
      'planned_chapter_count': 5,
      'synopsis': '一个人在长夜里找自己。',
      'world_context': '第三人称限知，冷调，短句。',
    });
    expect(r1.ok, isTrue, reason: r1.message);
    expect(r1.message, contains('规划 5 章'));
    final workId = r1.data!['work'] as String;

    final w = store.findWork(workId)!;
    expect(w.plannedChapterCount, 5);

    // 2) AI 建第 1 章
    final r2 = await call('writing_create_chapter', {
      'work': '长夜行者',
      'title': '第 1 章 落雪',
      'card': '本章计划：主角在雪里捡到一把伞。',
    });
    expect(r2.ok, isTrue, reason: r2.message);
    final chapterId = r2.data!['chapter'] as String;
    expect(store.chapter(workId, chapterId)!.revision, 1);

    // 3) 写整章正文（带 base_revision）
    const body =
        '雪从下午就没停过，路灯下像一层薄盐。\n\n'
        '林昭站在便利店门口，手里攥着一把没人认领的伞。\n\n'
        '伞骨断了一根，撑开时歪向左边。\n\n'
        '「这样也算挡过雪了。」她对自己说。';
    final r3 = await call('writing_write_chapter', {
      'work': '长夜行者',
      'chapter': '第 1 章 落雪',
      'body': body,
      'base_revision': 1,
    });
    expect(r3.ok, isTrue, reason: r3.message);
    expect(r3.data!['revision'], 2);
    expect(store.chapter(workId, chapterId)!.body, body);
    expect(paragraphCount(body), 4);

    // 4) 读段落清单定位段号
    final r4 = await call('writing_chapter_outline', {
      'work': '长夜行者',
      'chapter': '1',
    });
    expect(r4.ok, isTrue, reason: r4.message);
    expect(r4.data!['paragraphs'], 4);
    expect(r4.message, contains('[1] 林昭站在便利店门口'));

    // 5) 先 dry_run 看 diff，不落盘
    const newSecond = '林昭站在便利店门口，手里攥着一把没人认领的伞，伞面还在滴水。';
    final rdry = await call('writing_revise_paragraph', {
      'work': '长夜行者',
      'chapter': '1',
      'paragraph_index': 1,
      'new_text': newSecond,
      'dry_run': true,
    });
    expect(rdry.ok, isTrue);
    expect(rdry.message, contains('未落盘'));
    expect(store.chapter(workId, chapterId)!.body, body, reason: 'dry_run 不该落盘');

    // 6) 真改第 2 段（index=1）
    final r5 = await call('writing_revise_paragraph', {
      'work': '长夜行者',
      'chapter': '1',
      'paragraph_index': 1,
      'new_text': newSecond,
      'base_revision': store.chapter(workId, chapterId)!.revision,
    });
    expect(r5.ok, isTrue, reason: r5.message);
    expect(r5.data!['old'], '林昭站在便利店门口，手里攥着一把没人认领的伞。');
    expect(r5.data!['new'], newSecond);

    // 7) 读回确认：只有第 2 段变，其他段逐字节不变
    final r6 = await call('writing_read_chapter', {
      'work': '长夜行者',
      'chapter': '1',
      'max_chars': 20000,
    });
    expect(r6.ok, isTrue, reason: r6.message);
    final after = store.chapter(workId, chapterId)!.body;

    final beforePs = splitParagraphs(body);
    final afterPs = splitParagraphs(after);
    expect(afterPs.length, beforePs.length);
    expect(afterPs[1].text, newSecond);
    for (var i = 0; i < beforePs.length; i++) {
      if (i == 1) continue;
      expect(
        afterPs[i].text,
        beforePs[i].text,
        reason: '第 $i 段不该被动过',
      );
    }
    // 前一段的字节前缀完全一致
    expect(after.substring(0, beforePs[1].start), body.substring(0, beforePs[1].start));
    // 后面（第 3 段起）逐字节一致
    expect(
      after.substring(afterPs[2].start),
      body.substring(beforePs[2].start),
    );

    // 8) 重启后数据还在（atomic write 走的是真盘）
    store.resetMemoryForTest();
    await store.loadAll();
    expect(store.findWork('长夜行者')!.id, workId);
    expect(store.chapter(workId, chapterId)!.body, after);
  });

  test('写章必须带 base_revision；版本错了报 stale_revision 且不落盘', () async {
    await call('writing_create_work', {'title': 'T', 'planned_chapter_count': 3});
    await call('writing_create_chapter', {'work': 'T', 'title': '第 1 章'});

    final noBase = await call('writing_write_chapter', {
      'work': 'T',
      'chapter': '1',
      'body': '内容',
    });
    expect(noBase.ok, isFalse);
    expect(noBase.message, contains('base_revision'));

    final ok = await call('writing_write_chapter', {
      'work': 'T',
      'chapter': '1',
      'body': '内容',
      'base_revision': 1,
    });
    expect(ok.ok, isTrue);

    // 拿旧版本（1）再写 → 冲突
    final stale = await call('writing_write_chapter', {
      'work': 'T',
      'chapter': '1',
      'body': 'AI 覆盖',
      'base_revision': 1,
    });
    expect(stale.ok, isFalse);
    expect(stale.message, contains('stale_revision'));
    expect(store.findWork('T')!.id.isNotEmpty, isTrue);
    final c = store.findChapter(store.findWork('T')!.id, '1')!;
    expect(c.body, '内容');
  });

  test('上下文工具：章卡 / 接续包写入后，get_context 能读出压缩版', () async {
    final cw = await call('writing_create_work', {
      'title': '夜行',
      'world_context': '第三人称限知，冷调。',
    });
    final workId = cw.data!['work'] as String;
    await call('writing_create_chapter', {
      'work': '夜行',
      'title': '第 1 章',
      'card': '本章：主角出场。',
    });
    await call('writing_write_chapter', {
      'work': '夜行',
      'chapter': '1',
      'body': '正文第一段。\n\n正文第二段。',
      'base_revision': 1,
    });

    // 回写接续包
    final up = await call('writing_update_context', {
      'work': '夜行',
      'chapter': '1',
      'handoff': const Handoff(
        summary: '主角在雪里捡到一把伞。',
        mustCarry: ['伞骨断了一根', '雪没停'],
        nextChapterConstraints: ['不能出现雨停'],
        openLoops: ['伞是谁的'],
      ).encode(),
      'character_state': '林昭：便利店门口，手冷。',
    });
    expect(up.ok, isTrue, reason: up.message);

    final gc = await call('writing_get_context', {'work': '夜行'});
    expect(gc.ok, isTrue, reason: gc.message);
    expect(gc.message, contains('伞骨断了一根'));
    expect(gc.message, contains('伞是谁的'));
    expect(gc.message, contains('第三人称限知'));
    // 压缩：不该把整章正文塞进来两次
    expect(gc.message.length, lessThan(3000));
    expect(gc.data!['chars'], lessThan(3000));
    expect(workId.isNotEmpty, isTrue);
  });

  test('章节管理：改名 / 删除 / 重排', () async {
    await call('writing_create_work', {'title': 'T'});
    for (final n in ['A', 'B', 'C']) {
      await call('writing_create_chapter', {'work': 'T', 'title': n});
    }
    final ren = await call('writing_manage_chapter', {
      'work': 'T',
      'action': 'rename',
      'targets': '1',
      'new_title': 'A 改',
    });
    expect(ren.ok, isTrue, reason: ren.message);
    expect(store.findWork('T')!.id.isNotEmpty, isTrue);

    final del = await call('writing_manage_chapter', {
      'work': 'T',
      'action': 'delete',
      'targets': '2',
    });
    expect(del.ok, isTrue);
    final wid = store.findWork('T')!.id;
    expect(store.chapters(wid).map((e) => e.title).toList(), ['A 改', 'C']);

    final reorder = await call('writing_manage_chapter', {
      'work': 'T',
      'action': 'reorder',
      'targets': '2,1',
    });
    expect(reorder.ok, isTrue);
    expect(store.chapters(wid).map((e) => e.title).toList(), ['C', 'A 改']);
  });

  test('revise_paragraph 的边界：段号越界 / 没给 new_text 只回原文', () async {
    await call('writing_create_work', {'title': 'T'});
    await call('writing_create_chapter', {'work': 'T', 'title': '第 1 章'});
    await call('writing_write_chapter', {
      'work': 'T',
      'chapter': '1',
      'body': '一。\n\n二。',
      'base_revision': 1,
    });

    final oob = await call('writing_revise_paragraph', {
      'work': 'T',
      'chapter': '1',
      'paragraph_index': 9,
      'new_text': 'x',
    });
    expect(oob.ok, isFalse);
    expect(oob.message, contains('越界'));

    final noNew = await call('writing_revise_paragraph', {
      'work': 'T',
      'chapter': '1',
      'paragraph_index': 0,
      'instruction': '写得更冷一点',
    });
    expect(noNew.ok, isTrue);
    expect(noNew.data!['old'], '一。');
    expect(noNew.message, contains('new_text'));
  });

  test('list_works 在没书时给一句人话，有书时给一行一本', () async {
    final empty = await call('writing_list_works', {});
    expect(empty.ok, isTrue);
    expect(empty.message, contains('还没有作品'));

    await call('writing_create_work', {'title': '长夜行者', 'planned_chapter_count': 5});
    final one = await call('writing_list_works', {});
    expect(one.message, contains('共 1 本'));
    expect(one.message, contains('长夜行者'));
    expect(one.message, contains('0/5 章'));
  });
}