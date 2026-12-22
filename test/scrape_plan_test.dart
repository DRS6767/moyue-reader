// 扒书四步状态机的契约测试。
//
// 这几条判据都是**用户原话**推出来的，不许悄悄放宽：
//  · 「明确了上网搜就上网搜，俩路跑降低效率」→ `userWantsWebOnly` 必须能认出
//    「上网 / 网上 / 不用内置」，但**不能**把「网上有什么书源」判成只上网
//    （那是在问书源，不是在指定上网）；
//  · 「用户回复不对，再去别的网站扒」→ `isRejected` 必须按 **host** 判，
//    否则模型换个路径就把被否的站又交了一遍；
//  · 「问书的详细信息确认，不会扒错」→ `sameBook` 宁可判同一本（少问一句），
//    但作者明显不同且章数差一倍时必须判两本。

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/scrape_plan.dart';

void main() {
  group('stageBrief · 六个阶段各给一句「下一步」', () {
    test('idle → 先问要扒哪本', () {
      final b = stageBrief(ScrapeSession());
      expect(b, contains('下一步'));
      expect(b, contains('scrape_plan'));
      expect(b, contains('书名'));
    });

    test('verifying → 等用户回作者/章数/字数，不许开搜', () {
      final b = stageBrief(
        ScrapeSession(bookName: '恶役少爷', stage: ScrapeStage.verifying),
      );
      expect(b, contains('下一步'));
      expect(b, contains('作者'));
      expect(b, contains('章数'));
      expect(b, contains('不要'));
    });

    test('siteProposed → 把链接给用户，不再找第二个站', () {
      final b = stageBrief(
        ScrapeSession(
          bookName: '恶役少爷',
          siteUrl: 'https://a.com/book/1',
          stage: ScrapeStage.siteProposed,
        ),
      );
      expect(b, contains('下一步'));
      expect(b, contains('https://a.com/book/1'));
      expect(b, contains('web_fetch'));
      expect(b, contains('scrape_book'));
    });

    test('scraping → 先 dry_run 再全量，扒完核对章数', () {
      final b = stageBrief(
        ScrapeSession(bookName: '恶役少爷', stage: ScrapeStage.scraping),
      );
      expect(b, contains('下一步'));
      expect(b, contains('scrape_book'));
      expect(b, contains('dry_run'));
      expect(b, contains('audit_book_chapters'));
    });

    test('awaitingProof → 请用户校对，对/不对两条分支都写全', () {
      final b = stageBrief(
        ScrapeSession(bookName: '恶役少爷', stage: ScrapeStage.awaitingProof),
      );
      expect(b, contains('下一步'));
      expect(b, contains('audit_book_chapters'));
      expect(b, contains('propose_book_covers'));
      expect(b, contains('reject_site'));
    });

    test('done → 只剩换封面', () {
      final b = stageBrief(
        ScrapeSession(bookName: '恶役少爷', stage: ScrapeStage.done),
      );
      expect(b, contains('下一步'));
      expect(b, contains('propose_book_covers'));
    });
  });

  group('askDetailPrompt · 三件事一次问全', () {
    test('同时问作者 / 章数 / 字数', () {
      final p = askDetailPrompt(ScrapeSession(bookName: '恶役少爷'));
      expect(p, contains('作者'));
      expect(p, contains('章'));
      expect(p, contains('字'));
      expect(p, contains('恶役少爷'));
      // 一次问齐，不许拆成三轮。
      expect(p, contains('一次'));
    });

    test('已经知道的信息不重复问，只提「差的补上」', () {
      final p = askDetailPrompt(
        ScrapeSession(bookName: '恶役少爷', author: '张三', chapterCount: 500),
      );
      expect(p, contains('张三'));
      expect(p, contains('500'));
      expect(p, contains('差的我补上'));
    });
  });

  group('sameBook · 判「用户回的是不是同一本」', () {
    final base = ScrapeSession(
      bookName: '恶役少爷怎么可能会是圣女',
      author: '张三',
      chapterCount: 1000,
    );

    test('作者一致 → true', () {
      expect(sameBook(base, author: '张三'), isTrue);
    });

    test('章数差 5% 内 → true', () {
      expect(sameBook(base, chapters: 1040), isTrue);
    });

    test('名字一致 → true', () {
      expect(sameBook(base, name: '恶役少爷怎么可能会是圣女'), isTrue);
    });

    test('作者明显不同且章数差一倍 → false', () {
      expect(
        sameBook(base, author: '李四', chapters: 2100),
        isFalse,
      );
    });

    test('只给作者、且不同 → 不轻易否（宁可同一本）', () {
      // 用户可能记错作者，但没给章数佐证时不判两本 —— 少问一句比揪着不放好。
      expect(sameBook(base, author: '李四'), isTrue);
    });

    test('名字只给主干（省掉副标题）→ true', () {
      expect(sameBook(base, name: '恶役少爷'), isTrue);
    });
  });

  group('isRejected · 按 host 判被否的站', () {
    final s = ScrapeSession(bookName: 'x')
      ..rejectedSites.add('a.com');

    test('同一站 true', () {
      expect(isRejected(s, 'a.com'), isTrue);
    });

    test('别的站 false', () {
      expect(isRejected(s, 'b.com'), isFalse);
    });

    test('同 host 不同路径 true', () {
      expect(isRejected(s, 'https://a.com/book/1'), isTrue);
    });

    test('带 www / 端口 / scheme 都算同一站', () {
      expect(isRejected(s, 'http://www.a.com:8080/x?y=1'), isTrue);
    });
  });

  group('userWantsWebOnly · 「这轮只上网」的判据', () {
    const positives = [
      '上网搜这本书',
      '网上找找吧',
      '帮我网上扒一本',
      '不用内置书源',
      '别用书源，网上找',
      '上网扒下来',
      '网上扒',
      '网搜一下',
      '不要书源',
      '不靠书源，直接上网搜',
    ];
    for (final t in positives) {
      test('正例：「$t」→ true', () {
        expect(userWantsWebOnly(t), isTrue);
      });
    }

    const negatives = [
      '网上有什么书源',
      '书源里搜一下',
      '用内置源试试',
      '',
      '帮我找本小说',
      '下载这本书',
    ];
    for (final t in negatives) {
      test('反例：「$t」→ false', () {
        expect(userWantsWebOnly(t), isFalse);
      });
    }

    test('null → false（后台任务 / 单测里没有这一层）', () {
      expect(userWantsWebOnly(null), isFalse);
    });
  });

  group('parseStage · 参数里的阶段名两种写法都认', () {
    test('snake_case 与 camelCase', () {
      expect(parseStage('site_proposed'), ScrapeStage.siteProposed);
      expect(parseStage('siteProposed'), ScrapeStage.siteProposed);
      expect(parseStage('awaiting_proof'), ScrapeStage.awaitingProof);
      expect(parseStage('verifying'), ScrapeStage.verifying);
      expect(parseStage('done'), ScrapeStage.done);
    });

    test('认不出来的返回 null', () {
      expect(parseStage('随便写的'), isNull);
      expect(parseStage(null), isNull);
    });
  });

  group('ScrapePlanStore · 会话隔离', () {
    test('不同会话各存各的', () {
      final store = ScrapePlanStore.instance..clearAll();
      store.of('s1').bookName = '甲书';
      store.of('s2').bookName = '乙书';
      expect(store.of('s1').bookName, '甲书');
      expect(store.of('s2').bookName, '乙书');
      store.clearAll();
    });

    test('peek 在 idle / 无记录时返回 null（不往提示词里塞空进度）', () {
      final store = ScrapePlanStore.instance..clearAll();
      expect(store.peek('nope'), isNull);
      store.of('s3'); // idle
      expect(store.peek('s3'), isNull);
      store.of('s3').stage = ScrapeStage.verifying;
      expect(store.peek('s3'), isNotNull);
      store.clearAll();
    });
  });
}