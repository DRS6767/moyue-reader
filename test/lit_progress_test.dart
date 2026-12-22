// 界面判据：什么时候该转圈、空列表该说什么、尾部该挂什么。
//
// 全部源自用户报过的具体现象：
//   「文献库搜索全部一直在转圈，被其他慢的源影响了」→ shouldSpin
//   「哪个源先有结果就在全部显示那些结果先」→ 有结果立刻退出转圈
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/lit/lit_models.dart';
import 'package:moyue_reader/lit/lit_progress.dart';

LitHit _hit(String source) => LitHit(
  source: source,
  id: 'i',
  title: 't',
  author: 'a',
  ext: 'epub',
  directUrl: null,
);

void main() {
  group('shouldSpin', () {
    test('一家都没回话、也没有结果 → 转圈', () {
      expect(
        shouldSpin(busy: true, hitCount: 0, pendingCount: 6, totalSources: 6),
        isTrue,
      );
    });

    test('快源先落地（有结果）→ 立刻不转圈，哪怕还有 5 家没回', () {
      // 这正是用户报的现象：古登堡 1 秒就回来了，但界面要等 Libgen 十几秒。
      expect(
        shouldSpin(busy: true, hitCount: 3, pendingCount: 5, totalSources: 6),
        isFalse,
      );
    });

    test('快源先落地但返回 0 条 → 也不转圈（要给出进展文案）', () {
      // 一个源正常返回空时，pending 已经从 6 划到 5；此时该显示
      // 「剩下几家还在检索」，不是继续转圈。
      expect(
        shouldSpin(busy: true, hitCount: 0, pendingCount: 5, totalSources: 6),
        isFalse,
      );
    });

    test('全部收完 → 不转圈，交给列表或空提示', () {
      expect(
        shouldSpin(busy: false, hitCount: 0, pendingCount: 0, totalSources: 6),
        isFalse,
      );
    });
  });

  group('emptyHint', () {
    test('还没搜过 → 说明各源与 DOI 优先级', () {
      final h = emptyHint(keyword: '', pending: const [], errors: const []);
      expect(h, contains('古登堡'));
      expect(h, contains('Libgen'));
      expect(h, contains('Crossref'));
      expect(h, contains('DOI'));
      // v1.26.9 起 DOI 是先 Unpaywall 再 Sci-Hub，文案不能再只说 Sci-Hub
      expect(h, contains('Unpaywall'));
    });

    test('搜过、还有源在路上 → 点名是谁，别让用户以为没结果', () {
      final h = emptyHint(
        keyword: 'dickens',
        pending: const ['Libgen', 'Sci-Hub'],
        errors: const [],
      );
      expect(h, contains('Libgen'));
      expect(h, contains('Sci-Hub'));
      expect(h, contains('已到的结果会立刻显示'));
      // 不能显示成「没有结果」
      expect(h, isNot(contains('换个关键词')));
    });

    test('无关键词的目录失败也优先展示错因', () {
      final h = emptyHint(
        keyword: '',
        pending: const [],
        errors: const ['古登堡目录加载失败：连接超时'],
      );
      expect(h, '古登堡目录加载失败：连接超时');
      expect(h, isNot(contains('Libgen')));
    });

    test('全部回音、有错 → 把错因摊出来', () {
      final h = emptyHint(
        keyword: 'dickens',
        pending: const [],
        errors: const ['Libgen：连接超时', 'Sci-Hub：无 DOI'],
      );
      expect(h, contains('连接超时'));
      expect(h, contains('无 DOI'));
    });

    test('全部回音、无错 → 提示换词', () {
      expect(
        emptyHint(keyword: 'x', pending: const [], errors: const []),
        '换个关键词，或换一个源试试。',
      );
    });
  });

  group('tailLines', () {
    test('有结果但慢源还在走 → 尾部挂一行「还在等」', () {
      final t = tailLines(pending: const ['Libgen'], errors: const []);
      expect(t.length, 1);
      expect(t.single, contains('还在等'));
      expect(t.single, contains('Libgen'));
    });

    test('「还在等」在前，错因在后', () {
      final t = tailLines(
        pending: const ['Sci-Hub'],
        errors: const ['Arxiv：超时'],
      );
      expect(t.first, contains('还在等'));
      expect(t.last, contains('Arxiv'));
    });

    test('全部收完、无错 → 不追加（列表尾部干净）', () {
      expect(tailLines(pending: const [], errors: const []), isEmpty);
    });
  });

  group('countBySource', () {
    test('按源计数', () {
      final m = countBySource(<LitHit>[
        _hit('libgen'),
        _hit('libgen'),
        _hit('arxiv'),
      ]);
      expect(m['libgen'], 2);
      expect(m['arxiv'], 1);
      expect(m.containsKey('gutenberg'), isFalse);
    });
  });
}
