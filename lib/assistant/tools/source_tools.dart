/// AI 助手 · 书源管理工具
///
/// 【v1.26.6】让 AI 直接在对话里管书源：
///  - `source_list`：列出书源（可只看已启用 / 按关键词过滤，含未启用的）；
///  - `source_toggle`：启用或关闭某个书源。
///
/// 全部落到 `AppBridge`（薄包装全局 `SourceRepo`），与「设置 → 书源」页
/// 同一份数据、同一个 persist，双向实时一致。关闭书源影响后续「找书」参与
/// 搜索的源范围，是较重的操作——所以 toggle 标了 destructive（UI 侧可提示）。
library;

import '../bridge/app_bridge.dart';
import 'tool.dart';

class SourceTools {
  static List<Tool> all() => [
    _FnTool(
      name: 'source_list',
      description:
          '列出 App 里的书源（小说/漫画站点）。可只列已启用的，或按名称/地址/分组'
          '关键词过滤（**包含未启用的源**）。返回每个源的名字、地址、分组、类型、'
          '是否启用、是否需要登录。用户问「有哪些书源」「某某源开了没」时用它。',
      schema: objectSchema({
        'keyword': {
          'type': 'string',
          'description': '可选：按书源名称/地址/分组过滤，如「起点」「sfacg」「漫画」',
        },
        'only_enabled': {
          'type': 'boolean',
          'description': '可选：true=只看已启用的源；默认 false（全部）',
        },
        'limit': {'type': 'integer', 'description': '可选：最多返回几个，默认 50'},
      }),
      handler: (a) async => AppBridge.instance.listSources(
        keyword: a.str('keyword') ?? '',
        onlyEnabled: a.boolean('only_enabled') ?? false,
        limit: (a.integer('limit') ?? 50).clamp(1, 200),
      ),
    ),
    _FnTool(
      name: 'source_toggle',
      description:
          '启用或关闭一个书源（按名称或站点地址定位）。关闭后该源不再参与「找书」'
          '搜索。启用需要登录的源时会提示用户去书源页登录。',
      schema: objectSchema(
        {
          'source': {'type': 'string', 'description': '书源名称或站点地址'},
          'enabled': {'type': 'boolean', 'description': 'true=启用，false=关闭'},
        },
        required: ['source', 'enabled'],
      ),
      destructive: true,
      handler: (a) async {
        final s = a.str('source');
        final on = a.boolean('enabled');
        if (s == null) return OpResult.fail('请告诉我要启用/关闭哪个书源。');
        if (on == null) return OpResult.fail('请说明是「启用」还是「关闭」。');
        return AppBridge.instance.setSourceEnabled(s, on);
      },
    ),
    _FnTool(
      name: 'source_add',
      description:
          '把一个书源（或一组）写进 App。三种用法：\n'
          '  1. **AI 自己给陌生站点写规则后落库** —— 这是「不靠预置源」的核心动作。'
          '典型链路：先用 web_fetch 抓 `站点/search?关键词=书名` 看列表结构，'
          '写 searchUrl + ruleSearch（bookList/name/bookUrl/author 四件就够搜），'
          '再用本工具落库，最后 source_test 试跑；跑通之后再补 ruleBookInfo / '
          'ruleToc / ruleContent 的规则并再 add 一次覆盖（同址即覆盖）。\n'
          '  2. 用户贴来一段 Legado 书源 JSON 时，原样传进来。\n'
          '  3. 上游给的是一个 JSON 地址（http/https）时，也直接传地址，工具会自己下载。\n'
          '默认导入后立即启用，所以紧接着就能 source_test。',
      schema: objectSchema(
        {
          'content': {
            'type': 'string',
            'description': '书源 JSON 文本（单条或数组），或指向 JSON 的 http(s) 地址',
          },
          'enable': {'type': 'boolean', 'description': '可选：导入后是否启用，默认 true'},
        },
        required: ['content'],
      ),
      handler: (a) async {
        final c = a.str('content');
        if (c == null || c.trim().isEmpty) return OpResult.fail('还没有书源内容。');
        return AppBridge.instance.importSources(
          c,
          enable: a.boolean('enable') ?? true,
        );
      },
    ),
    _FnTool(
      name: 'source_subscribe',
      description:
          '管理「书源订阅」——上游一份 JSON 会包住很多书源，订阅之后每次同步都跟着'
          '上游更新，适合用户给一个大包地址（几百上千条源）。\n'
          'action：\n'
          '  · `list`：看现在有哪些订阅；\n'
          '  · `add`：加一条并立刻拉一次（要 url）；\n'
          '  · `sync`：把某条（或全部）重新拉一遍（可选 url）；\n'
          '  · `remove`：从订阅清单删掉（要 url；已导入的源不会删）；\n'
          '  · `recommend`：看 App 内置的推荐订阅清单。\n'
          '一次只加几条源用 source_add 更直接；上千条的大包走这里。',
      schema: objectSchema({
        'action': {
          'type': 'string',
          'description': 'list | add | sync | remove | recommend，默认 add',
        },
        'url': {'type': 'string', 'description': '订阅地址（add / sync / remove 用）'},
        'name': {'type': 'string', 'description': '可选：给这条订阅起个名字'},
        'enable': {
          'type': 'boolean',
          'description':
              '可选（add 用）：把这次新增的源直接启用，默认 false'
              '（大包全开会拖慢搜索，想广撒网用 search_novels 的 include_disabled）',
        },
      }, required: const []),
      handler: (a) async {
        final action = (a.str('action') ?? 'add').trim().toLowerCase();
        final url = (a.str('url') ?? '').trim();
        if (action == 'list') return AppBridge.instance.listSubscriptions();
        if (action == 'recommend')
          return AppBridge.instance.recommendSubscriptions();
        if (url.isEmpty && action != 'sync') {
          return OpResult.fail('订阅要带地址（url）。');
        }
        if (action == 'remove')
          return AppBridge.instance.removeSubscription(url);
        if (action == 'sync') return AppBridge.instance.syncSubscriptions(url);
        return AppBridge.instance.addSubscription(
          url: url,
          name: a.str('name') ?? '',
          enable: a.boolean('enable') ?? false,
        );
      },
    ),
    _FnTool(
      name: 'source_test',
      description:
          '拿一条**已经导入**的书源试跑一次搜索，验证规则对不对。这是造源的验收环节：'
          '规则写完不试，落库就是一堆搜不出东西的死源。\n'
          '返回命中条数与前几条书名/详情页地址。0 条时说明「规则能跑但没命中」——'
          '多半是 searchUrl 或 bookList 选择器写错了，回去用 web_fetch 再看看页面。'
          '试跑不改任何开关。',
      schema: objectSchema(
        {
          'source': {'type': 'string', 'description': '书源名称或站点地址'},
          'keyword': {'type': 'string', 'description': '用来试跑的书名（整串）'},
        },
        required: ['source', 'keyword'],
      ),
      handler: (a) async {
        final s = a.str('source');
        final k = a.str('keyword');
        if (s == null || k == null) return OpResult.fail('要给「哪个源」和「搜什么」。');
        return AppBridge.instance.testSource(s, k);
      },
    ),
    // 【v1.26.68】书源健康度：哪些源老是失败/很慢（source_test 只能单个试）。
    _FnTool(
      name: 'source_health',
      description:
          '看书源的**搜索战绩**：每个源成功几次、失败几次、平均耗时、健康分'
          '（越低越差），默认按从差到好列出。\n'
          '【什么时候用】用户问「哪些书源老失败 / 哪个源不灵了 / 为什么搜书这么慢」'
          '时用它总览，而不是一个个 source_test 去试。返回后可以建议用 source_toggle '
          '把长期垫底的源关掉。只读统计，不发网络请求。',
      schema: objectSchema({
        'limit': {'type': 'integer', 'description': '最多列出多少个源，默认 20'},
      }),
      handler: (a) async =>
          AppBridge.instance.sourceHealth(limit: a.integer('limit') ?? 20),
    ),
  ];
}

class _FnTool extends Tool {
  _FnTool({
    required this.name,
    required this.description,
    required this.schema,
    required this.handler,
    this.destructive = false,
  });
  @override
  final String name;
  @override
  final String description;
  final Map<String, dynamic> schema;
  final Future<OpResult> Function(ToolArgs) handler;
  @override
  final bool destructive;
  @override
  Map<String, dynamic> get parametersSchema => schema;
  @override
  Future<OpResult> run(ToolArgs args) => handler(args);
}
