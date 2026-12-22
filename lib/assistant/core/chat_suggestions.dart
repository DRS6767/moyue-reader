/// AI 助手 · 空会话里的「推荐问句」
///
/// 【用户口径 · v1.26.15】
/// 「这个下面的推荐问 AI 的卡片按钮要更新不是固定的，用户点击进去的时候用
/// 免费的 api 生成几个，1 天刷新一组推荐；要在用户使用这个功能的时候才刷新，
/// 他不用了这个功能就不要启用，他点进去了才刷新，一天之内重复点进去就不要刷了。」
///
/// 所以这里**没有定时器、没有后台任务**：唯一入口是 [ensureFresh]，由聊天页
/// 在画出空状态时调一次。跨进程也有约束 —— 缓存里记着「哪一天生成的」，同一天
/// 再进只读缓存，一个请求都不发。
///
/// 生成走**内置免费源**（[FreeSources.direct]），不用用户当前选中的档案：
/// 他可能配的是自己花钱的接口，几个推荐问句不该烧他的额度。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/atomic_io.dart';
import '../../core/native.dart';
import '../config/free_sources.dart';
import 'llm_fc.dart';

class ChatSuggestions extends ChangeNotifier {
  ChatSuggestions._();
  static final ChatSuggestions instance = ChatSuggestions._();

  /// 兜底问句：免费源集体挂掉、或第一次还没读盘时用。
  ///
  /// 每一条都对应一个真实存在的工具（进度 / 找书 / 导出 / 书架搜索 /
  /// 批注 / 翻页字号），不做「聊聊人生」这种点了没反应的话。
  static const List<String> fallback = <String>[
    '现在读到哪一章了？',
    '找一下最近完结的科幻小说',
    '把这本书导出成 EPUB',
    '书架里搜索一下「科幻」',
    '这本书加个书签，写句批注',
    '接着往下读，字号调大一点',
  ];

  List<String> _items = fallback;
  List<String> get items => _items;

  bool _loading = false;
  bool get loading => _loading;

  /// 本进程里「哪一天检查过了」。同一天反复进页面不再读盘。
  String? _checkedDay;

  Future<void>? _inflight;
  File? _file;

  static String dayKey(DateTime t) => '${t.year}-${t.month}-${t.day}';

  Future<File> _cacheFile() async {
    final f = _file;
    if (f != null) return f;
    final dir = Directory('${await Native.filesDir()}/assistant');
    if (!await dir.exists()) await dir.create(recursive: true);
    return _file = File('${dir.path}/chat_suggestions.json');
  }

  /// 进页面时调一次。同一天重复调用是空操作（连文件都不读）。
  Future<void> ensureFresh() {
    final today = dayKey(DateTime.now());
    if (_checkedDay == today) return _inflight ?? Future<void>.value();
    _checkedDay = today;
    return _inflight ??= _run(today).whenComplete(() => _inflight = null);
  }

  Future<void> _run(String today) async {
    // 1) 今天的缓存：有就直接用，不发任何请求。
    try {
      final f = await _cacheFile();
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString());
        if (j is Map && j['day']?.toString() == today) {
          final cached = _clean(j['items']);
          if (cached.length >= 3) {
            _items = cached;
            notifyListeners();
            return;
          }
        }
      }
    } catch (_) {
      // 缓存坏了就当没有，重新生成。
    }

    // 2) 生成一组。
    _loading = true;
    notifyListeners();
    try {
      final gen = await _generate();
      if (gen.length >= 3) {
        _items = gen;
        unawaited(_save(today, gen));
      }
    } catch (_) {
      // 免费源全挂 / 超时：留上一组（或兜底），不弹错误 —— 几个推荐问句
      // 不值得打断用户。
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<void> _save(String day, List<String> items) async {
    try {
      final f = await _cacheFile();
      await atomicWriteString(
        f,
        jsonEncode({
          'day': day,
          'at': DateTime.now().millisecondsSinceEpoch,
          'items': items,
        }),
      );
    } catch (_) {}
  }

  /// 依次试前几个内置免费源，第一个给出合格 JSON 的就用。
  Future<List<String>> _generate() async {
    const prompt =
        '请为「一个中文阅读 App 的 AI 助手」写 6 条用户可能说的快捷指令，'
        '要求：\n'
        '1. 每条不超过 14 个汉字，口语化，像用户自己随口说的话；\n'
        '2. 覆盖不同能力：问阅读进度、找书或下载整本、翻页/字号/夜间模式、'
        '加书签或写批注、在书架里搜索、导出或转换格式；\n'
        '3. 不要编号、不要书名号以外的标点、不要引号；\n'
        '4. 只输出一个 JSON 字符串数组，例如 ["现在读到哪一章了？","找一下《三体》的电子书"]，'
        '不要任何解释。';

    final presets = FreeSources.direct.take(3);
    for (final p in presets) {
      if (p.baseUrl.isEmpty || p.model.isEmpty) continue;
      // 【v1.26.78 修复】这里原来 new 了 LlmFcClient 却从不释放，每次生成建议都漏
      // 一个 HttpClient（连接池 + socket 句柄），随缓存到期/重试反复触发会越积越多。
      // 用 try/finally + abort() 显式关掉，与 memory_summarizer / quick_ask 一致。
      LlmFcClient? client;
      try {
        client = LlmFcClient(
          baseUrl: p.baseUrl,
          apiKey: p.apiKey,
          model: p.model,
          maxTokens: 300,
          timeout: const Duration(seconds: 18),
        );
        final reply = await client.streamChat([
          ChatMessage(role: 'system', content: '你只输出 JSON 数组，不输出别的。'),
          ChatMessage(role: 'user', content: prompt),
        ], temperature: 0.9);
        final list = parseSuggestions(reply.content);
        if (list.length >= 3) return list;
      } catch (_) {
        // 这个源挂了就换下一个；全都挂了走兜底。
      } finally {
        client?.abort(); // 释放连接
      }
    }
    return const <String>[];
  }

  /// 从模型输出里抠出字符串数组。
  ///
  /// 免费源的输出五花八门：包 ```json 代码块、前面来一句「好的，以下是」、
  /// 带 1. 2. 3. 编号、中文引号。这里只认第一个 `[` 到最后一个 `]`，其余
  /// 一律当噪声丢掉 —— 比写十几条正则稳。
  static List<String> parseSuggestions(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return const <String>[];
    final from = s.indexOf('[');
    final to = s.lastIndexOf(']');
    if (from < 0 || to <= from) return const <String>[];
    dynamic decoded;
    try {
      decoded = jsonDecode(s.substring(from, to + 1));
    } catch (_) {
      return const <String>[];
    }
    return _clean(decoded);
  }

  static List<String> _clean(dynamic raw) {
    if (raw is! List) return const <String>[];
    final out = <String>[];
    for (final e in raw) {
      if (e is! String) continue;
      var t = e.trim();
      // 去编号（"1. " / "1、"）与包裹的引号。
      t = t.replaceFirst(RegExp(r'^\s*\d+\s*[.、)．]\s*'), '');
      // 去包裹的引号：**成对**才去。单边去会把「书架里搜索「科幻」」这种
      // 句内引号削掉一半，用户看到的就是断句。
      const opens = '"“\'「';
      const closes = '"”\'」';
      if (t.length >= 2 &&
          opens.contains(t[0]) &&
          closes.contains(t[t.length - 1])) {
        t = t.substring(1, t.length - 1).trim();
      }
      if (t.isEmpty) continue;
      // 太长的不当「快捷问句」，那是让用户读一段话。
      if (t.length > 22) continue;
      if (out.contains(t)) continue;
      out.add(t);
      if (out.length >= 8) break;
    }
    return out;
  }

  /// 测试用：清空进程内状态与缓存。
  @visibleForTesting
  Future<void> resetForTest() async {
    _checkedDay = null;
    _inflight = null;
    _items = fallback;
    _file = null;
  }
}
