/// AI 助手 · 文献（论文 / 公版书 / 学术专著）工具
///
/// 【为什么要和 search_tools 分开】
/// `search_books` 只跑 4 个源（Libgen / 古登堡 / 标准电子书 / arXiv），刻意跳过
/// Crossref 与 Sci-Hub —— 它们要 DOI、按书名搜基本全空，混进「找书」里只会
/// 拖慢主链路。但「找论文」恰恰相反：Crossref 是元数据总入口、Sci-Hub 是
/// 按 DOI 取全文的唯一手段，少了这两个，学术检索就是残的。
///
/// 所以这里给的是**完整八源**检索，并且和文献库页面（`lib/ui/lit_page.dart`）
/// 走同一个 `LitRepo`、同一条入库路径 —— AI 找到的和用户自己搜到的，
/// 落盘位置、书架标签、去重口径完全一致，不会出现「AI 下的一份 + 手搜的一份」。
///
/// 【为什么不复用 download_book 下载】
/// `download_book` 落的是 `importLocalFile` 默认来源（「本地导入」），而文献
/// 详情页 / 文献库落的是 `lit://` + 「文献」标签。同一条论文用两条路下会得到
/// 两条书架记录、点开一个有一个没有。这里按文献页的口径下，`lit://` 去重
/// 才能生效。
library;

import '../../core/native.dart' show PickedFile;
import '../../lit/lit_repo.dart';
import '../../main.dart' show app;
import '../search/book_search_service.dart';
import 'tool.dart';

/// 单源说明，用于工具描述里告诉模型「该把哪个源留给哪种查询」。
const _sourceNotes = <String, String>{
  'libgen': 'Libgen · 外文专著与教材扫描版（PDF/DJVU 为主，按书名/作者搜）',
  'gutenberg': '古登堡 · 公版经典（epub/txt，应用内可直接读）',
  'se': '标准电子书 · 精校公版（epub，排版最好）',
  'arxiv': 'arXiv · 预印本论文（PDF，带摘要）',
  'crossref': 'Crossref · 期刊论文元数据（按标题/作者/DOI，给的是书目不是全文）',
  'unpaywall': 'Unpaywall · 合法开放获取全文（**必须传 DOI**）',
  'scihub': 'Sci-Hub · 按 DOI 取付费论文全文（**必须传 DOI**）',
  // 【v1.26.40】GitHub 不是书目库：它命中的是「作者自己放在代码托管上的
  // 书稿 / 开源手册 / 公版书扫描件」，raw 链接可直接下。对中文古籍、
  // 技术手册、GitHub 上整理的书单最有效，对正规出版社的新书基本无效。
  'github': 'GitHub 书库 · 作者自托管的书稿与开源手册（PDF/EPUB/TXT 直下）',
};

class PaperTools {
  static List<Tool> all() => [_search(), _download()];

  static Tool _search() => _FnTool(
    name: 'search_papers',
    description:
        '在**文献库的八个源**里检索论文、学术专著、公版书、开源书稿，返回候选卡片'
        '（不会自动下载）。用户要「找论文 / 找文献 / 找某篇研究 / 要 DOI 全文 / '
        '找公版名著」时用它 —— 这条路的源和 `search_books` 不一样，'
        '多了 Crossref 与 Sci-Hub，也多了按 DOI 直取全文的能力。\n'
        '【八个源各自管什么】\n'
        '${_sourceNotes.entries.map((e) => '  · ${e.value}').join('\n')}\n'
        '【query 怎么写】\n'
        '  · 按标题搜：把论文标题**整串原样**传（英文标题别翻译、别只取前几个词），'
        'Crossref / arXiv / Libgen 都吃标题子串。\n'
        '  · 手上有 DOI（形如 `10.1038/nature12373`）：直接传 DOI，'
        '并且**同时传 source: "scihub"**（付费全文）或 `"unpaywall"`（合法 OA），'
        '这两个源对纯书名是不工作的。\n'
        '  · 一部都搜不到时：先把标题去掉副标题再试一次，再不行换作者名 + 年份。\n'
        '【和别的工具的关系】中文网络小说不要用这个（用 `search_novels`）；'
        '找中文出版物 / 电子书用 `search_books`。三条路互斥，不要串着试。',
    schema: objectSchema(
      {
        'query': {
          'type': 'string',
          'description': '论文标题整串 / 书名 / DOI（原样，不要翻译、不要拆）',
        },
        'source': {
          'type': 'string',
          'description':
              '可选：只搜一个源（libgen|gutenberg|se|arxiv|crossref|unpaywall|'
              'scihub|github），省略 = 八个全跑',
        },
        'limit': {'type': 'integer', 'description': '最多返回几条，1~40，默认 20'},
      },
      required: ['query'],
    ),
    handler: (a) async {
      final q = a.str('query')?.trim() ?? '';
      if (q.isEmpty) return OpResult.fail('请告诉我要找哪篇文献（标题或 DOI）。');
      final limit = (a.integer('limit') ?? 20).clamp(1, 40);
      final one = a.str('source')?.trim();
      if (one != null && one.isNotEmpty && !LitRepo.allSources.contains(one)) {
        return OpResult.fail(
          '没有这个文献源：$one。可用的有 ${LitRepo.allSources.join(' / ')}。',
        );
      }
      try {
        final r = await LitRepo.instance.search(
          q,
          only: (one == null || one.isEmpty) ? null : {one},
          // 比书库那条路给得多一点：Libgen 实测 5~20 秒，Crossref/arXiv 一两秒，
          // 25 秒能把「慢源自己超时、快源早就摆上屏」这个形状保持住。
          sourceBudget: const Duration(seconds: 25),
        );
        if (r.hits.isEmpty) {
          final onlyDoi = q.contains('10.') && q.contains('/');
          return OpResult.fail(
            '七个文献源里都没有「$q」的结果。'
            '${r.errors.isNotEmpty ? '（${r.errors.take(3).join('；')}）' : ''}'
            '${onlyDoi ? '' : '如果手上有 DOI，把 DOI 原样传进来再试一次——'
                      'Sci-Hub / Unpaywall 只认 DOI，不认书名。'}',
            data: {'items': const [], 'errors': r.errors},
          );
        }
        // 登记进同一张表：卡片的重试下载 / 详情页都按 key 反查这条命中。
        for (final h in r.hits) {
          BookSearchService.instance.register(h);
        }
        final items = [
          for (final h in r.hits.take(limit))
            {
              'key': h.key,
              'title': h.title,
              'author': h.author,
              'ext': h.ext,
              'size': h.size.isEmpty ? '大小未知' : h.size,
              'source': LitRepo.nameOf(h.source),
              'year': h.year,
              'language': h.language,
              // 完整命中跟着卡片走：会话重启后点卡片进详情页不必重搜。
              'hit': h.toJson(),
            },
        ];
        final bySource = <String, int>{};
        for (final h in r.hits) {
          bySource[LitRepo.nameOf(h.source)] =
              (bySource[LitRepo.nameOf(h.source)] ?? 0) + 1;
        }
        final dist = bySource.entries
            .map((e) => '${e.key} ${e.value} 条')
            .join('、');
        final hasReadable = r.hits.any((h) => h.readableInApp);
        return OpResult.ok(
          '找到 ${r.hits.length} 条文献（$dist）'
          '${r.errors.isNotEmpty ? '，${r.errors.length} 个源未返回：${r.errors.take(2).join('；')}' : ''}。\n'
          '请看下面的卡片：点开可以看摘要与来源，选一条用 `download_paper` 下载入库。'
          '${hasReadable ? '' : '这批以 PDF 为主，入库后在应用内逐页阅读。'}',
          data: {'items': items, 'errors': r.errors, 'total': r.hits.length},
        );
      } catch (e) {
        return OpResult.fail('文献检索失败：$e');
      }
    },
  );

  static Tool _download() => _FnTool(
    name: 'download_paper',
    description:
        '把 `search_papers` 选中的那篇文献下载到本机并加入书架（`lit://` 文献'
        '条目，和文献库页面下载的完全一致）。只在用户明确说「下这篇 / 要第 N 条」'
        '时调用。\n'
        'EPUB / TXT 入库后应用内直接读；PDF 入库后在应用内逐页翻，'
        'DOC/CAJ/DJVU 交给系统里的应用打开 —— 下载前不要断言用户「打不开」。',
    schema: objectSchema(
      {
        'key': {'type': 'string', 'description': 'search_papers 返回结果里的 key'},
      },
      required: ['key'],
    ),
    handler: (a) async {
      final key = a.str('key')?.trim() ?? '';
      if (key.isEmpty) return OpResult.fail('缺少要下载哪一篇（key）。');
      final hit = BookSearchService.instance.hitByKey(key);
      if (hit == null) {
        return OpResult.fail('这条结果已过期，请重新用 search_papers 搜一次再下载。');
      }
      try {
        final dl = await LitRepo.instance.download(hit);
        final title = hit.title.trim().isEmpty ? dl.filename : hit.title.trim();
        // 与文献详情页同一条入库口径：能读的走 importLocalFile 带 lit 标签，
        // 版式文档走 addLitEntry。两条路都以 `lit://` 去重，重复下载不会多出一条。
        try {
          if (hit.readableInApp) {
            await app.importLocalFile(
              PickedFile(dl.path, dl.filename),
              sourceUrl: 'lit',
              sourceName: '文献',
              titleOverride: title,
              authorOverride: hit.author,
              introOverride: hit.summary,
              kindOverride: hit.ext.toUpperCase(),
            );
          } else {
            await app.addLitEntry(
              path: dl.path,
              title: title,
              author: hit.author,
              intro: hit.summary,
              ext: hit.ext,
            );
          }
        } catch (e) {
          return OpResult.ok(
            '文件已经下载好了（${dl.filename}，${_mb(dl.bytes)}），'
            '但加入书架时出错了：$e。文件在 ${dl.path}。',
            data: {'path': dl.path, 'filename': dl.filename, 'imported': false},
          );
        }
        return OpResult.ok(
          '已下载并加入书架（文献）：《$title》，'
          '${hit.ext.toUpperCase().isEmpty ? '未知格式' : hit.ext.toUpperCase()}，'
          '${_mb(dl.bytes)}。'
          '${hit.readableInApp ? '可以直接点开读。' : '点开会在应用内逐页阅读（PDF）或交给系统应用。'}',
          data: {
            'path': dl.path,
            'filename': dl.filename,
            'bytes': dl.bytes,
            'imported': true,
          },
        );
      } catch (e) {
        final msg = e.toString().replaceFirst('Bad state: ', '');
        return OpResult.fail('下载失败：$msg');
      }
    },
  );

  /// 字节数 → 人能读的大小（和 search_tools 里那份保持同一个口径）。
  static String _mb(int bytes) => bytes > 1 << 20
      ? '${(bytes / (1 << 20)).toStringAsFixed(1)} MB'
      : '${(bytes / 1024).toStringAsFixed(0)} KB';
}

class _FnTool extends Tool {
  _FnTool({
    required this.name,
    required this.description,
    required this.schema,
    required this.handler,
  });
  @override
  final String name;
  @override
  final String description;
  final Map<String, dynamic> schema;
  final Future<OpResult> Function(ToolArgs) handler;

  @override
  bool get destructive => false;

  @override
  Map<String, dynamic> get parametersSchema => schema;
  @override
  Future<OpResult> run(ToolArgs args) => handler(args);
}
