/// 成人源分级门禁（纯逻辑，无 UI 依赖）。
///
/// 书源库（assets/sources*.json）里混着大量 18+ 站点（十八书屋、PO18、
/// 海棠、御宅屋、禁漫大王、第一版主、肉文/腐文类……）。这些源默认不该出现在
/// 搜索 / 探索 / 普通列表里，只有用户在书源管理页明确通过风险告知、输入确认语
/// 打开「🔞」开关之后才放行。
///
/// 分类器只依据 [BookSource] 自带的领域特征（名称 / 分组 / 备注 / 域名），
/// 不联网、不猜内容：
/// - 强符号「🔞」直接判成人；
/// - 成人站专有名称、拼音域名；
/// - 分组里的成人书源包标记（🔞、18-小说、刘备、绅士）。
///
/// 设计取向：宁可漏判少数没有特征的源，也不要误伤正规平台
/// （番茄 / 七猫 / 人人书库 / 起点 / 晋江 / 刺猬猫 等）。
library;

import 'models.dart';

/// 开启 🔞 门禁时用户必须手动输入的确认语。
const String kAdultGateConfirmPhrase = '我已知悉风险并确认已满18周岁';

/// 风险告知正文（弹窗里原样展示）。
const String kAdultGateNotice = '''本软件仅提供公开书源的聚合与筛选，所有内容均来自第三方网站，软件未对内容进行审核，也未存储任何资源。
成人内容仅限年满 18 周岁的用户访问，请自觉遵守所在地法律法规。
第三方站点可能存在诈骗、盗版内容、恶意广告、诱导下载或隐私风险，请勿轻信页面内的广告、联系方式与付费诱导。
因访问或使用成人源产生的一切损失与后果，由用户自行承担，软件作者不承担责任。
你可以随时在书源管理页关闭此开关；关闭后成人源不会出现在搜索、探索和普通列表中。''';

/// 文本字段（名称 / 分组 / 备注）里的成人源特征。
final RegExp _adultTextRe = RegExp(
  r'🔞'
  // PO18 / POPO 系
  r'|po18|po-18|popo完本|popo\.city'
  // 海棠系
  r'|haitang|海棠'
  // 御宅屋 / 御书屋系
  r'|御宅屋|御书屋|御宅文|御宅|yuzhai|yushuwu'
  // 第一版主系
  r'|第一版主|版主网|diyibanzhu|banzhu|xdybz|12bz|111bz'
  // 禁漫 / JM
  r'|禁漫|jmcomic|18comic|jmdw'
  // 肉文系
  r'|肉文|肉肉屋|肉书屋|肉屋|肉书|肉宅|肉色|肉np|肉肉|rouwen|rourou|roushu|rouzhai|rousewu'
  // 腐文 / 耽美 / BL
  r'|腐文|腐小说|腐书|耽美|bl小说|bl书|bl文学|blxs|blshuge|mblxs|danmei|fuwenge|fuwenh|fushubook|fuxiaoshu'
  // 涩涩 / 色情 / 色欲
  r'|涩涩|seseclub|色情|seqing|色欲|色书屋|seshuwu|seyuwen|色窝|sesebooks|脸红心跳'
  // 2026-12 实站复核补漏：仿禁漫 / 夜书院 / PO文阁等
  r'|禁嫚|060209|夜书文苑|夜书院|yeshuyuan|夜伴书屋|ybsww|露露书屋|lulushuwu|啦啦书屋|lalashuwu'
  r'|欲望社|yuwangshe|新欲望社|男友书屋|nanyou15|基友书屋|gaysay|情人游戏|qingrenyouxi|po文阁|挥笔书屋|hbpas'
  // 十八书屋 / 18+ 标记
  r'|十八书屋|shibashuwu|18笔趣阁|笔趣阁18|bqg18|小说网18|18禁|r18|成人小说|成人网|成人',
  caseSensitive: false,
);

/// 只对分组名生效的成人书源包标记（避免在书名/备注里误伤普通词）。
final RegExp _adultGroupRe = RegExp(
  r'刘备|绅士|(?:^|[^0-9])18\s*[·\-+]\s*(?:小说|书源|文学|漫画|书屋|言情)',
  caseSensitive: false,
);

/// 域名（host）里的成人站专有标识。
final RegExp _adultHostRe = RegExp(
  r'po18|haitang|yuzhai|yushuwu|banzhu|xdybz|12bz|111bz|jmdw|18comic|jmcomic'
  r'|rouwen|rourou|roushu|rouzhai|rousewu|fuwenge|fuwenh|seqing|seshuyuan|sesebooks'
  r'|seshuwu|seyuwen|shibashuwu|popo\.city|ibbxs|xyuzhai|eyushuwu|zajiaoshu|mpo18|zpo18'
  r'|yeshuyuan|ybsww|ybswa|lulushuwu|lalashuwu|060209|yuwangshe|qingrenyouxi|gaysay|nanyou15|hbpas',
  caseSensitive: false,
);

String _hostOf(String url) {
  final u = Uri.tryParse(url.trim());
  final h = u?.host ?? '';
  return h.isNotEmpty ? h : url;
}

/// 按字段判定是否成人源。[comment] 里常出现的同站域名/别名也会参与判断。
bool isAdultSourceFields({
  required String name,
  required String group,
  String comment = '',
  String url = '',
}) {
  final text = '$name\n$group\n$comment';
  if (_adultTextRe.hasMatch(text)) return true;
  if (_adultGroupRe.hasMatch(group)) return true;
  if (_adultHostRe.hasMatch(_hostOf(url))) return true;
  return false;
}

/// 分类器主入口：该 [BookSource] 是否属于成人源。
bool classifyAdultSource(BookSource source) => isAdultSourceFields(
  name: source.name,
  group: source.group,
  comment: source.comment,
  url: source.url,
);

/// 语法糖：[source].isAdult。
extension BookSourceAdultGate on BookSource {
  bool get isAdult => classifyAdultSource(this);
}