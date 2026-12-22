/// 正文清洗规则：用户自定义的「正则 → 替换」。
///
/// 【为什么单独一个文件】这条规则要同时被三处用：正文抽取（抓页面）、书源
/// 片段清洗、设置页的编辑器。放在 `assistant/search` 里会让 data 层反向依赖
/// 搜索实现，索性提到 core。
library;

/// 一条规则：把命中的文字换成别的（默认换成空，等于删掉）。
///
/// 【为什么要有】内置的剃广告规则是猜出来的（短行 + 站名词），覆盖不到每个
/// 站的花样：有的站在段落中间插 `【本站域名 xxx.com】`、有的把整段重复两遍、
/// 有的给每段加 `（第N更）` 尾巴。这些花样换一个站就变一次，写死在内置规则里
/// 永远追不上。
///
/// 交给用户自己写一条正则，一次配好整本都干净。规则跑在**行**上（正文已按段
/// 切好），所以 `^...$` 是行内锚点，跨行的内容匹配不到。
class CleanRule {
  const CleanRule({
    required this.pattern,
    this.replacement = '',
    this.enabled = true,
  });

  /// 正则源码。写错了不崩 —— 见 [applyUserCleanRules]。
  final String pattern;

  /// 替换成什么。默认空串 = 直接删掉命中的部分。
  final String replacement;

  final bool enabled;

  CleanRule copyWith({String? pattern, String? replacement, bool? enabled}) =>
      CleanRule(
        pattern: pattern ?? this.pattern,
        replacement: replacement ?? this.replacement,
        enabled: enabled ?? this.enabled,
      );

  Map<String, dynamic> toJson() => {
    'pattern': pattern,
    'replacement': replacement,
    'enabled': enabled,
  };

  factory CleanRule.fromJson(Map<String, dynamic> j) => CleanRule(
    pattern: j['pattern']?.toString() ?? '',
    replacement: j['replacement']?.toString() ?? '',
    enabled: j['enabled'] as bool? ?? true,
  );
}

/// 全局生效的规则表。启动时由 AppState 灌进来。
///
/// 【为什么用全局表而不是参数】正文抽取有两条路（`extractArticle` 抓页面、
/// `cleanBodyLines` 洗书源片段），下游还有十几个调用点。挨个加参数要改一大片，
/// 漏一处就是「有的书干净、有的书不干净」。这里一张表，一个入口覆盖全部。
List<CleanRule> userCleanRules = const [];

/// 换一套规则（加载配置 / 用户编辑后调用）。顺带清编译缓存。
void setUserCleanRules(List<CleanRule> rules) {
  userCleanRules = List<CleanRule>.unmodifiable(rules);
  _ruleCache.clear();
}

/// 编译后的正则缓存。
///
/// **必须缓存**：800 章的书要过几十万行，每条规则每行都重新编译一次 RegExp
/// 会慢到不可用（`RegExp` 编译远比匹配贵）。
final Map<String, RegExp?> _ruleCache = {};

/// 把用户规则跑在一行上。
///
/// 【写错的正则怎么办】静默跳过这一条。规则是手写的，一个括号没闭合就让整本
/// 书抓不下来，代价远大于「这条规则没生效」。编辑器在保存时单独校验并提示，
/// 运行时不抛异常。
String applyUserCleanRules(String line) {
  if (userCleanRules.isEmpty || line.isEmpty) return line;
  var out = line;
  for (final r in userCleanRules) {
    if (!r.enabled || r.pattern.isEmpty) continue;
    final re = _ruleCache.putIfAbsent(r.pattern, () {
      try {
        return RegExp(r.pattern);
      } catch (_) {
        return null;
      }
    });
    if (re == null) continue;
    out = out.replaceAll(re, r.replacement);
  }
  return out;
}

/// 校验一条正则能不能编译。编辑器用它给红字提示，不把异常甩给用户。
String? cleanRuleError(String pattern) {
  if (pattern.isEmpty) return '正则不能为空';
  try {
    RegExp(pattern);
    return null;
  } catch (e) {
    return '正则写错了：$e';
  }
}
