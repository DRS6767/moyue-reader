/// 「文库书城」里的第三方文库平台定义与单平台搜索适配。
///
/// 每个平台只查自己的接口/站点，**不聚合**：
/// - 轻小说文库：走 [WenkuRepository] / `wenku8`；
/// - 人人书库：走 [RenrenApi.search] + [RenrenStore.bookOf]；
/// - SF 菠萝包、刺猬猫：复用 `GoSiteAdapters` 现有的网页搜索适配
///   （内置 `sfacg` / `ciweimao` 书源），拿不到内置适配时明确报错，不伪造结果。
library;

import '../data/go_site_adapters.dart';
import '../data/models.dart';
import '../data/renren_api.dart';
import '../data/renren_store.dart';
import '../data/search_compat.dart';

/// 文库书城支持的第三方登录平台。
enum WenkuPlatform { wenku, renren, sf, cwm }

extension WenkuPlatformInfo on WenkuPlatform {
  /// 稳定 key（也用于搜索历史 scope 与测试定位）。
  String get key => switch (this) {
    WenkuPlatform.wenku => 'wenku',
    WenkuPlatform.renren => 'renren',
    WenkuPlatform.sf => 'sf',
    WenkuPlatform.cwm => 'cwm',
  };

  /// 页面上的中文名。
  String get label => switch (this) {
    WenkuPlatform.wenku => '轻小说文库',
    WenkuPlatform.renren => '人人书库',
    WenkuPlatform.sf => 'SF 菠萝包',
    WenkuPlatform.cwm => '刺猬猫',
  };

  /// 跳统一「账号管理」时带过去的 focus。
  String get loginFocus => key;

  /// 搜索框提示。
  String get searchHint => switch (this) {
    WenkuPlatform.wenku => '书名 / 作者 / 书籍 ID，空格分隔多词',
    WenkuPlatform.renren => '作者 / 书名（人人书库至少 2 个字）',
    WenkuPlatform.sf => '书名 / 作者 / 标签（SF 菠萝包）',
    WenkuPlatform.cwm => '书名 / 作者 / 标签（刺猬猫）',
  };

  /// 未登录时的提示标题。
  String get loginRequiredTitle => switch (this) {
    WenkuPlatform.wenku => '文库要求登录后才能搜索',
    _ => '$label 需要登录后才能搜索',
  };

  /// 未登录时的补充说明。
  String get loginRequiredHint => switch (this) {
    WenkuPlatform.wenku => '先登录文库账号，再开始搜索。',
    _ => '先到「账号管理」登录 $label 账号，登录后回来即可搜索。',
  };

  /// 初始空态标题（已登录、尚未搜索）。
  String get idleTitle => switch (this) {
    WenkuPlatform.wenku => '输入书名或作者，从文库八万本里找',
    _ => '输入书名或作者，只在 $label 里搜索',
  };

  /// goSite 搜索适配 key；非 goSite 平台返回空串。
  String get goSite => switch (this) {
    WenkuPlatform.sf => 'sfacg',
    WenkuPlatform.cwm => 'ciweimao',
    _ => '',
  };

  /// 是否走 goSite 网页适配（搜索/详情/阅读复用现有链路）。
  bool get usesGoSite => goSite.isNotEmpty;
}

/// 单平台搜索失败（带可直接展示给用户的原因）。
class WenkuPlatformSearchException implements Exception {
  const WenkuPlatformSearchException(this.message);

  final String message;

  @override
  String toString() => message;
}

typedef RenrenSearchFn =
    Future<List<Map<String, dynamic>>> Function(
      String keyword, {
      int page,
      String type,
    });

typedef GoSiteSearchFn =
    Future<List<Book>> Function(BookSource src, String keyword);

/// 在书源池里找指定 goSite 的内置适配源。
BookSource? findGoSiteSource(String goSite, Iterable<BookSource> pool) {
  final key = goSite.trim();
  if (key.isEmpty) return null;
  for (final s in pool) {
    if (s.goSite == key) return s;
  }
  return null;
}

/// 只查人人书库（`/v1/search`），映射为现有 [Book] 结构并按书地址去重。
///
/// 接口规定 `q` 至少 2 个字，不足时直接给出明确提示，不发请求。
Future<List<Book>> searchRenrenPlatform(
  String keyword, {
  String type = 'all',
  RenrenSearchFn? search,
}) async {
  final kw = keyword.trim();
  if (kw.length < 2) {
    throw const WenkuPlatformSearchException('人人书库搜索至少需要 2 个字');
  }
  final fn = search ?? RenrenApi.instance.search;
  final list = await fn(kw, page: 1, type: type);
  final seen = <String>{};
  final out = <Book>[];
  for (final j in list) {
    final b = RenrenStore.bookOf(j);
    if (b.name.isEmpty || b.bookUrl.isEmpty) continue;
    if (seen.add(b.bookUrl)) out.add(b);
  }
  return prepareSearchBooks(out, kw);
}

/// 只查一个 goSite 适配站点（SF 菠萝包 / 刺猬猫），复用现有 [GoSiteAdapters.search]。
///
/// 书源池里找不到对应内置适配源时抛 [WenkuPlatformSearchException] 明确说明限制，
/// 不返回任何编造结果。
Future<List<Book>> searchGoSitePlatform({
  required String goSite,
  required String label,
  required String keyword,
  required Iterable<BookSource> sourcePool,
  GoSiteSearchFn? adapter,
}) async {
  final kw = keyword.trim();
  if (kw.isEmpty) return const <Book>[];
  final src = findGoSiteSource(goSite, sourcePool);
  if (src == null) {
    throw WenkuPlatformSearchException(
      '当前没有可用的 $label 搜索适配（内置书源未加载），无法在文库书城搜索该平台。',
    );
  }
  final fn = adapter ?? GoSiteAdapters.search;
  final raw = await fn(src, kw);
  final seen = <String>{};
  final out = <Book>[];
  for (final b in raw) {
    if (b.name.isEmpty || b.bookUrl.isEmpty) continue;
    if (seen.add(b.bookUrl)) out.add(b);
  }
  return prepareSearchBooks(out, kw);
}