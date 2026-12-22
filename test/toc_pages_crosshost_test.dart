/// 目录分页的三处补齐（v1.26.10x，实网取证后改）：
///
///   1. **跨域分页要认**：分页链接挂在镜像/CDN 域上（`m.douyinxs.com` 的目录页，
///      6 组页码全指向 `tie-e.ddyyxs.cc`）。旧判据要求 host 相同 → 候选全拒 →
///      101 章的书只拿到 20 章。
///   2. **只有 1 个页码不算失败**：`1/2` 这种「当前页/总页数」形态只解析出一个
///      页码，旧判据 `nums.length >= 2` 直接判失败。
///   3. **分组不许提前 return**：组 A 只认出 `[2,3]` 就收工，组 B（认 `»`）没走到，
///      514 章的书只抓 100 章。
///
/// 这几条都是**静默失败**：不报错，只是书越读越少。所以每处都配了反例 ——
/// 放宽判据最怕把「友情链接 / 返回书页 / 加入书架」当成分页。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/page_pager.dart';

String _page(String body) => '<html><body>$body</body></html>';

void main() {
  group('跨域分页（host 不同也得认）', () {
    test('目录页在 A 域，页码指向镜像域的同目录 → 认出第 2 页', () {
      // 与 m.douyinxs.com 同形：目录页 host 是 `m.*`，页码全在 `tie-e.*`。
      const base = 'https://m.a.com/book/1/';
      final html = _page(
        '<a href="https://tie-e.b.cc/book/1/index_2.html">2</a>',
      );
      final plan = findTocPages(html, baseUrl: base);
      expect(plan.isPaged, isTrue);
      expect(plan.mode, 'page-links');
      expect(plan.pages, ['https://tie-e.b.cc/book/1/index_2.html']);
    });

    test('跨域页码组两条都收（index_2 / index_3）', () {
      final html = _page(
        '<a href="https://tie-e.b.cc/book/1/index_2.html">2</a>'
        '<a href="https://tie-e.b.cc/book/1/index_3.html">3</a>',
      );
      final plan = findTocPages(html, baseUrl: 'https://m.a.com/book/1/');
      expect(plan.pages, [
        'https://tie-e.b.cc/book/1/index_2.html',
        'https://tie-e.b.cc/book/1/index_3.html',
      ]);
    });

    test('跨域「下一页」同样认（`/bqg/1357560/` → `/bqg/1357560_2/`）', () {
      final html = _page(
        '<a href="https://tie-e.ddyyxs.cc/bqg/1357560_2/">下一页</a>',
      );
      final plan = findTocPages(html, baseUrl: 'https://m.douyinxs.com/bqg/1357560/');
      expect(plan.mode, 'next-link');
      expect(plan.pages, ['https://tie-e.ddyyxs.cc/bqg/1357560_2/']);
    });

    test('跨域下拉里全是区间（`21 - 40章`）→ 按区间顺序抓，跳过第 1 段', () {
      // m.douyinxs.com 实测骨架（裁剪）。
      final html = _page(
        '<select><option value="https://tie-e.b.cc/bqg/1/">1 - 20章</option>'
        '<option value="https://tie-e.b.cc/bqg/1_2/">21 - 40章</option>'
        '<option value="https://tie-e.b.cc/bqg/1_3/">41 - 60章</option>'
        '</select>',
      );
      final plan = findTocPages(html, baseUrl: 'https://m.a.com/bqg/1/');
      expect(plan.mode, 'range-links');
      expect(plan.pages, [
        'https://tie-e.b.cc/bqg/1_2/',
        'https://tie-e.b.cc/bqg/1_3/',
      ]);
      expect(plan.totalPages, 3);
    });

    test('反例：跨域友情链接 / 返回书页 / 加入书架 都不算分页', () {
      final html = _page(
        '<a href="https://friend.com/">友情链接</a>'
        '<a href="https://friend.com/book/2/">2</a>'
        '<a href="/book/">返回书页</a>'
        '<a href="javascript:void(0)">加入书架</a>',
      );
      final plan = findTocPages(html, baseUrl: 'https://m.a.com/book/1/');
      expect(plan.isPaged, isFalse);
      expect(plan.pages, isEmpty);
    });

    test('反例：跨域同目录但没有页码形态（只换了 host 的同一页）也不认', () {
      // path 与目录页一模一样、只换了 host —— 那是「镜像了同一页」，抓回来
      // 是同一批章节，认成第 2 页会让目录重复一遍。
      final html = _page('<a href="https://cdn.c.cc/book/1/">2</a>');
      final plan = findTocPages(html, baseUrl: 'https://m.a.com/book/1/');
      expect(plan.isPaged, isFalse);
    });
  });

  group('`1/2` 单页码形态：总页数要取出来，别判失败', () {
    test('`1/2` + 一条页码链接 → page-links，且含第 2 页', () {
      final html = _page(
        '<a class="page">1/2</a>'
        '<a href="/book/1/index_2.html">2</a>',
      );
      final plan = findTocPages(html, baseUrl: 'https://x.com/book/1/');
      expect(plan.mode, 'page-links');
      expect(plan.totalPages, 2);
      expect(plan.pages, ['https://x.com/book/1/index_2.html']);
    });

    test('`1 / 2`（带空格）/ `第1/2页` / `共2页` 的写法都认', () {
      for (final marker in ['1 / 2', '第1/2页', '（1/2）', '共2页']) {
        final html = _page('$marker<a href="index_2.html">2</a>');
        final plan = findTocPages(html, baseUrl: 'https://x.com/book/1/');
        expect(plan.totalPages, 2, reason: '「$marker」没取到总页数');
        expect(plan.pages, contains('https://x.com/book/1/index_2.html'));
      }
    });

    test('只有当前页、取不到总数时仍走 `下一页` 链式（不硬补页）', () {
      final html = _page('<a href="index_2.html">下一页</a>');
      final plan = findTocPages(html, baseUrl: 'https://x.com/book/1/');
      expect(plan.mode, 'next-link');
      expect(plan.totalPages, 0);
    });
  });

  group('分组不提前 return：组 A 页码不够时要合并组 B', () {
    test('组 A 只给 `[2,3]` + 组 B 给 `»`（index_6）→ 两个来源都并进来', () {
      final html = _page(
        '<a href="index_2.html">2</a>'
        '<a href="index_3.html">3</a>'
        '<a href="index_6.html">&raquo;</a>',
      );
      final plan = findTocPages(html, baseUrl: 'https://x.com/book/1/');
      expect(plan.mode, 'page-links');
      expect(plan.pages, contains('https://x.com/book/1/index_6.html'));
      expect(plan.pages, contains('https://x.com/book/1/index_3.html'));
      expect(plan.pages.length, 3);
    });

    test('16kbook 实测骨架：`1/6` + `[2,3]` + `»`(index_6) → 按模板补到 2..6', () {
      final html = _page(
        '<a class="page-link">1/6</a>'
        '<a class="page-link" href="/83/83010/index_2.html">2</a>'
        '<a class="page-link" href="/83/83010/index_3.html">3</a>'
        '<a class="page-link" href="/83/83010/index_6.html">'
        '<span>&raquo;</span></a>',
      );
      final plan = findTocPages(html, baseUrl: 'https://www.16kbook.net/83/83010/');
      expect(plan.mode, 'page-links');
      expect(plan.totalPages, 6);
      expect(plan.pages, [
        'https://www.16kbook.net/83/83010/index_2.html',
        'https://www.16kbook.net/83/83010/index_3.html',
        'https://www.16kbook.net/83/83010/index_4.html',
        'https://www.16kbook.net/83/83010/index_5.html',
        'https://www.16kbook.net/83/83010/index_6.html',
      ]);
    });
  });

  group('回归：原有同域形态不能改坏', () {
    test('同域页码组 index_2/3/4 仍是 page-links，顺序不变', () {
      final html = _page(
        '<a href="index_2.html">2</a>'
        '<a href="index_3.html">3</a>'
        '<a href="index_4.html">4</a>',
      );
      final plan = findTocPages(html, baseUrl: 'http://x.com/book/1/');
      expect(plan.mode, 'page-links');
      expect(plan.pages, [
        'http://x.com/book/1/index_2.html',
        'http://x.com/book/1/index_3.html',
        'http://x.com/book/1/index_4.html',
      ]);
    });

    test('同域只有一条「下一页」仍是 next-link', () {
      final html = _page('<a href="index_2.html">下一页</a>');
      final plan = findTocPages(html, baseUrl: 'http://x.com/book/1/');
      expect(plan.mode, 'next-link');
    });

    test('「下一章」不是目录分页', () {
      final html = _page('<a href="/book/1/999.html">下一章</a>');
      final plan = findTocPages(html, baseUrl: 'http://x.com/book/1/');
      expect(plan.isPaged, isFalse);
    });

    test('页面没有分页 → none，describeTocPlan 为空', () {
      final html = _page('<a href="/book/1/1.html">第1章</a>');
      final plan = findTocPages(html, baseUrl: 'http://x.com/book/1/');
      expect(plan.isPaged, isFalse);
      expect(describeTocPlan(plan), '');
    });
  });
}
