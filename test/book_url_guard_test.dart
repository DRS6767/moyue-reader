// 「这条地址是不是一本书的书页」判据的契约测试。
//
// 标 false 的那几条里，有 4 条是**实网体检真抓错过的地址**（`tool/
// source_open_probe_report.md`）：它们都是 200、都能打开，但存进书架后点进去
// `loadToc` 抓不到目录 → 用户看到「加载失败」。判据就是为了这类地址而生，
// 所以它们必须逐条固定下来，改判据时不许悄悄放宽。
//
// 标 true 的则是合法书页的各种常见形态：一旦误杀，好源会看起来像坏了 ——
// 这比漏判严重，所以「不确定就放行」也在这里固定下来。

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_diag.dart';
import 'package:moyue_reader/data/source_repo.dart';

void main() {
  group('明确不是书页（false）', () {
    test('作者页 /author/2818/ —— 实网抓错过：ebookbao', () {
      expect(
        looksLikeBookPage('https://www.ebookbao.org/author/2818/'),
        isFalse,
      );
    });

    test('分类页 /sort/4/1/ —— 实网抓错过：xiaoshuo59', () {
      expect(
        looksLikeBookPage('https://xiaoshuo59.com/sort/4/1/'),
        isFalse,
      );
    });

    test('分类页 /sort/4/1/ —— 实网抓错过：yeshuyuan', () {
      expect(
        looksLikeBookPage('https://yeshuyuan.net/sort/4/1/'),
        isFalse,
      );
    });

    test('移动站首页 / —— 实网抓错过：gdpsw', () {
      expect(looksLikeBookPage('https://m.gdpsw.com/'), isFalse);
    });
  });

  group('明确是书页（true）', () {
    test('/book/12345/', () {
      expect(
        looksLikeBookPage('https://www.xxbiquge.com/book/12345/'),
        isTrue,
      );
    });

    test('/12/12345/ —— 杰奇系按「分类id/书id」分目录', () {
      expect(
        looksLikeBookPage('https://www.xxbiquge.com/12/12345/'),
        isTrue,
      );
    });

    test('/12345.html —— 静态化的书页', () {
      expect(
        looksLikeBookPage('https://www.xxbiquge.com/12345.html'),
        isTrue,
      );
    });

    test('/novel/abc/123.html —— 路径里夹字母，靠数字 id 认', () {
      expect(
        looksLikeBookPage('https://www.xxbiquge.com/novel/abc/123.html'),
        isTrue,
      );
    });

    test('/info/999/ —— legado 常见书页路径', () {
      expect(looksLikeBookPage('https://a.com/info/999/'), isTrue);
    });
  });

  group('边界', () {
    test('空串', () {
      expect(looksLikeBookPage(''), isFalse);
    });

    test('裸斜杠（首页）', () {
      expect(looksLikeBookPage('https://a.com/'), isFalse);
    });

    test('/?s=%E5%A4%A9 —— 搜索结果页（query 带 s=）', () {
      expect(
        looksLikeBookPage('https://www.xxbiquge.com/?s=%E5%A4%A9'),
        isFalse,
      );
    });

    test('/tag/xuanhuan —— 标签页', () {
      expect(
        looksLikeBookPage('https://www.xxbiquge.com/tag/xuanhuan'),
        isFalse,
      );
    });

    test('/sort/1234/ —— 坏判据必须先于「≥3 位数字」', () {
      // 这条是判据顺序的钉子：`/sort/1234/` 同时满足「分类页」和「路径里有
      // ≥3 位数字」。数字判据若不排在坏模式之后，分类页会被判成书页 —— 正好
      // 是实网体检里那 4 条源的形态。
      expect(looksLikeBookPage('https://a.com/sort/1234/'), isFalse);
    });

    test('/class_1/ —— 实网漏网：znxdxs 的 64 个书目链接被当成 64 章', () {
      // 旧判据要求栏目词后面紧跟 `/`、`.`、`:` 或结尾，`class` 后面跟的是
      // `_1`，于是放行了。这类页面上有几十个书目链接，解析器把它们全当章节，
      // 体检表里就显示成「ok，64 章」的假阳性。
      expect(looksLikeBookPage('https://a.com/class_1/'), isFalse);
      expect(looksLikeBookPage('https://a.com/class_12/'), isFalse);
      expect(looksLikeBookPage('https://a.com/class_1_2/'), isFalse);
      expect(looksLikeBookPage('https://a.com/sort-3/'), isFalse);
      expect(looksLikeBookPage('https://a.com/tag_2/'), isFalse);
      // 反向钉子：`/classic/` 不能被「class」误伤（`class` 后面是字母 i）。
      expect(looksLikeBookPage('https://a.com/classic/12345/'), isTrue);
    });

    test('/12/ —— 争议样例：按现判据判 true', () {
      // 保守放行：`/12/` 只有一个 2 位数字，既不像栏目页也没有书页路径段，
      // 判据认不出 ≠ 不是书页（不少站就是「目录id/书id」但只有一层，或者用
      // 自定义路由）。宁可让它排进结果，也不要误杀 —— 误杀会让好源看起来
      // 像坏了，用户根本没有别的线索可查。
      expect(looksLikeBookPage('https://a.com/12/'), isTrue);
    });

    test('站点跳到别的域名时不判否（sourceHost 不参与判定）', () {
      // 移动站 / 镜像 / CDN 换域名是常态：host 不同不代表书架里那条地址
      // 不是书页，所以路径判据照走。
      expect(
        looksLikeBookPage(
          'https://m.other-host.com/book/12345/',
          sourceHost: 'https://www.xxbiquge.com',
        ),
        isTrue,
      );
      expect(
        looksLikeBookPage(
          'https://m.other-host.com/author/2818/',
          sourceHost: 'https://www.xxbiquge.com',
        ),
        isFalse,
      );
    });

    test('不是 URL 的乱串', () {
      // `Uri.tryParse('这是一本书')` 其实能成功（相对引用），path 非空也没坏
      // 模式 —— 落到最后的保守放行。这条固定住：不因此崩溃。
      expect(looksLikeBookPage('这是一本书'), isTrue);
    });
  });

  group('matchSource（三级匹配）', () {
    BookSource src(String url, {String name = '源'}) =>
        BookSource(name: name, url: url);

    test('一级：严格相等，返回池里那一个（且是最先出现的）', () {
      final a = src('https://a.com/book/1', name: 'a');
      final b = src('https://a.com/book/1', name: 'b');
      expect(SourceRepo.matchSource([a, b], 'https://a.com/book/1'), same(a));
    });

    test('一级：大小写/尾斜杠不同**不**算严格命中，但二级能接住', () {
      // 严格相等保持原语义：`https://A.com` 与 `https://a.com` 是不同的字符串；
      // 交给规范化（host 小写）去接。
      final a = src('https://a.com');
      expect(SourceRepo.matchSource([a], 'https://A.com'), same(a));
    });

    test('二级：http://a.com 与 https://a.com/ （scheme + 尾斜杠）', () {
      final a = src('https://a.com/');
      expect(SourceRepo.matchSource([a], 'http://a.com'), same(a));
      expect(SourceRepo.matchSource([a], 'https://a.com'), same(a));
    });

    test('二级：路径也参与比较 —— 不同路径要靠三级同 host 才命中', () {
      final a = src('https://a.com/index.php');
      // 规范化后不同（`a.com/index.php` ≠ `a.com/book/2`），但 host 一样。
      expect(
        SourceRepo.matchSource([a], 'https://a.com/book/2.html'),
        same(a),
      );
    });

    test('三级：同 host 不同 path，取池里第一个', () {
      final a = src('https://a.com/one', name: 'a');
      final b = src('https://a.com/two', name: 'b');
      expect(SourceRepo.matchSource([a, b], 'https://a.com/whatever'), same(a));
    });

    test('完全不相关的 host → null（跨域名的书是另一本书）', () {
      expect(
        SourceRepo.matchSource([src('https://a.com')], 'https://b.com/x'),
        isNull,
      );
    });

    test('空 pool → null', () {
      expect(SourceRepo.matchSource(const [], 'https://a.com/'), isNull);
    });

    test('空串 / 解析不出来的 URL → null', () {
      expect(SourceRepo.matchSource([src('https://a.com')], ''), isNull);
      expect(SourceRepo.matchSource([src('https://a.com')], null), isNull);
      expect(SourceRepo.matchSource([src('https://a.com')], '://broken'), isNull);
      expect(SourceRepo.matchSource([src('https://a.com')], 'http://[bad'), isNull);
    });
  });

  group('normalizeBookTitle', () {
    test('书名号只是包裹：《斗破苍穹》 == 斗破苍穹', () {
      // 不能像括号那样「连内容一起删」——书名号里才是书名。
      expect(
        normalizeBookTitle('《斗破苍穹》'),
        normalizeBookTitle('斗破苍穹'),
      );
      expect(normalizeBookTitle('《斗破苍穹》'), '斗破苍穹');
    });

    test('括号状态：斗破苍穹（完本） == 斗破苍穹，半角括号同样', () {
      expect(
        normalizeBookTitle('斗破苍穹（完本）'),
        normalizeBookTitle('斗破苍穹'),
      );
      expect(
        normalizeBookTitle('斗破苍穹(完本)'),
        normalizeBookTitle('斗破苍穹'),
      );
    });

    test('空白：全角空格 / 半角空格 / 无空格 视为同一本', () {
      expect(
        normalizeBookTitle('斗破\u3000苍穹'),
        normalizeBookTitle('斗破 苍穹'),
      );
      expect(
        normalizeBookTitle('斗破\u3000苍穹'),
        normalizeBookTitle('斗破苍穹'),
      );
    });

    test('尾巴：斗破苍穹 最新章节 归一', () {
      expect(
        normalizeBookTitle('斗破苍穹 最新章节'),
        normalizeBookTitle('斗破苍穹'),
      );
      expect(
        normalizeBookTitle('斗破苍穹最新章节'),
        normalizeBookTitle('斗破苍穹'),
      );
    });

    test('大小写不敏感（英文名）', () {
      expect(
        normalizeBookTitle('Douluo Dalu'),
        normalizeBookTitle('douluo dalu'),
      );
    });

    test('空串 / 只有空白 → 空串（调用方必须当「不可比较」）', () {
      expect(normalizeBookTitle(''), '');
      expect(normalizeBookTitle('   '), '');
      expect(normalizeBookTitle('\u3000'), '');
    });
  });
}
