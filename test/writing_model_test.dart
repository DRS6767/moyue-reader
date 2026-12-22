/// 写作模块 · 数据模型序列化往返。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/writing/models.dart';

void main() {
  group('Work 序列化往返', () {
    test('toJson → fromJson 各字段一致', () {
      final w = Work(
        id: 'w1',
        title: '长夜行者',
        genre: '都市异能',
        type: WorkType.long,
        status: WorkStatus.completed,
        plannedChapterCount: 5,
        synopsis: '一个人在城市里找自己。',
        worldContext: '第三人称限知，冷调。',
        revision: 7,
      );
      final back = Work.fromJson(
        jsonDecode(jsonEncode(w.toJson())) as Map<String, dynamic>,
      );
      expect(back.id, w.id);
      expect(back.title, w.title);
      expect(back.genre, w.genre);
      expect(back.type, WorkType.long);
      expect(back.status, WorkStatus.completed);
      expect(back.plannedChapterCount, 5);
      expect(back.synopsis, w.synopsis);
      expect(back.worldContext, w.worldContext);
      expect(back.revision, 7);
      expect(back.createdAt.toIso8601String(), w.createdAt.toIso8601String());
      expect(back.updatedAt.toIso8601String(), w.updatedAt.toIso8601String());
    });

    test('type / status 认 wire 与中文名；脏值退回缺省', () {
      expect(WorkType.fromWire('short'), WorkType.short);
      expect(WorkType.fromWire('长篇'), WorkType.long);
      expect(WorkType.fromWire('???'), WorkType.short);
      expect(WorkStatus.fromWire('completed'), WorkStatus.completed);
      expect(WorkStatus.fromWire('已完结'), WorkStatus.completed);
      expect(WorkStatus.fromWire(null), WorkStatus.editing);
    });

    test('bumpRevision 只动版本与更新时间', () {
      final w = Work(id: 'a', title: 't');
      final old = w.updatedAt;
      w.bumpRevision();
      expect(w.revision, 2);
      expect(w.title, 't');
      expect(w.updatedAt.isBefore(old), isFalse);
    });

    test('缺字段的老 json 也能打开', () {
      final w = Work.fromJson({'id': 'w9', 'title': '只有书名'});
      expect(w.id, 'w9');
      expect(w.title, '只有书名');
      expect(w.type, WorkType.short);
      expect(w.revision, 1);
      expect(w.plannedChapterCount, 0);
      expect(w.worldContext, '');
    });
  });

  group('Chapter 序列化往返', () {
    test('含章卡 / 接续包 / 人物状态的往返', () {
      final c = Chapter(
        id: 'c1',
        workId: 'w1',
        title: '第 1 章 落雪',
        order: 3,
        body: '第一段。\n\n第二段。',
        card: '本章计划：主角出场。',
        characterState: '林昭：在城南。',
        handoff: const Handoff(
          summary: '主角捡到一把伞。',
          mustCarry: ['伞是湿的'],
          nextChapterConstraints: ['不能出现雨停'],
          openLoops: ['伞是谁的'],
        ).encode(),
        wordCountRequirement: 3000,
        revision: 4,
      );
      final back = Chapter.fromJson(
        jsonDecode(jsonEncode(c.toJson())) as Map<String, dynamic>,
      );
      expect(back.id, c.id);
      expect(back.workId, 'w1');
      expect(back.title, c.title);
      expect(back.order, 3);
      expect(back.body, c.body);
      expect(back.card, c.card);
      expect(back.characterState, c.characterState);
      expect(back.wordCountRequirement, 3000);
      expect(back.revision, 4);
      expect(back.hasCard, isTrue);
      final h = Handoff.parse(back.handoff);
      expect(h.summary, '主角捡到一把伞。');
      expect(h.mustCarry, ['伞是湿的']);
      expect(h.nextChapterConstraints, ['不能出现雨停']);
      expect(h.openLoops, ['伞是谁的']);
    });

    test('charCount 不算空白', () {
      final c = Chapter(
        id: 'c',
        workId: 'w',
        title: 't',
        body: '一二 三\n\n四\t五',
      );
      expect(c.charCount, 5);
    });

    test('Handoff.parse 遇脏数据不抛，退回摘要或空包', () {
      expect(Handoff.parse('').isEmpty, isTrue);
      expect(Handoff.parse('{坏 json').summary, '{坏 json');
      expect(Handoff.parse('  随便一段话  ').summary, '随便一段话');
      final h = Handoff.parse(
        '{"summary":"s","must_carry":["x",""],"open_loops":"o"}',
      );
      expect(h.mustCarry, ['x']);
      expect(h.openLoops, ['o']);
    });

    test('Handoff.toPrompt 有体积上限', () {
      final h = Handoff(
        summary: 'S',
        mustCarry: List.generate(20, (i) => '必须$i'),
        openLoops: List.generate(20, (i) => '伏笔$i'),
      );
      final p = h.toPrompt(maxChars: 60);
      expect(p.length, lessThanOrEqualTo(61));
    });
  });

  group('WritingCharacter / ContinuityFact 往返', () {
    test('人物卡带别名', () {
      final ch = WritingCharacter(
        id: 'p1',
        workId: 'w1',
        name: '林昭',
        role: '主角',
        profile: '冷淡，左腿有旧伤',
        relationships: '与母亲不和',
        aliases: ['昭子', '林哥'],
      );
      final back = WritingCharacter.fromJson(
        jsonDecode(jsonEncode(ch.toJson())) as Map<String, dynamic>,
      );
      expect(back.name, '林昭');
      expect(back.role, '主角');
      expect(back.profile, '冷淡，左腿有旧伤');
      expect(back.relationships, '与母亲不和');
      expect(back.aliases, ['昭子', '林哥']);
      expect(back.toPromptLine(), contains('别名：昭子/林哥'));
    });

    test('连续性事实往返', () {
      final f = ContinuityFact(
        id: 'f1',
        workId: 'w1',
        chapterId: 'c12',
        domain: 'character',
        subject: '林昭',
        field: '左腿',
        value: '骨折未愈',
        evidence: '第12章被车撞',
      );
      final back = ContinuityFact.fromJson(
        jsonDecode(jsonEncode(f.toJson())) as Map<String, dynamic>,
      );
      expect(back.domain, 'character');
      expect(back.subject, '林昭');
      expect(back.field, '左腿');
      expect(back.value, '骨折未愈');
      expect(back.evidence, '第12章被车撞');
    });
  });
}