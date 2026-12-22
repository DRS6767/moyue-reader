import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/lit/github_source.dart';
import 'package:moyue_reader/lit/lit_repo.dart';

/// GitHub 书源（v1.26.40）。
///
/// 这一源和别家不一样：检索是「仓库搜索 + 目录展开」两次请求，且带限流。
/// 单测不起网络，只钉四件事：
///   1. 请求地址拼装（搜索词编码、contents 带 ref）；
///   2. 仓库响应解析（字段缺失 / 非 JSON 时退化成空，不抛）；
///   3. 目录响应解析（哪些扩展名算书、README 这类不算、直链拼对）；
///   4. 已接入 `LitRepo.allSources`（否则界面上永远搜不到它）。
void main() {
  group('请求地址', () {
    test('搜索：query 正确编码，带 stars 排序与 per_page', () {
      final u = GithubSource().searchUri('三体 全集');
      expect(u.path, '/search/repositories');
      expect(u.queryParameters['q'], '三体 全集');
      expect(u.queryParameters['sort'], 'stars');
      expect(u.queryParameters['per_page'], '${GithubSource.maxRepos}');
      // 中文必须被百分号编码，否则 GitHub 会当成空查询
      expect(u.toString(), contains('%E4%B8%89%E4%BD%93'));
    });

    test('目录：带 ref 时挂到 query 上，不带时不追加问号', () {
      final g = GithubSource();
      final plain = g.contentsUri('foo/bar');
      expect(plain.toString(), 'https://api.github.com/repos/foo/bar/contents/');
      final pinned = g.contentsUri('foo/bar', ref: 'master');
      expect(pinned.queryParameters['ref'], 'master');
    });
  });

  group('仓库响应解析', () {
    test('正常响应：取出 full_name / branch / 星数', () {
      final repos = GithubSource.parseRepos('''
      {"items":[
        {"full_name":"EbookFoundation/free-programming-books",
         "default_branch":"main","description":"books list",
         "stargazers_count":320000,"html_url":"https://github.com/x/y"},
        {"full_name":"no-slash","default_branch":"main"}
      ]}''');
      // 第二条 full_name 没有 owner/repo 结构，必须被丢掉
      expect(repos.length, 1);
      expect(repos.first.fullName, 'EbookFoundation/free-programming-books');
      expect(repos.first.branch, 'main');
      expect(repos.first.stars, 320000);
    });

    test('不是 JSON / 缺 items：返回空而不是抛异常', () {
      expect(GithubSource.parseRepos('<html>rate limited</html>'), isEmpty);
      expect(GithubSource.parseRepos('{}'), isEmpty);
      expect(GithubSource.parseRepos('{"items":"oops"}'), isEmpty);
    });

    test('default_branch 缺失时兜底成 main', () {
      final repos = GithubSource.parseRepos(
        '{"items":[{"full_name":"a/b"}]}',
      );
      expect(repos.single.branch, 'main');
    });
  });

  group('目录响应解析（哪些算书）', () {
    const repo = GithubRepo(
      fullName: 'someone/some-book',
      branch: 'master',
      desc: '一本自托管书稿',
      stars: 12,
      html: 'https://github.com/someone/some-book',
    );

    test('只收书文件：README.md 与子目录都不算', () {
      final hits = GithubSource.parseContents('''
      [
        {"type":"file","name":"README.md","path":"README.md","size":900},
        {"type":"dir","name":"chapters","path":"chapters"},
        {"type":"file","name":"SICP_2nd_Edition.pdf",
         "path":"SICP_2nd_Edition.pdf","size":10485760},
        {"type":"file","name":"notes.epub","path":"notes.epub","size":2048}
      ]''', repo);
      expect(hits.map((h) => h.ext), ['pdf', 'epub']);
      // 书名从文件名还原：下划线换空格、去掉扩展名
      expect(hits.first.title, 'SICP 2nd Edition');
    });

    test('直链走 raw + default_branch，详情页走 blob', () {
      final hit = GithubSource.parseContents('''
      [{"type":"file","name":"book.pdf","path":"dist/book.pdf","size":1048576}]''', repo).single;
      expect(
        hit.directUrl,
        'https://raw.githubusercontent.com/someone/some-book/master/dist/book.pdf',
      );
      expect(
        hit.detailUrl,
        'https://github.com/someone/some-book/blob/master/dist/book.pdf',
      );
      expect(hit.size, '1.0 MB');
      expect(hit.author, 'someone');
      expect(hit.summary, '一本自托管书稿');
    });

    test('目录为空 / 不是 JSON：返回空列表', () {
      expect(GithubSource.parseContents('[]', repo), isEmpty);
      expect(GithubSource.parseContents('{"message":"Not Found"}', repo), isEmpty);
    });
  });

  group('接入 LitRepo', () {
    test('allSources 里有 github，且排在最后（不挤占经典书目）', () {
      expect(LitRepo.allSources, contains(GithubSource.id));
      expect(LitRepo.allSources.last, GithubSource.id);
    });

    test('nameOf 能给出中文名（错误提示要用）', () {
      expect(LitRepo.nameOf(GithubSource.id), GithubSource.name);
    });

    test('sourcesFor 会把 github 算进「这一轮要跑谁」', () {
      expect(LitRepo.sourcesFor('任意书名'), contains(GithubSource.id));
      // 只指定单源时也只跑那一个
      final only = LitRepo.sourcesFor('x', only: {'github'});
      expect(only, ['github']);
    });
  });
}
