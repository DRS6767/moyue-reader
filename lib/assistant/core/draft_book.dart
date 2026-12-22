/// AI 助手 · 每条会话各自的输入草稿（v1.26.84）
///
/// 背景：输入框只有一个 `TextEditingController`，会话却有很多条。切换会话
/// 时，输入框里那半句话既不属于新会话，也不该从旧会话里消失 —— 之前两者
/// 都没做到：
///
///   · 在 A 打了半句切到 B，B 的输入框里挂着 A 的半句，回车就发进了 B；
///   · 把 B 原来的草稿顶掉之后，切回 B 又找不回自己那半句。
///
/// 这个类只做一件事：**按会话 id 记账**。页面负责把「切走时的文字」交进来、
/// 把「切回来该显示的文字」取出去；落盘交给 `AssistantPrefs`。
///
/// 刻意做成纯数据结构（不碰 Flutter、不碰文件）：切会话这件事的时序很容易
/// 写错，逻辑放在能被单测直接覆盖的地方，比在 4500 行的页面里改要稳妥。
library;

class DraftBook {
  /// 会话 id → 草稿原文。只存**非空白**的草稿：空草稿等于没有草稿，
  /// 留着它会让落盘文件里堆一串 `"xxx": ""`。
  final Map<String, String> _text = {};

  /// 有几条会话留着草稿（给 UI 上的「有草稿」标记用）。
  int get length => _text.length;

  /// 当前有草稿的会话 id（不含空白草稿）。
  Iterable<String> get sessionIds => _text.keys;

  /// 取某条会话的草稿。没存过 / 传 null 都是空串。
  String of(String? id) => id == null ? '' : (_text[id] ?? '');

  /// 这条会话有没有还没发出去的草稿。
  ///
  /// 判的是 `trim()`：只有空格换行的输入框在语义上就是空的，不该在会话列表
  /// 里被标成「有草稿」。
  bool has(String? id) => of(id).trim().isNotEmpty;

  /// 记一条草稿。空白（含纯空格）视为「清空」。
  ///
  /// 存的是原文不是 trim 后的文本：用户在行尾留的换行是他打字时的位置，
  /// 恢复时连光标一起还给他。
  void set(String? id, String text) {
    if (id == null || id.isEmpty) return;
    if (text.trim().isEmpty) {
      _text.remove(id);
    } else {
      _text[id] = text;
    }
  }

  /// 发出去了：这条草稿作废。
  void clear(String? id) {
    if (id == null) return;
    _text.remove(id);
  }

  /// 会话被删掉：草稿跟着消失，否则会被落盘留成永远回不来的幽灵。
  void forget(String id) => _text.remove(id);

  /// 只保留还活着的会话。返回清掉的条数（调用方可以据此决定要不要落盘）。
  int prune(Iterable<String> alive) {
    final keep = alive.toSet();
    final dead = _text.keys.where((k) => !keep.contains(k)).toList();
    for (final k in dead) {
      _text.remove(k);
    }
    return dead.length;
  }

  /// 落盘形状：`{会话id: 草稿}`。
  ///
  /// 两道闸门，都是为了别让 prefs.json 被草稿撑大：
  ///  · 单条截到 [maxChars] —— 草稿不是正文，几 KB 以上通常是误粘了整本书；
  ///  · 只留最近 [maxKeep] 条 —— Map 保持插入顺序，后写进来的算「更近」。
  Map<String, String> toJson({int maxChars = 4000, int maxKeep = 30}) {
    final out = <String, String>{};
    for (final e in _text.entries) {
      final t = e.value.trim();
      if (t.isEmpty) continue;
      out[e.key] = t.length <= maxChars ? t : t.substring(0, maxChars);
    }
    if (out.length <= maxKeep) return out;
    final keys = out.keys.toList();
    final tail = keys.sublist(keys.length - maxKeep);
    return {for (final k in tail) k: out[k]!};
  }

  /// 从落盘数据恢复。
  ///
  /// 任何脏数据（null / 不是 Map / 值不是字符串 / 超长）都只跳过那一条，
  /// 绝不因为一条坏记录让整本草稿读不出来 —— 草稿丢了比读不出来更烦。
  void loadFrom(Object? raw, {int maxChars = 4000, int maxKeep = 30}) {
    _text.clear();
    if (raw is! Map) return;
    raw.forEach((k, v) {
      if (k is! String || k.isEmpty || v is! String) return;
      final t = v.trim();
      if (t.isEmpty) return;
      _text[k] = t.length <= maxChars ? t : t.substring(0, maxChars);
    });
    if (_text.length > maxKeep) {
      final keys = _text.keys.toList();
      for (final k in keys.sublist(0, keys.length - maxKeep)) {
        _text.remove(k);
      }
    }
  }
}
