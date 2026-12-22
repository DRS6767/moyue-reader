/// AI 记忆的纯逻辑测试：分区解析、去重追加、删除、裁剪、提炼结果解析。
///
/// 这些规则全部是字符串运算，出错的后果很具体：
///   · 去重没做好 → 记忆里同一句话攒十几遍，注入时白吃上下文；
///   · 分区插入顺序错 → 用户点开看到的是一堆乱序标题；
///   · 序列化把空行越写越多 → 文件每次 update 都长胖一圈；
///   · 提炼解析太严 → 免费模型稍不老实就一条都记不下来。
/// 所以逐条钉死。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/memory_doc.dart';
import 'package:moyue_reader/assistant/core/memory_summarizer.dart';

void main() {
  group('emptyMemoryDoc', () {
    test('含一级标题、四个固定分区，且判定为空', () {
      final doc = emptyMemoryDoc();
      expect(doc.startsWith('# AI 记忆'), isTrue);
      for (final s in MemorySections.all) {
        expect(doc.contains('## $s'), isTrue, reason: '缺分区 $s');
      }
      expect(memoryIsEmpty(doc), isTrue);
    });

    test('分区顺序 = MemorySections.all', () {
      final doc = emptyMemoryDoc();
      final idx = [for (final s in MemorySections.all) doc.indexOf('## $s')];
      final sorted = [...idx]..sort();
      expect(idx, sorted, reason: '分区标题必须按固定顺序出现');
    });
  });

  group('normalizeMemoryLine', () {
    test('去列表前缀 / 句末标点 / 大小写 / 多余空格', () {
      expect(normalizeMemoryLine('- 用户喜欢黑暗向。'), '用户喜欢黑暗向');
      expect(normalizeMemoryLine('1. 用户喜欢黑暗向！'), '用户喜欢黑暗向');
      expect(normalizeMemoryLine('  用户   喜欢黑暗向  '), '用户 喜欢黑暗向');
      expect(normalizeMemoryLine('Habit: Dark'), 'habit: dark');
    });
  });

  group('appendMemoryLine', () {
    test('追加到指定分区，成为「- 内容」列表项', () {
      final t = appendMemoryLine(emptyMemoryDoc(), MemorySections.habits, '喜欢黑暗向');
      expect(t.contains('- 喜欢黑暗向'), isTrue);
      // 落在「用户习惯」分区里
      final doc = parseMemoryDoc(t);
      expect(doc.body[MemorySections.habits]!.any((l) => l.contains('喜欢黑暗向')), isTrue);
    });

    test('重复内容（不同前缀/标点）不重复记，返回原文', () {
      var t = appendMemoryLine(emptyMemoryDoc(), MemorySections.habits, '喜欢黑暗向');
      final again = appendMemoryLine(t, MemorySections.habits, '- 喜欢黑暗向。');
      expect(again, t, reason: '归一化后相同，应原样返回');
    });

    test('空内容不写入', () {
      final base = emptyMemoryDoc();
      expect(appendMemoryLine(base, MemorySections.habits, '   '), base);
    });

    test('多次追加保持顺序，且文件不会每次变长（空行不累积）', () {
      var t = emptyMemoryDoc();
      t = appendMemoryLine(t, MemorySections.habits, 'A');
      t = appendMemoryLine(t, MemorySections.habits, 'B');
      t = appendMemoryLine(t, MemorySections.habits, 'C');
      final len1 = t.length;
      // 重复追加已存在项不应改变长度
      t = appendMemoryLine(t, MemorySections.habits, 'B');
      expect(t.length, len1);
      final lines = parseMemoryDoc(t).body[MemorySections.habits]!
          .where((l) => l.trim().isNotEmpty)
          .toList();
      expect(lines, ['- A', '- B', '- C']);
      expect(RegExp(r'\n{3,}').hasMatch(t), isFalse, reason: '不应出现三连空行');
    });

    test('自定义分区追加到所有固定分区之后', () {
      var t = appendMemoryLine(emptyMemoryDoc(), '自定义区', 'X');
      final order = parseMemoryDoc(t).order;
      expect(order.last, '自定义区');
      for (final s in MemorySections.all) {
        expect(order.indexOf(s) < order.indexOf('自定义区'), isTrue);
      }
    });

    test('目标分区缺失时按固定顺序补建在正确位置', () {
      // 手工造一份只有 habits 与 notes 的文档，追加 resources 应插在两者之间
      const doc = '# AI 记忆\n\n## 用户习惯\n- A\n\n## 其他备注\n- Z\n';
      final t = appendMemoryLine(doc, MemorySections.resources, '站点X');
      final order = parseMemoryDoc(t).order;
      expect(order, [
        MemorySections.habits,
        MemorySections.resources,
        MemorySections.notes,
      ]);
    });

    test('保留用户手写前言', () {
      const doc = '# 我的记忆\n\n随便写点开头。\n\n## 用户习惯\n- A\n';
      final t = appendMemoryLine(doc, MemorySections.habits, 'B');
      expect(t.contains('# 我的记忆'), isTrue);
      expect(t.contains('随便写点开头。'), isTrue);
    });
  });

  group('upsertMemoryLine（同书覆盖进度）', () {
    test('同一本书再抓一次：覆盖旧进度，不追加新行', () {
      var t = emptyMemoryDoc();
      t = upsertMemoryLine(
        t,
        MemorySections.books,
        '《三体》来自 shuhaige.com，已抓 50/800 章',
        sameEntity: sameBookEntity,
      );
      t = upsertMemoryLine(
        t,
        MemorySections.books,
        '《三体》来自 shuhaige.com，已抓 120/800 章',
        sameEntity: sameBookEntity,
      );
      final rows = parseMemoryDoc(t).body[MemorySections.books]!
          .where((l) => l.trim().isNotEmpty)
          .toList();
      expect(rows.length, 1, reason: '同一本书只该留一条');
      expect(rows.first.contains('120/800'), isTrue);
    });

    test('不同书各自保留', () {
      var t = emptyMemoryDoc();
      t = upsertMemoryLine(t, MemorySections.books, '《三体》已抓 50 章',
          sameEntity: sameBookEntity);
      t = upsertMemoryLine(t, MemorySections.books, '《斗破》已抓 50 章',
          sameEntity: sameBookEntity);
      final rows = parseMemoryDoc(t).body[MemorySections.books]!
          .where((l) => l.trim().isNotEmpty)
          .toList();
      expect(rows.length, 2);
    });

    test('内容完全没变 → 原样返回（不重写文件）', () {
      var t = emptyMemoryDoc();
      t = upsertMemoryLine(t, MemorySections.books, '《三体》已抓 50 章',
          sameEntity: sameBookEntity);
      final same = upsertMemoryLine(t, MemorySections.books, '《三体》已抓 50 章',
          sameEntity: sameBookEntity);
      expect(same, t);
    });

    test('历史遗留的多条同书旧行 → 一次 upsert 全收敛成一条', () {
      var t = emptyMemoryDoc();
      // 模拟旧版本 append 出来的三条矛盾进度
      t = appendMemoryLine(t, MemorySections.books, '《三体》已抓 10/800 章');
      t = appendMemoryLine(t, MemorySections.books, '《三体》已抓 50/800 章');
      t = appendMemoryLine(t, MemorySections.books, '《三体》已抓 120/800 章');
      t = upsertMemoryLine(t, MemorySections.books, '《三体》已抓 800/800 章（全）',
          sameEntity: sameBookEntity);
      final rows = parseMemoryDoc(t).body[MemorySections.books]!
          .where((l) => l.trim().isNotEmpty)
          .toList();
      expect(rows.length, 1);
      expect(rows.first.contains('800/800'), isTrue);
    });

    test('bookTitleOf / sameBookEntity：取书名与判同一本', () {
      expect(bookTitleOf('《三体》来自 x'), '三体');
      expect(bookTitleOf('没有书名号'), '');
      expect(sameBookEntity('《三体》A', '《三体》B'), isTrue);
      expect(sameBookEntity('《三体》A', '《斗破》B'), isFalse);
      expect(sameBookEntity('随手记一句', '《三体》A'), isFalse);
    });
  });

  group('removeMemoryLines', () {    test('删掉匹配关键词的行，其余保留', () {
      var t = emptyMemoryDoc();
      t = appendMemoryLine(t, MemorySections.books, '《三体》抓到第 3 卷');
      t = appendMemoryLine(t, MemorySections.books, '《斗破》抓到第 10 卷');
      final next = removeMemoryLines(t, MemorySections.books, '三体');
      expect(next.contains('三体'), isFalse);
      expect(next.contains('斗破'), isTrue);
    });

    test('没有匹配返回原文', () {
      var t = emptyMemoryDoc();
      t = appendMemoryLine(t, MemorySections.books, '《三体》');
      expect(removeMemoryLines(t, MemorySections.books, '不存在的词'), t);
    });

    test('分区不存在返回原文', () {
      final t = emptyMemoryDoc();
      expect(removeMemoryLines(t, '不存在的分区', 'x'), t);
    });

    test('空查询返回原文（不能把整个分区删空）', () {
      var t = emptyMemoryDoc();
      t = appendMemoryLine(t, MemorySections.habits, 'A');
      expect(removeMemoryLines(t, MemorySections.habits, '   '), t);
    });
  });

  group('memoryIsEmpty', () {
    test('有任意条目即非空', () {
      final t = appendMemoryLine(emptyMemoryDoc(), MemorySections.notes, '一句话');
      expect(memoryIsEmpty(t), isFalse);
    });

    test('纯骨架 / 空串 / 只有标题说明 视为空', () {
      expect(memoryIsEmpty(''), isTrue);
      expect(memoryIsEmpty('# AI 记忆\n\n## 用户习惯\n\n'), isTrue);
    });
  });

  group('clipMemoryForPrompt', () {
    test('未超长原样返回', () {
      const t = '# AI 记忆\n- A';
      expect(clipMemoryForPrompt(t, maxChars: 100), t);
    });

    test('超长截断并给出提示', () {
      final t = 'A' * 100;
      final c = clipMemoryForPrompt(t, maxChars: 20);
      expect(c.startsWith('A' * 20), isTrue);
      expect(c.contains('截断'), isTrue);
    });

    test('v1.26.62 退回到整行末尾，不把一条记忆切半句', () {
      // 每条 8 字：maxChars=22 会落在第 3 行中间；last newline 在 18，18>=floor(22*.8)=17 → 退到 18
      final t = ['AAAAAAAA', 'BBBBBBBB', 'CCCCCCCC', 'DDDDDDDD'].join('\n');
      final c = clipMemoryForPrompt(t, maxChars: 22);
      final body = c.split('\n…').first;
      expect(body, 'AAAAAAAA\nBBBBBBBB', reason: '应退到第 2 行末尾，不保留半行');
      expect(c.contains('截断'), isTrue);
    });
  });

  group('parseMemoryExtract（提炼结果解析）', () {
    test('标准「标签: 内容」四类都能归位', () {
      final r = parseMemoryExtract(
        '用户习惯: 喜欢黑暗向、节奏快的网文\n'
        '资源站与入口: shuhaige.com 能稳定抓\n'
        '抓过的书: 《三体》已抓到第 3 卷，来源 shuhaige\n'
        '其他备注: 用户常用 iPhone 阅读',
      );
      expect(r.length, 4);
      expect(r[0].section, MemorySections.habits);
      expect(r[0].content.contains('黑暗向'), isTrue);
      expect(r[1].section, MemorySections.resources);
      expect(r[2].section, MemorySections.books);
      expect(r[3].section, MemorySections.notes);
    });

    test('带列表/强调/书名号/中英文冒号的脏输出也能认', () {
      final r = parseMemoryExtract(
        '- **用户习惯**: 爱看爽文\n'
        '【资源站与入口】：https://x.com\n'
        '## 抓过的书：某书 第 5 章\n',
      );
      expect(r.length, 3);
      expect(r[0].section, MemorySections.habits);
      expect(r[1].section, MemorySections.resources);
      expect(r[2].section, MemorySections.books);
    });

    test('认不出标签 / 无冒号 / 空内容 一律丢弃', () {
      final r = parseMemoryExtract(
        '这是一句没有标签的废话\n'
        '未知标签: 内容\n'
        '用户习惯:\n'
        '用户习惯: 有内容',
      );
      expect(r.length, 1);
      expect(r[0].content, '有内容');
    });

    test('空串 / 纯空白 → 空列表（不崩）', () {
      expect(parseMemoryExtract(''), isEmpty);
      expect(parseMemoryExtract('   \n  \n'), isEmpty);
    });

    test('classifySection 关键词归位', () {
      expect(classifySection('偏好'), MemorySections.habits);
      expect(classifySection('好用站点'), MemorySections.resources);
      expect(classifySection('URL'), MemorySections.resources);
      expect(classifySection('抓书进度'), MemorySections.books);
      expect(classifySection('其他总结'), MemorySections.notes);
      expect(classifySection('无关'), isNull);
    });
  });
}
