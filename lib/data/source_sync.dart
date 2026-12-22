/// 书源订阅：让内置规则跟着上游仓库走，不用等应用发版。
///
/// 【为什么需要】
/// 站点改版是常态：搜索框换 class、目录页改路由、正文容器从 `div` 换到
/// `article`。内置在 `assets/sources.json` 里的规则一旦写死，只能等下一个
/// APK 才能修好；而 Legado 社区的书源仓库天天在改。
///
/// 【怎么保证不把用户的东西搞坏】
/// 更新只动**内置源**，且只动规则字段：
///   * 用户自己导入的源（不在 [builtinUrls] 里）一个字节都不碰；
///   * 用户对内置源的开关（启用 / 关闭）保留，更新不把它重新拉起来；
///   * 上游删掉的源不删本地，只把 [BookSource.retiredAt] 填上，变成
///     「上游已移除」状态 —— 用户书架里的书还靠它才能取正文；
///   * 整包失败（网络断、HTML 错误页、JSON 被劫持）一律不回滚不半更，
///     要么整份换、要么整份不动。
///
/// 【为什么不用「版本号」判断要不要更新】
/// 上游是普通静态 JSON，没有版本字段。只能比内容指纹：把规则四段
/// （search / bookInfo / toc / content）+ 搜索地址拼起来算 sha256，
/// 与上次落盘的值不同才认为「规则变了」。这样上游只改注释或改名不会
/// 触发无意义的整包重写。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'models.dart';

/// 一条订阅：上游地址 + 它是谁。
class SourceSubscription {
  const SourceSubscription({
    required this.name,
    required this.url,
    this.enabled = true,
    this.kind = '小说',
  });

  final String name;
  final String url;
  final bool enabled;
  final String kind;

  SourceSubscription copyWith({bool? enabled}) => SourceSubscription(
    name: name,
    url: url,
    enabled: enabled ?? this.enabled,
    kind: kind,
  );

  Map<String, dynamic> toJson() => {
    'name': name,
    'url': url,
    'enabled': enabled,
    'kind': kind,
  };

  factory SourceSubscription.fromJson(Map<String, dynamic> j) =>
      SourceSubscription(
        name: j['name'] as String? ?? '',
        url: j['url'] as String? ?? '',
        enabled: j['enabled'] as bool? ?? true,
        kind: j['kind'] as String? ?? '小说',
      );
}

/// 订阅包里实测通过「搜索 → 目录 → 正文」的稳定源。
///
/// 只放真正跑通过的地址；订阅更新新增这些源时默认开启，老用户升级后
/// 由 [SourceRepo] 按版本补开一次，之后尊重用户手动关闭。
const Map<String, Set<String>>
kHealthySubscriptionSources = <String, Set<String>>{
  'https://fastly.jsdelivr.net/gh/782613400/mtv-book-sources@main/books.json':
      <String>{
        'http://www.biqun.cc',
        'http://www.gashuw.net',
        'http://www.biquw.info',
        'http://www.xuanyge.net/',
        'https://www.biquluo.la',
        'http://www.xianqihaotianmi.org',
        'http://www.dingdiange.org/',
        'http://www.idingdiange.com/',
      },
  'https://fastly.jsdelivr.net/gh/123zmqMQ/legado-mini-source-dist@main/active.json':
      <String>{'http://m.6lk.la', 'http://m.95shubao.cc'},
};

/// 已从默认清单移除、且整包 0 条可用的订阅仓库。
///
/// 老用户 source_subs.json 里还存着这些订阅，启动时按这个集合清掉。
const Set<String> kDeadSubscriptionUrls = <String>{
  'https://fastly.jsdelivr.net/gh/jiwangyihao/source-j-legado@main/wenku.json',
  'https://fastly.jsdelivr.net/gh/jiwangyihao/source-j-legado@main/esjzone.json',
  'https://fastly.jsdelivr.net/gh/jiwangyihao/source-j-legado@main/bilinovel.json',
  'https://fastly.jsdelivr.net/gh/jiwangyihao/source-j-legado@main/masiro.json',
  'https://fastly.jsdelivr.net/gh/jiwangyihao/source-j-legado@main/lk-lightnovel-us.json',
  'https://fastly.jsdelivr.net/gh/jiwangyihao/source-j-legado@main/zaimanhua.json',
  'https://fastly.jsdelivr.net/gh/XIU2/Yuedu@master/shuyuan',
  'https://legado.aoaostar.com/sources/e3e5d620.json',
  'https://fastly.jsdelivr.net/gh/Venus521/book-comic-sources@main/sources.json',
};

/// 内置订阅清单。
///
/// 只保留实测能出书的仓库；整包 0 条可用的轻小说单源、XIU2、
/// shidahuilang、墨记已经从默认清单移除，避免一导入就灌进死源。
const List<SourceSubscription> kDefaultSubscriptions = <SourceSubscription>[
  // ---- GitHub / 社区仓库：小说书源 ----
  SourceSubscription(
    name: '破冰书源（128 条）',
    url: 'https://legado.aoaostar.com/sources/4dc410d1.json',
    kind: '小说',
  ),
  // 超大仓库默认关闭：包体/同步时间都很大，留给用户按需打开。
  SourceSubscription(
    name: '三舞313 书源（1554 条）',
    url: 'https://legado.aoaostar.com/sources/2a1f129b.json',
    kind: '小说',
    enabled: false,
  ),
  SourceSubscription(
    name: '全量书源（3907 条 / 20MB）',
    url: 'https://legado.aoaostar.com/sources/b778fe6b.json',
    kind: '小说',
    enabled: false,
  ),
  // ---- 2026-11 新增的精选仓库：都实测过 JSON 结构，按小包默认开启，
  // 大包/混合包留给用户按需打开。GitHub 直连不稳，统一走 jsDelivr。----
  SourceSubscription(
    name: 'MTV 精选 48 源（GitHub）',
    url: 'https://fastly.jsdelivr.net/gh/782613400/mtv-book-sources@main/books.json',
    kind: '小说',
  ),
  SourceSubscription(
    name: 'MiniSync 活跃 40 源（GitHub）',
    url: 'https://fastly.jsdelivr.net/gh/123zmqMQ/legado-mini-source-dist@main/active.json',
    kind: '小说',
  ),
];

// 订阅包常省略客户端专用的 UA 和目录检索标记。比较与落地采用同一份有效值。
String _userAgent(BookSource src, BookSource? old) =>
    src.userAgent.isEmpty ? old?.userAgent ?? '' : src.userAgent;

bool _catalogSearch(BookSource src, BookSource? old) =>
    src.catalogSearch ||
    (old?.catalogSearch == true && old?.searchUrl == src.searchUrl);

/// 规则指纹：只算会影响抓取结果的部分。
///
/// 刻意**不算** `bookSourceName` / 分组 / 注释 —— 上游给源改个名、
/// 挪个分组是常事，那不该让用户看到「规则已更新」。
String sourceFingerprint(BookSource s, {BookSource? previous}) {
  String join(Map<String, String> m) {
    final keys = m.keys.toList()..sort();
    return keys.map((k) => '$k=${m[k]}').join('\u0001');
  }

  final payload = <String>[
    s.url,
    s.searchUrl,
    join(s.ruleSearch),
    join(s.ruleBookInfo),
    join(s.ruleToc),
    join(s.ruleContent),
    s.cleanTxt,
    s.cleanTag,
    s.paragraphTag,
    s.paragraphTagClosed ? '1' : '0',
    s.jsLib,
    s.tocUrl,
    s.tocIdPattern,
    _userAgent(s, previous),
    _catalogSearch(s, previous) ? '1' : '0',
  ].join('\u0002');
  return sha256.convert(utf8.encode(payload)).toString();
}

/// 一次比对的结论。
class SourceUpdatePlan {
  const SourceUpdatePlan({
    required this.added,
    required this.updated,
    required this.retired,
    required this.unchanged,
  });

  /// 上游有、本地没有的源（新增）
  final List<BookSource> added;

  /// 上游规则指纹与本地不同（更新）
  final List<BookSource> updated;

  /// 上一次同步时有、这次上游没了（下线，不删本地）
  final List<String> retired;

  /// 规则没变
  final int unchanged;

  int get changed => added.length + updated.length + retired.length;
  bool get isEmpty => changed == 0;

  SourceUpdatePlan.empty()
    : added = const [],
      updated = const [],
      retired = const [],
      unchanged = 0;
}

/// 把上游条目与本地现状比对，产出更新计划。
///
/// [local] 是本地全量（含用户导入的），[previousUrls] 是上一次同步时
/// 上游给出的书源地址集合 —— 少了的那几个就是「下线」。
SourceUpdatePlan planSourceUpdate({
  required List<BookSource> upstream,
  required List<BookSource> local,
  required Set<String> previousUrls,
  Set<String>? builtinUrls,
  String? onlyHost,
}) {
  final localByUrl = <String, BookSource>{for (final s in local) s.url: s};
  final added = <BookSource>[];
  final updated = <BookSource>[];
  var unchanged = 0;

  for (final up in upstream) {
    if (up.url.isEmpty) continue;
    if (onlyHost != null && up.url != onlyHost) continue;
    final here = localByUrl[up.url];
    if (here == null) {
      added.add(up);
      continue;
    }
    // 用户自定义源与内置源同名同址时，以用户那份为准：他的可能已经
    // 按自己的站点镜像改过地址。只有内置源才接受上游覆盖。
    final isBuiltin = builtinUrls == null || builtinUrls.contains(up.url);
    if (!isBuiltin) {
      unchanged++;
      continue;
    }
    if (sourceFingerprint(here) == sourceFingerprint(up, previous: here)) {
      unchanged++;
    } else {
      updated.add(up);
    }
  }

  final stillHere = {for (final s in upstream) s.url};
  final retired =
      previousUrls
          .where((u) => !stillHere.contains(u))
          .where((u) => localByUrl.containsKey(u))
          .toList()
        ..sort();

  return SourceUpdatePlan(
    added: added,
    updated: updated,
    retired: retired,
    unchanged: unchanged,
  );
}

/// 把上游规则合并进本地，返回被改动的源。
///
/// 合并规则：
///   * 新增：整条加入，默认关闭；但 [defaultEnabledUrls] 里实测通过的源
///     首次导入就打开，省得用户在源商店里逐个找；
///   * 更新：只换规则字段，`enabled` / `needsLogin` 沿用本地，
///     用户手动关掉的源不会因为一次更新被重新打开；
///   * 不删除任何本地源。
List<BookSource> applySourceUpdate(
  List<BookSource> local, {
  required SourceUpdatePlan plan,
  Set<String> defaultEnabledUrls = const <String>{},
  Set<String> blockedUrls = const <String>{},
}) {
  final out = <BookSource>[...local];
  final index = <String, int>{
    for (var i = 0; i < out.length; i++) out[i].url: i,
  };

  for (final src in plan.added) {
    if (index.containsKey(src.url)) continue;
    if (blockedUrls.contains(src.url)) continue;
    index[src.url] = out.length;
    out.add(_mergeSource(src, enabled: defaultEnabledUrls.contains(src.url)));
  }

  for (final src in plan.updated) {
    final i = index[src.url];
    if (i == null) continue;
    final old = out[i];
    out[i] = _mergeSource(src, old: old, enabled: old.enabled);
  }
  return out;
}

// 订阅只提供规则，用户的开关、登录要求和手选镜像沿用本地状态。
BookSource _mergeSource(
  BookSource src, {
  BookSource? old,
  required bool enabled,
}) => BookSource(
  name: src.name,
  url: src.url,
  group: src.group.isEmpty ? old?.group ?? '' : src.group,
  comment: src.comment,
  enabled: enabled,
  type: src.type,
  searchUrl: src.searchUrl,
  ruleSearch: src.ruleSearch,
  ruleBookInfo: src.ruleBookInfo,
  ruleToc: src.ruleToc,
  ruleContent: src.ruleContent,
  cleanTxt: src.cleanTxt,
  cleanTag: src.cleanTag,
  paragraphTag: src.paragraphTag,
  paragraphTagClosed: src.paragraphTagClosed,
  jsLib: src.jsLib,
  tocUrl: src.tocUrl,
  tocIdPattern: src.tocIdPattern,
  catalogSearch: _catalogSearch(src, old),
  userAgent: _userAgent(src, old),
  needsLogin: (old?.needsLogin ?? false) || src.needsLogin,
  optionalLogin: src.optionalLogin,
  loginUrl: src.loginUrl,
  goSite: src.goSite.isEmpty ? old?.goSite ?? '' : src.goSite,
  mirrorUrls: src.mirrorUrls.isNotEmpty
      ? src.mirrorUrls
      : old?.mirrorUrls ?? const [],
  selectedMirror: old?.selectedMirror,
);
