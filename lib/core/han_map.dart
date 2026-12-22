// 汉字字形映射的通用引擎：一份算法，两个方向。
//
// 繁→简（[T2S]）和简→繁（[S2T]）的差别只有词表，匹配逻辑完全一样，
// 所以抽到这里，两边各持一个实例。改算法只改这一处。
//
// 算法是**单遍扫描 + 词组最长匹配优先**：
//   在每个位置先试 `maxPhrase` 到 2 字的窗口，命中词组表就直接吐出词组结果
//   （哪怕是 `乾坤:乾坤` 这种「值等于原文」的锁定项，也要吐原文并跳过整段），
//   全部落空才查单字表，最后仍无命中就原样复制。
//
// 为什么锁定项必须优先级最高：单字表里有 `乾:干`，若没有 `乾隆:乾隆` 挡在前面，
// 「乾隆皇帝」会变成「干隆皇帝」。这类条目在词表里是 `键:键` 形式，语义就是「不转换」。
//
// 性能：全部用码点做键，进主循环后只在命中词组时才 substring。
// 一章 5000 字里需要转换的字通常不到 200 个，实测未命中路径就是一次 5000 长度的线性扫。
//
// 不依赖任何 Flutter 类型，可在纯 Dart 测试里跑。
library;

import 'dart:typed_data';

/// 一份词表 + 对它做转换的引擎。
class HanMap {
  HanMap({
    required this.charsRaw,
    required this.phrasesRaw,
    required this.maxPhraseRaw,
  });

  /// 单字表，`原:目标,原:目标` 形式。
  final String charsRaw;

  /// 词组表，格式同上。
  final String phrasesRaw;

  /// 词组表最长词长（按**字**算，不是 UTF-16 单元）。
  final int maxPhraseRaw;

  /// 单字表，key 是**码点**（不是 codeUnit）。
  ///
  /// 必须按码点：扩展 B 区字（如 `𧶧`）在 UTF-16 里占两个 code unit，
  /// 用 `codeUnitAt` 当 key 只能拿到高位代理（0xD8xx），那批生僻异体
  /// 就永远匹配不上 —— 而台版古籍正文里恰恰最容易撞见它们。
  Map<int, String>? _chars;

  /// 词组表，原样用 String 做 key（词组量只有几千，substring 开销可忽略）。
  Map<String, String>? _phrases;

  /// 词组首字**码点**集合。不在这个集合里的位置直接跳过词组匹配，
  /// 否则每个字都要试十几次 substring。
  ///
  /// 注意：**锁定条目（`键:键`）的首字也必须收进来**，否则「乾隆」会因为
  /// 「乾」被当普通单字转成「干」而失去保护。
  Set<int>? _phraseStarts;

  /// 真正**会改变文本**的源字形集合（`值 != 键`）。
  ///
  /// 【为什么不能直接用 `_chars` / `_phraseStarts`】词表里有大量锁定条目
  /// （`上:上`、`落:落`、`年:年`、`手:手`、`木:木`、`一:一`、`朝:朝`…），
  /// 它们是给词组匹配兜底用的，本身不会改动任何字。把它们算进「可能可转」
  /// 会让**纯简体正文百分之百命中粗筛**，于是每一行都进主循环建缓冲、摊平
  /// 码点表——全文搜索实测因此慢 20 倍（17s → 0.8s）。
  Set<int>? _convertible;

  /// 可转换 code unit 的位图（64KB，一次建好）。
  ///
  /// 【为什么要位图】逐字 `HashSet.contains` 约 20ns，一章 4000 字就是
  /// 80µs；位图把每次判断降到一次数组索引（~2ns）。全文搜索要对每一章判
  /// 「这章有没有可转字」，这个常数决定了搜索是几百毫秒还是几秒。
  Uint8List? _bmp;

  int _maxPhrase = 2;

  void _ensure() {
    if (_chars != null) return;
    final chars = <int, String>{};
    // 同一个字可能在表里出现多次（异体字 → 不同目标），`_parse` 返回的是
    // Map，重复键已被**最后一条**覆盖。可转集合必须按**最终值**判：
    // 若先看到 `上:尚` 就把它记成可转、后面 `上:上` 覆盖回来，粗筛会永远
    // 为纯简体正文放行 —— 这正是「一」「上」「手」这些字一直命中的原因。
    final pairs = _parse(charsRaw);
    for (final e in pairs.entries) {
      final cp = e.key.runes.first;
      chars[cp] = e.value;
    }
    final conv = <int>{};
    for (final e in pairs.entries) {
      final cp = e.key.runes.first;
      if (e.value != String.fromCharCode(cp)) conv.add(cp);
    }
    final phrases = _parse(phrasesRaw);
    // 词组首字用**全量**（含锁定条目：`乾隆:乾隆` 的「乾」必须挡在单字
    // 「乾:干」前面）—— 这是主循环的入口判据，宁可多发一次 substring。
    final starts = <int>{for (final k in phrases.keys) k.runes.first};
    // 可转集合只收**真正会被改写的那一位**，不是词组首字。
    //
    // `一坏:一坯` 改的是第二个字（「坏」→「坯」），首字「一」从头到尾都在。
    // 以前按首字收，等于让任何含「一」的正文都进主循环 —— 中文正文几乎
    // 没有不含「一」的，粗筛彻底失效。同理 `上逕:上迳` 的「上」、
    // `手鍊:手链` 的「手」。
    for (final e in phrases.entries) {
      final k = e.key;
      final v = e.value;
      if (k == v) continue; // 锁定条目，一个字都不改
      final m = k.length < v.length ? k.length : v.length;
      for (var i = 0; i < m; i++) {
        if (k.codeUnitAt(i) != v.codeUnitAt(i)) conv.add(k.codeUnitAt(i));
      }
      // 长度不等的，key 多出来的字一定被截掉或改写，也算可转。
      for (var i = m; i < k.length; i++) {
        conv.add(k.codeUnitAt(i));
      }
    }
    _chars = chars;
    _phrases = phrases;
    _phraseStarts = starts;
    _convertible = conv;
    _maxPhrase = maxPhraseRaw;
  }

  Uint8List _ensureBitmap() {
    _ensure();
    final cached = _bmp;
    if (cached != null) return cached;
    final bmp = Uint8List(65536);
    for (final k in _convertible!) {
      if (k >= 0 && k <= 0xFFFF) bmp[k] = 1;
    }
    _bmp = bmp;
    return bmp;
  }

  /// 解析 `原:目标,原:目标,...` 形式的词表。
  ///
  /// 不用 `raw.split(',')`：那会为每条各分配一个临时 String，
  /// 实测仅这一步就占掉词表加载时间的一大半。这里单遍扫描，
  /// 只在确认有分隔符时才 `substring`。
  static Map<String, String> _parse(String raw) {
    final out = <String, String>{};
    if (raw.isEmpty) return out;
    var start = 0;
    final n = raw.length;
    for (var i = 0; i <= n; i++) {
      if (i == n || raw.codeUnitAt(i) == 0x2C) {
        // ',' = 0x2C
        final colon = raw.indexOf(':', start);
        if (colon > start && colon < i - 1) {
          out[raw.substring(start, colon)] = raw.substring(colon + 1, i);
        }
        start = i + 1;
      }
    }
    return out;
  }

  /// 词表是否已就绪（测试用）。
  bool get ready => _chars != null;

  /// 预热词表。进阅读页前调一次，避免首屏那几个字里现解析几千条。
  void warmUp() => _ensure();

  /// 词表规模（单字 / 词组），测试与诊断用。
  (int, int) get size {
    _ensure();
    return (_chars!.length, _phrases!.length);
  }

  /// 这段文字里**有没有**可能被转换的字符。
  ///
  /// 比 `!identical(convert(text), text)` 便宜一个数量级：不分配、不建
  /// StringBuffer、不摊平码点表。全文搜索用它来决定「这一章根本不需要
  /// 走繁简比对」，是逐章粗筛的关键。
  ///
  /// 代理对（扩展 B 区）一律返回 true：位图只覆盖 BMP，这类字在正文里
  /// 很少见，多转一次没损失，漏转才是错。
  bool mayContain(String text) {
    if (text.isEmpty) return false;
    final bmp = _ensureBitmap();
    final n = text.length;
    for (var i = 0; i < n; i++) {
      final cu = text.codeUnitAt(i);
      if (cu >= 0xD800 && cu <= 0xDFFF) return true;
      if (bmp[cu] != 0) return true;
    }
    return false;
  }

  /// 把 [text] 里的源字形换成目标字形。
  ///
  /// 整段没有任何可转换字符时**原样返回同一个对象**，调用方可用 `identical`
  /// 判定「没变」，从而跳过重排 / 重新朗读。
  String convert(String text) {
    if (text.isEmpty) return text;
    _ensure();
    final chars = _chars!;
    final phrases = _phrases!;
    final starts = _phraseStarts!;
    final maxPhrase = _maxPhrase;
    final n = text.length;

    // 粗筛：全文扫一遍，看有没有**会被改变**的码点。没有就整段原样返回。
    //
    // 这里只认 `_convertible`（值 != 键），不认锁定条目 —— 词表里的
    // `上:上`、`一:一`、`年:年` 有几百条，它们是给词组匹配兜底的，
    // 把它们算进「可能可转」会让**纯简体正文 100% 命中**，每一段都白跑
    // 一遍主循环：建 StringBuffer、摊平码点表。这正是以前全文搜索要
    // 17 秒的原因（3000 章 × 120 行，每行一次）。
    //
    // 必须按码点判：`𧶧` 这类扩展 B 区字在 UTF-16 里是代理对，按 codeUnit
    // 查位图永远查不到，会让整段含生僻字的文本被误判成「无需转换」。
    final bmp = _ensureBitmap();
    final convertible = _convertible!;
    var maybe = false;
    for (var i = 0; i < n; i++) {
      final cu = text.codeUnitAt(i);
      if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < n) {
        final lo = text.codeUnitAt(i + 1);
        if (lo >= 0xDC00 && lo <= 0xDFFF) {
          final full = 0x10000 + ((cu - 0xD800) << 10) + (lo - 0xDC00);
          if (convertible.contains(full)) {
            maybe = true;
            break;
          }
          i++;
          continue;
        }
      }
      if (bmp[cu] != 0) {
        maybe = true;
        break;
      }
    }
    if (!maybe) return text;

    // 先把「码点 → UTF-16 起始下标」摊平。代理对字必须按码点判断，
    // 但 substring / write 仍要 UTF-16 下标，两者得能互换。
    final offsets = <int>[]; // 每个码点在 text 里的 UTF-16 起点
    final cps = <int>[]; // 每个码点的值
    for (var i = 0; i < n; i++) {
      final cu = text.codeUnitAt(i);
      if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < n) {
        final lo = text.codeUnitAt(i + 1);
        if (lo >= 0xDC00 && lo <= 0xDFFF) {
          offsets.add(i);
          cps.add(0x10000 + ((cu - 0xD800) << 10) + (lo - 0xDC00));
          i++; // 吃掉低位代理
          continue;
        }
      }
      offsets.add(i);
      cps.add(cu);
    }
    final m = cps.length;

    final buf = StringBuffer();
    var run = 0; // 尚未写出的原文起点（UTF-16 下标）
    var changed = false; // 是否真的替换过（锁定条目命中但内容不变，不算）
    var p = 0;
    while (p < m) {
      var hitCp = 0; // 命中了几个码点
      String? rep;

      if (starts.contains(cps[p])) {
        final limit = (p + maxPhrase <= m) ? maxPhrase : m - p;
        // 词组表的 key 是「几个字」，不是「几个 UTF-16 单元」：
        // 生僻字词组里一个字可能占 2 单元，所以先按码点数取窗口再试。
        for (var len = limit; len >= 2; len--) {
          final from = offsets[p];
          final to = offsets[p + len - 1] + _cpWidth(cps[p + len - 1]);
          final hit = phrases[text.substring(from, to)];
          if (hit != null) {
            hitCp = len;
            rep = hit;
            break;
          }
        }
      }
      if (hitCp == 0) {
        final one = chars[cps[p]];
        if (one != null) {
          hitCp = 1;
          rep = one;
        }
      }
      if (hitCp == 0) {
        p++;
        continue;
      }
      final from = offsets[p];
      final to = offsets[p + hitCp - 1] + _cpWidth(cps[p + hitCp - 1]);
      if (run < from) buf.write(text.substring(run, from));
      buf.write(rep);
      if (!changed && !_sameAs(text, from, to - from, rep!)) changed = true;
      p += hitCp;
      run = to;
    }
    if (run == 0) return text; // 一处都没命中
    if (!changed) return text; // 只命中了锁定条目，内容与原文一致
    if (run < n) buf.write(text.substring(run, n));
    return buf.toString();
  }

  /// 一个码点在 UTF-16 里占几个 code unit。
  static int _cpWidth(int cp) => cp > 0xFFFF ? 2 : 1;

  /// 判断 [rep] 是否与原文中 [i] 起、长 [len] 的那一段相同（锁定条目即如此）。
  static bool _sameAs(String text, int i, int len, String rep) {
    if (rep.length != len) return false;
    for (var k = 0; k < len; k++) {
      if (rep.codeUnitAt(k) != text.codeUnitAt(i + k)) return false;
    }
    return true;
  }
}
