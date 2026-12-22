import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_repo.dart';

/// loadToc 目录加载修复的纯逻辑单测：
///   · ruleBookInfo.tocUrl 回退选择（顶层 tocUrl 空时才用）；
///   · 首项垃圾跳过（导航/分类/开始阅读按钮等）。
/// 实网链路另见手动验收，这里只钉死可离线复现的判据。
void main() {
  group('pickTocPlan：目录地址回退选择', () {
    test('顶层 tocUrl 非空 → 优先用它，且用 tocIdPattern 展开 %s', () {
      final p = SourceRepo.pickTocPlan(
        topTocUrl: '/novel/list/%s/1.html',
        topTocIdPattern: r'/novel/(\d+)\.html',
        bookInfoTocRule: '#ls0@a@href',
        bookUrl: 'https://m.ibbxs.com/novel/12345.html',
      );
      expect(p.useBookInfo, isFalse);
      expect(p.url, '/novel/list/12345/1.html');
      expect(p.id, '12345');
    });

    test('顶层 tocUrl 为空、ruleBookInfo.tocUrl 非空 → 回退用它（最关键一条）', () {
      final p = SourceRepo.pickTocPlan(
        topTocUrl: '',
        topTocIdPattern: '',
        bookInfoTocRule: 'text.开始阅读@href',
        bookUrl: 'http://wap.ddsk.la/book/1/',
      );
      expect(p.useBookInfo, isTrue);
      expect(p.rule, 'text.开始阅读@href');
      expect(p.url, '');
    });

    test('两者都空 → 走无独立目录页路径', () {
      final p = SourceRepo.pickTocPlan(
        topTocUrl: '   ',
        topTocIdPattern: '',
        bookInfoTocRule: '  ',
        bookUrl: 'https://www.16kbook.net/book/1/',
      );
      expect(p.useBookInfo, isFalse);
      expect(p.url, '');
    });

    test('顶层 tocUrl 含 %s 但 tocIdPattern 匹配不到 → 不展开、保留原模板', () {
      final p = SourceRepo.pickTocPlan(
        topTocUrl: '/book/%s/toc',
        topTocIdPattern: r'/x/(\d+)',
        bookInfoTocRule: '',
        bookUrl: 'https://a.com/book/9/',
      );
      // id 为空且模板含 %s：仍返回模板（旧行为保持一致，不擅自 resolve）
      expect(p.useBookInfo, isFalse);
      expect(p.url, '/book/%s/toc');
    });
  });

  group('isJunkTocFirstItem：首项垃圾判定', () {
    final base = 'https://www.16kbook.net/book/12345/';
    const cases = <String>[
      '欢迎收藏本站',
      '展开目录',
      '最新章节',
      '玄幻奇幻',
      '修真武侠',
      '开始阅读',
      '加入书架',
      '章节目录',
      '返回目录',
      '目录',
    ];
    for (final t in cases) {
      test('命中导航词「$t」→ 判垃圾', () {
        expect(
          SourceRepo.isJunkTocFirstItem(t, '$base${t.hashCode}.html',
              baseUrl: base),
          isTrue,
        );
      });
    }

    test('指回目录页本身 → 判垃圾', () {
      expect(
        SourceRepo.isJunkTocFirstItem('第一章 开端', base, baseUrl: base),
        isTrue,
      );
    });

    test('指到根地址 / 裸域 → 判垃圾', () {
      expect(
        SourceRepo.isJunkTocFirstItem('首页', 'https://www.16kbook.net/',
            baseUrl: base),
        isTrue,
      );
      expect(
        SourceRepo.isJunkTocFirstItem('站点', 'https://www.16kbook.net',
            baseUrl: base),
        isTrue,
      );
    });

    test('分类/列表页（…/list?type=1）→ 判垃圾', () {
      expect(
        SourceRepo.isJunkTocFirstItem(
            '玄幻奇幻', 'https://www.16kbook.net/sort/1', baseUrl: base),
        isTrue,
      );
    });

    test('正常章节（第X章 + 数字.html）→ 不判垃圾', () {
      expect(
        SourceRepo.isJunkTocFirstItem(
            '第一章 风起', '$base${10001}.html', baseUrl: base),
        isFalse,
      );
      expect(
        SourceRepo.isJunkTocFirstItem(
            '第1234章 大结局', 'https://www.16kbook.net/read/1234.html',
            baseUrl: base),
        isFalse,
      );
    });

    test('空标题 / 空 url → 判垃圾', () {
      expect(SourceRepo.isJunkTocFirstItem('', '${base}1.html', baseUrl: base),
          isTrue);
      expect(SourceRepo.isJunkTocFirstItem('第一章', '   ', baseUrl: base),
          isTrue);
    });
  });

  group('dropJunkFirstItem：只丢第 1 条', () {
    const good = [
      Chapter(name: '第一章 起', url: 'https://a.com/b/1.html'),
      Chapter(name: '第二章 承', url: 'https://a.com/b/2.html'),
    ];
    test('首项正常 → 原样返回', () {
      final out = SourceRepo.dropJunkFirstItem(good, baseUrl: 'https://a.com/b/');
      expect(out.length, 2);
      expect(out.first.name, '第一章 起');
    });

    test('首项是「开始阅读」按钮、次项才是第一章 → 丢掉首项', () {
      final list = [
        const Chapter(name: '开始阅读', url: 'https://a.com/b/read.html'),
        ...good,
      ];
      final out = SourceRepo.dropJunkFirstItem(list, baseUrl: 'https://a.com/b/');
      expect(out.length, 2);
      expect(out.first.name, '第一章 起');
    });

    test('中间出现疑似导航词不受影响（只在首项判）', () {
      final list = [
        const Chapter(name: '第一章', url: 'https://a.com/b/1.html'),
        const Chapter(name: '作者的话·加入书架', url: 'https://a.com/b/x.html'),
      ];
      final out = SourceRepo.dropJunkFirstItem(list, baseUrl: 'https://a.com/b/');
      expect(out.length, 2); // 首项正常，不动中间
    });

    test('空列表 → 空列表', () {
      expect(SourceRepo.dropJunkFirstItem(const []).length, 0);
    });
  });
}
