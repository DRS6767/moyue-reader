/// GitHub 开源书库适配器（v1.26.40）。
///
/// 【为什么加这一家】
/// 前面七家都是「书目库 / 论文库」：Libgen 是盗版镜像、古登堡与标准电子书
/// 是公有领域、arXiv/Crossref/Unpaywall/Sci-Hub 是论文。它们都没覆盖
/// **作者自己放在代码托管上的书**：技术书、开源手册、个人整理的书稿、
/// 中文公版书的扫描版。这类内容在 GitHub 上量很大，且是**直接可下的原始
/// 文件**（raw 链接），不需要换票据。
///
/// 【和别家不一样的地方：两次请求】
/// 别家一次检索就出结果。GitHub 只有「仓库搜索」接口，命中的是**仓库**
/// 不是文件；真正的书在仓库目录里。所以：
///   1. `/search/repositories` 搜仓库（1 次）；
///   2. 对排名靠前的几个仓库拉 `/repos/{full_name}/contents/`（每个 1 次），
///      从目录里挑出 pdf / epub / txt 等书文件。
/// 根目录没有书文件的仓库直接丢弃 —— 只把「真能下到东西」的条目摆出来，
/// 不给用户一堆点进去是 README 的空壳。
///
/// 【限流是常态，必须当成正常分支处理】
/// 未认证时 GitHub 的 REST 限额是 search 10 次/分钟、core 60 次/小时。
/// 用户连着搜几次很容易撞上 403。这里**不重试 403**（重试只会把限额烧得更快），
/// 直接抛一条「接口限流」让上层记成该源本轮失败 —— 其余六家的结果照常出。
library;

import 'dart:convert';

import 'lit_models.dart';
import 'lit_net.dart';

class GithubSource {
  static const id = 'github';
  static const name = 'GitHub 书库';
  static const host = 'https://api.github.com';

  /// 只有这些扩展名当成「书」。仓库里常见的 .md 不收：README、文档、
  /// 目录页都是 md，收进来会让搜索结果被说明文件占满。
  static const bookExts = <String>{
    'pdf',
    'epub',
    'txt',
    'mobi',
    'azw3',
    'djvu',
    'cbz',
    'cbr',
  };

  /// 一次检索最多展开几个仓库的目录。
  ///
  /// 每个展开都是一次真实请求，直接吃 core 限额（未认证 60 次/小时）。
  /// 4 个仓库 + 1 次搜索 = 5 次/检索，配合上限就是「一小时大约 12 轮」。
  /// 再放宽会让用户搜七八次就彻底没额度，体验反而更差。
  static const maxRepos = 4;

  /// 搜索限 `sort=stars`：同名仓库很多，星数是最省事的相关性代理。
  Uri searchUri(String query) => Uri.parse('$host/search/repositories').replace(
    queryParameters: <String, String>{
      'q': query,
      'sort': 'stars',
      'order': 'desc',
      'per_page': '$maxRepos',
    },
  );

  Uri contentsUri(String fullName, {String ref = ''}) {
    final u = Uri.parse('$host/repos/$fullName/contents/');
    return ref.isEmpty ? u : u.replace(queryParameters: {'ref': ref});
  }

  /// GitHub 的 API 要求带 `Accept`，否则部分端点回旧格式（contents 没变，
  /// search 的字段名变过）。统一显式声明 v3 JSON。
  static const _headers = <String, String>{
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'moyue-reader',
  };

  Future<List<LitHit>> search(String query) async {
    final q = query.trim();
    if (q.isEmpty) return const <LitHit>[];

    final res = await LitNet.get(searchUri(q), headers: _headers);
    if (res.status == 403 || res.status == 429) {
      throw LitNetException('GitHub 接口限流（未登录每分钟 10 次），稍后再试');
    }
    if (!res.ok) throw LitNetException('GitHub 检索失败：HTTP ${res.status}');

    final repos = parseRepos(res.text);
    if (repos.isEmpty) return const <LitHit>[];

    // 并发展开目录：每家的 contents 互不依赖，串行会把 4 次 RTT 叠起来。
    final nested = await Future.wait(repos.map((r) => _expand(r)));
    return <LitHit>[for (final list in nested) ...list];
  }

  /// 解析仓库搜索响应里我们真正要的五个字段。
  static List<GithubRepo> parseRepos(String body) {
    final out = <GithubRepo>[];
    try {
      final map = jsonDecode(body);
      final items = (map is Map ? map['items'] : null);
      if (items is! List) return out;
      for (final it in items) {
        if (it is! Map) continue;
        final full = it['full_name']?.toString() ?? '';
        if (!full.contains('/')) continue;
        out.add(
          GithubRepo(
            fullName: full,
            branch: it['default_branch']?.toString() ?? 'main',
            desc: it['description']?.toString() ?? '',
            stars: (it['stargazers_count'] as num?)?.toInt() ?? 0,
            html: it['html_url']?.toString() ?? 'https://github.com/$full',
          ),
        );
      }
    } catch (_) {
      // 返回体不是 JSON（限流页 / 网关错误页）时按「没有结果」处理，
      // 不抛 —— 这一源空手而归不该让整轮检索报错。
    }
    return out;
  }

  /// 拉仓库根目录，挑出书文件，每个文件一条 [LitHit]。
  Future<List<LitHit>> _expand(GithubRepo repo) async {
    try {
      final res = await LitNet.get(
        contentsUri(repo.fullName, ref: repo.branch),
        headers: _headers,
      );
      if (!res.ok) return const <LitHit>[];
      return parseContents(res.text, repo);
    } catch (_) {
      // 单个仓库目录拉不到（私有 / 空仓库 / 限流）就跳过它，
      // 不影响同一轮里已经展开成功的其它仓库。
      return const <LitHit>[];
    }
  }

  /// 解析仓库根目录清单，挑出书文件逐条转成 [LitHit]。
  ///
  /// 抽成静态纯函数是为了可测：真实检索要打 GitHub 接口（还带限流），
  /// 单测不该依赖网络。给它一段 contents JSON 就能断言「哪些算书、
  /// 哪些被跳过、直链拼得对不对」。
  static List<LitHit> parseContents(String body, GithubRepo repo) {
    final out = <LitHit>[];
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } catch (_) {
      return out;
    }
    if (decoded is! List) return out;
    for (final it in decoded) {
      if (it is! Map) continue;
      // 只要文件，不要子目录：子目录里确实是书，但那要再递归一次请求，
      // 4 个仓库 × N 层会把核心限额烧穿。
      if (it['type']?.toString() != 'file') continue;
      final name = it['name']?.toString() ?? '';
      final ext = _extOf(name);
      if (!bookExts.contains(ext)) continue;
      final path = it['path']?.toString() ?? name;
      final size = (it['size'] as num?)?.toInt() ?? 0;
      out.add(
        LitHit(
          source: GithubSource.id,
          // id 用「仓库全名 + 路径」：同一本书可能出现在多个仓库，
          // 也可能是同仓库里的不同版本，两者都该各占一条。
          id: '${repo.fullName}:$path',
          title: titleOf(name),
          author: repo.fullName.split('/').first,
          summary: repo.desc,
          ext: ext,
          size: _fmtSize(size),
          detailUrl: '${repo.html}/blob/${repo.branch}/$path',
          // raw 链接免票据直下；`main` 与 `master` 的分支差异由
          // `default_branch` 兜住（上面已经带上了）。
          directUrl:
              'https://raw.githubusercontent.com/${repo.fullName}/'
              '${repo.branch}/$path',
        ),
      );
    }
    return out;
  }

  static String _extOf(String name) {
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return '';
    return name.substring(dot + 1).toLowerCase();
  }

  /// 文件名 → 书名：去掉扩展名，下划线与连字符换成空格。
  ///
  /// `SICP_2nd_Edition.pdf` → `SICP 2nd Edition`。不做过度的
  /// 「驼峰拆分」之类的猜测 —— 拆错比不拆更难看。
  static final RegExp _kSepRe = RegExp(r'[_-]+');
  static final RegExp _kWsRe = RegExp(r'\s+');

  static String titleOf(String name) {
    final base = name.contains('.')
        ? name.substring(0, name.lastIndexOf('.'))
        : name;
    return base.replaceAll(_kSepRe, ' ').replaceAll(_kWsRe, ' ').trim();
  }

  static String _fmtSize(int bytes) {
    if (bytes <= 0) return '';
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  /// 固定直链：`directUrl` 已经在搜索结果里给全，这里只做兜底。
  Uri downloadUri(LitHit hit) => Uri.parse(hit.directUrl ?? hit.detailUrl);
}

/// 仓库搜索结果里我们用到的那几个字段（见 [GithubSource.parseRepos]）。
class GithubRepo {
  const GithubRepo({
    required this.fullName,
    required this.branch,
    required this.desc,
    required this.stars,
    required this.html,
  });

  final String fullName;
  final String branch;
  final String desc;
  final int stars;
  final String html;
}
