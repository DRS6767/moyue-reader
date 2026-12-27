/// 统一书城的源目录：把官方书城、第三方文库、漫画图源和全部启用书源
/// 收拢成一份可切换的清单，供 [BookstorePage] 的书源选择器使用。
///
/// 这里的目录只负责「列出什么、显示什么状态」，不负责页面渲染；
/// 数据源与「找书」页保持一致：[SourceRepo.enabledOf] + [MangaRepository.visibleSources]。
library;

import '../data/fanqie_client.dart';
import '../data/models.dart';
import '../data/qimao_client.dart';
import '../manga/manga_rating.dart';
import '../manga/manga_source.dart';
import '../wenku/wenku_platforms.dart';

/// 书城选项的跳转类型。
enum BookstoreEntryKind { officialStore, wenkuPlatform, mangaSource, bookSource }

/// 各平台登录态快照（由书城页异步读取，目录构建保持纯函数，便于测试）。
class BookstoreAuthState {
  final bool fanqieLoggedIn;
  final bool wenkuLoggedIn;
  final bool renrenLoggedIn;
  final bool sfLoggedIn;
  final bool cwmLoggedIn;

  const BookstoreAuthState({
    this.fanqieLoggedIn = false,
    this.wenkuLoggedIn = false,
    this.renrenLoggedIn = false,
    this.sfLoggedIn = false,
    this.cwmLoggedIn = false,
  });
}

/// 书城选择器里的一项。
class BookstoreSourceEntry {
  final String id;
  final String name;
  final String group;
  final String subtitle;

  /// 可直接展示的登录 / 可用状态，例如「已登录」「未登录 · 可匿名使用」「需登录」。
  final String status;
  final bool loggedIn;
  final bool available;
  final BookstoreEntryKind kind;
  final WenkuPlatform? wenkuPlatform;
  final String? mangaSourceId;
  final String? sourceUrl;
  final MediaKind sourceMediaKind;

  const BookstoreSourceEntry({
    required this.id,
    required this.name,
    required this.group,
    this.subtitle = '',
    required this.status,
    required this.loggedIn,
    this.available = true,
    required this.kind,
    this.wenkuPlatform,
    this.mangaSourceId,
    this.sourceUrl,
    this.sourceMediaKind = MediaKind.novel,
  });

  /// 弹层条目副标题：「状态 · 域名/说明」。
  String get pickerSubtitle =>
      <String>[status, subtitle].where((s) => s.isNotEmpty).join(' · ');
}

const Set<String> _kPlatformGoSites = <String>{
  'renren',
  'sfacg',
  'ciweimao',
  'wenku8',
};

/// 官方书城三个入口：番茄 / 七猫 / 人人。番茄永远在第一位，
/// 登录态直接显示在选项上（未登录也可匿名浏览）。
List<BookstoreSourceEntry> buildOfficialStoreEntries(BookstoreAuthState auth) {
  return <BookstoreSourceEntry>[
    BookstoreSourceEntry(
      id: 'store:fanqie',
      name: '番茄',
      group: '官方书城',
      subtitle: 'fanqienovel.com',
      status: auth.fanqieLoggedIn ? '已登录' : '未登录 · 可匿名使用',
      loggedIn: auth.fanqieLoggedIn,
      kind: BookstoreEntryKind.officialStore,
    ),
    const BookstoreSourceEntry(
      id: 'store:qimao',
      name: '七猫',
      group: '官方书城',
      subtitle: 'qimao.com',
      status: '可用 · 无需登录',
      loggedIn: false,
      kind: BookstoreEntryKind.officialStore,
    ),
    BookstoreSourceEntry(
      id: 'store:renren',
      name: '人人',
      group: '官方书城',
      subtitle: '人人书城',
      status: auth.renrenLoggedIn ? '已登录' : '未登录 · 可匿名使用',
      loggedIn: auth.renrenLoggedIn,
      kind: BookstoreEntryKind.officialStore,
    ),
  ];
}

/// 第三方文库四个平台（轻小说文库 / 人人书库 / SF 菠萝包 / 刺猬猫）。
List<BookstoreSourceEntry> buildWenkuPlatformEntries(BookstoreAuthState auth) {
  return <BookstoreSourceEntry>[
    for (final p in WenkuPlatform.values) _wenkuEntry(p, auth),
  ];
}

BookstoreSourceEntry _wenkuEntry(WenkuPlatform p, BookstoreAuthState auth) {
  final loggedIn = switch (p) {
    WenkuPlatform.wenku => auth.wenkuLoggedIn,
    WenkuPlatform.renren => auth.renrenLoggedIn,
    WenkuPlatform.sf => auth.sfLoggedIn,
    WenkuPlatform.cwm => auth.cwmLoggedIn,
  };
  final subtitle = switch (p) {
    WenkuPlatform.wenku => 'wenku8.com',
    WenkuPlatform.renren => '人人书城接口',
    WenkuPlatform.sf => 'sfacg.com',
    WenkuPlatform.cwm => 'ciweimao.com',
  };
  return BookstoreSourceEntry(
    id: 'wenku:${p.key}',
    name: p.label,
    group: '第三方文库',
    subtitle: subtitle,
    status: loggedIn ? '已登录' : '未登录 · 需登录',
    loggedIn: loggedIn,
    kind: BookstoreEntryKind.wenkuPlatform,
    wenkuPlatform: p,
  );
}

/// 合并官方书城、文库平台、漫画图源、听书源和全部启用的网络书源。
///
/// 官方/文库平台条目由调用方传入（保留顺序与登录态）；书源侧与找书页一致，
/// 只取已启用且可搜索的源，并把已经由专用页面承载的番茄/七猫/人人/SF/刺猬猫/
/// 轻小说文库书源去重，避免同一个平台出现两次。
List<BookstoreSourceEntry> buildBookstoreCatalog({
  required List<BookstoreSourceEntry> platforms,
  required Iterable<BookSource> novelSources,
  required Iterable<BookSource> audioSources,
  required Iterable<MangaSource> mangaSources,
  bool adultUnlocked = false,
}) {
  final out = <BookstoreSourceEntry>[];
  final seen = <String>{};
  for (final p in platforms) {
    if (seen.add(p.id)) out.add(p);
  }

  for (final m in mangaSources) {
    if (!m.canSearch) continue;
    final adult = m.ageRating == MangaAgeRating.adult;
    if (adult && !adultUnlocked) continue;
    final id = 'manga:${m.id}';
    if (!seen.add(id)) continue;
    out.add(
      BookstoreSourceEntry(
        id: id,
        name: m.name,
        group: '漫画图源',
        subtitle: _hostOf(m.baseUrl),
        status: adult ? '可用 · 已解锁' : '可用',
        loggedIn: false,
        kind: BookstoreEntryKind.mangaSource,
        mangaSourceId: m.id,
      ),
    );
  }

  for (final s in audioSources) {
    final id = 'source:${s.url}';
    if (!seen.add(id)) continue;
    out.add(_ruleEntry(s, group: '听书源'));
  }

  for (final s in novelSources) {
    if (_coveredByDedicatedPlatform(s)) continue;
    final id = 'source:${s.url}';
    if (!seen.add(id)) continue;
    out.add(
      _ruleEntry(s, group: s.group.trim().isEmpty ? '网络书源' : s.group.trim()),
    );
  }

  return out;
}

bool _coveredByDedicatedPlatform(BookSource s) {
  final url = s.url.trim();
  if (url == kFanqieSourceUrl || url == kQimaoSourceUrl) return true;
  return _kPlatformGoSites.contains(s.goSite.trim());
}

BookstoreSourceEntry _ruleEntry(BookSource s, {required String group}) {
  final status = s.needsLogin
      ? '需登录'
      : (s.optionalLogin ? '可用 · 可登录' : '可用');
  final note = <String>[
    _hostOf(s.url),
    if (s.needsLogin) '需站内登录',
  ].where((e) => e.isNotEmpty).join(' · ');
  return BookstoreSourceEntry(
    id: 'source:${s.url}',
    name: s.name.trim().isEmpty ? _hostOf(s.url) : s.name.trim(),
    group: group,
    subtitle: note,
    status: status,
    loggedIn: !s.needsLogin,
    kind: BookstoreEntryKind.bookSource,
    sourceUrl: s.url,
    sourceMediaKind: s.type,
  );
}

String _hostOf(String url) {
  final raw = url.trim();
  if (raw.isEmpty) return '';
  final i = raw.indexOf('://');
  final rest = i >= 0 ? raw.substring(i + 3) : raw;
  final slash = rest.indexOf('/');
  final host = slash >= 0 ? rest.substring(0, slash) : rest;
  return host.isEmpty ? raw : host;
}