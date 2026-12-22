/// AI 助手 · 本轮抓页台账（同一页面一轮内只抓一次）
///
/// 【要解决的问题】模型执行长任务时会「忘事」：刚抓过目录页、抓完几章就
/// 又回头抓一遍目录；抓一章失败后下一轮换了个法子从头再来，把前面抓过的
/// 页面全部重抓。用户看到的就是「它一直在这个网页上转圈」。请求数翻几倍，
/// 越容易撞上限流，越抓不下来，越回头重抓 —— 恶性循环。
///
/// 台台账做两件事：
///   1. **同样的 URL 一轮里只真抓一次**，第二次直接返回上次抓到的内容
///      （带一句「这是本轮的缓存，别再重复抓了」），不发第二次请求；
///   2. 成功抓过的页面记下来，模型若**还要重抓**，在结果里温和地提示它
///      「这页已经抓过了，换别的策略」——让它自己收手。
///
/// 【为什么挂在 Agent 实例上而不是全局】一个 [AssistantAgent] 只服务一轮
/// 对话（见 `_runImpl`）。挂在实例上 = 作用域天然是「这一轮」，下一轮用户
/// 再问同一本书时缓存自然清空（用户可能就是要再抓一次最新的）。也便于单测：
/// 每个实例互不干扰。
///
/// 【范围】只缓存 `web_fetch`（无副作用的取页）。`web_search` 有它自己的
/// 同轮去重逻辑（见 web_tools）。抓书工具的取页在它自己的本地缓存里。
library;

import '../tools/tool.dart';

class TurnFetchLog {
  /// 规范化 URL → 上一次的抓取结果。
  final Map<String, OpResult> _byUrl = {};

  /// 规范化 URL → 抓过几次（含缓存命中）。
  final Map<String, int> _hits = {};

  /// 取缓存。第一次见到这个 URL 返回 null。
  OpResult? lookup(String canonKey) => _byUrl[canonKey];

  /// 记一笔。只在**成功**抓到时调用 —— 失败的页面不缓存，下一次允许重试
  /// （网络抖动、临时 403 都可能，把它钉死会让用户永远补不上那一页）。
  void record(String canonKey, OpResult result, {required bool ok}) {
    _hits[canonKey] = (_hits[canonKey] ?? 0) + 1;
    if (ok) _byUrl[canonKey] = result;
  }

  /// 这个 URL 本轮被抓过几次（含这一次）。
  int hitsOf(String canonKey) => _hits[canonKey] ?? 0;

  /// 本轮成功缓存了多少个不同页面。
  int get size => _byUrl.length;

  void clear() {
    _byUrl.clear();
    _hits.clear();
  }
}
