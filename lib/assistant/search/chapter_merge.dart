/// 智能合章：把「目录里被站点切成好几条的同一章」并回一条。
///
/// 【为什么需要】
/// 一部分盗版镜像为了塞广告/绕过单页字数限制，把一章拆成
/// `分卷阅读12`、`第1008节`、`…(2/2)` 这样的**分页残片**，每条在目录里
/// 各算一章。抓下来就是「正文只有 500 多章，目录却有 700 多条」：
/// 读者翻到某一条只有 60 个字，下一页剧情接着上一条 —— 断在中间。
///
/// 【判据：只在「几乎肯定是残片」时才并】
/// 合章是**不可逆**的（并错了就是把两章焊死，之后只能重抓整本），
/// 所以宁可漏并，不可错并。三条独立判据：
///   1. **名字就写着「我是残片」**：`分卷阅读N`、`(1/2)`、`（3/3）`、
///      `终幕`、`…`、`本章未完`。这些名字不可能是作者给的一章名。
///   2. **短得离谱**：正文字数 < 120，而**前一章 > 400 字**。单条残片
///      通常就是几十个字。两条都要求，避免把「全书都是短章」的
///      诗歌/段子集误判成残片。
///   3. **名字与前一章同源**：去掉序号后与前一章一致（`第7章` 与
///      `第7章(2/2)`），或名字里带「续」「下」。
///
/// 【全局守门】
/// 合完章数若掉了 35% 以上，说明判据在这本书上整体失效（比如整本都是
/// 「第N节」命名），**放弃合并**并把原样退回 —— 用户要的是「别硬凑」，
/// 不是「硬砍」。这种情况下只在 note 里说明，交给上层决定。
library;

import 'chapter_merge_native.dart';

/// 一条章的合并视图。
class MergeResult {
  const MergeResult({
    required this.names,
    required this.bodies,
    required this.merged,
    this.note = '',
  });

  final List<String> names;
  final List<String?> bodies;

  /// 被并掉的章条数（原条数 − 合并后条数）
  final int merged;

  /// 给用户/AI 看的一句话说明。没合并时为空串。
  final String note;

  int get before => names.length;
  bool get changed => merged > 0;
}

class ChapterMerger {
  ChapterMerger._();

  /// 残片名的强特征。命中即认定「这条不是一章」。
  static final List<RegExp> _fragmentName = [
    RegExp(r'^分卷\s*阅读\s*\d*$'),
    RegExp(r'^[（(]\s*\d+\s*/\s*\d+\s*[)）]$'),
    RegExp(r'^…+$|^\.{3,}$'),
    RegExp(r'^终幕$'),
    RegExp(r'^本章未完.*$'),
    RegExp(r'^.*[（(]\s*\d+\s*/\s*\d+\s*[)）]\s*$'),
  ];

  /// 名字里带「续 / 下 / 接上」也强提示，但要配合短章才认（有的作者真写
  /// 「第3章 下」作为独立一章）。
  static final RegExp _continuation = RegExp(r'(续|接上|后半|下篇)$');

  /// `stem()` 拆主干用的 4 条正则（每章调用，静态复用）。
  static final RegExp _stemPage = RegExp(r'[（(]\s*\d+\s*/\s*\d+\s*[)）]');
  static final RegExp _stemVolume = RegExp(r'分卷\s*阅读\s*\d*');
  static final RegExp _stemDots = RegExp(r'[\s…\.]{2,}');
  static final RegExp _stemTail = RegExp(r'(续|接上|后半)$');

  /// 短到什么程度算残片。
  static const int fragmentChars = 120;

  /// 前一章至少要有这么多字，才允许把短章并进去 ——
  /// 「全书每章都 100 字」的站不能靠长度判残片。
  static const int normalChars = 400;

  static bool isFragmentName(String name) {
    final n = name.trim();
    if (n.isEmpty) return false;
    for (final re in _fragmentName) {
      if (re.hasMatch(n)) return true;
    }
    return false;
  }

  /// 去掉尾部序号与分页标记后的「主干」，用于判断两章是不是同一章。
  static String stem(String name) {
    var t = name.trim();
    if (t.contains('(') || t.contains('（')) {
      t = t.replaceAll(_stemPage, '');
    }
    if (t.contains('分卷')) {
      t = t.replaceAll(_stemVolume, '');
    }
    t = t.replaceAll(_stemDots, '');
    if (t.endsWith('续') || t.endsWith('接上') || t.endsWith('后半')) {
      t = t.replaceAll(_stemTail, '');
    }
    return t.trim();
  }

  /// `run` 的分组起点（Dart 原实现，原生不可用/结果异常时回落）。
  static List<int> _startsDart(List<String> names, List<String?> bodies) {
    // 全书短章占比 —— 超过三成说明这本书天然就短，
    // 长度判据在这本书上不可用，只保留「名字就是残片」那一档。
    final shortCount = bodies
        .where((b) => b != null && b.isNotEmpty && b.length < fragmentChars)
        .length;
    // 【小样本不启用占比判据】只有两三章的目录里，一封残片就占 50%，
    // 按比例算永远「天然就短」。章数少的时候直接信长度本身。
    final lenJudging =
        bodies.length < 5 || shortCount * 10 <= bodies.length * 3; // ≤ 30%

    // 先记录每组起点与累计字数，整本通过比例检查后再一次性拼接正文。
    // 连续残片原本每次都复制整段前文，超比例回退时这些副本还会全部丢弃。
    final starts = <int>[0];
    var chars = bodies.first?.length ?? 0;
    var prevStem = stem(names.first);
    for (var i = 1; i < names.length; i++) {
      final name = names[i];
      final size = bodies[i]?.length ?? 0;
      final current = stem(name);
      // 前一章没有正文时不能把后续残片并进去。
      final short =
          lenJudging &&
          size > 0 &&
          size < fragmentChars &&
          chars >= normalChars;
      final tail =
          lenJudging &&
          size < normalChars * 2 &&
          _continuation.hasMatch(name.trim());
      final sameStem = current.isNotEmpty && current == prevStem;
      if (chars > 0 && (isFragmentName(name) || short || tail || sameStem)) {
        chars += 2 + size; // 包含两次换行，参与下一条的长度判定。
        continue;
      }
      starts.add(i);
      chars = size;
      prevStem = current;
    }
    return starts;
  }

  static bool _startsValid(List<int>? s, int n) {
    if (s == null || s.isEmpty || s.length > n || s.first != 0) return false;
    for (var i = 1; i < s.length; i++) {
      if (s[i] <= s[i - 1] || s[i] >= n) return false;
    }
    return true;
  }

  /// 执行合并。
  ///
  /// [names] 与 [bodies] 必须等长；[bodies] 里允许 null（那一章没抓到）。
  /// 合并发生在**相邻两条**之间：残片并到它前面那条上。
  static MergeResult run(List<String> names, List<String?> bodies) {
    if (names.length < 2 || names.length != bodies.length) {
      return MergeResult(names: names, bodies: bodies, merged: 0);
    }

    // 分组判据（stem/残片名/续篇/长度）整本一次 FFI 算完；只传正文长度，
    // 不搬运正文。非 Android / 旧 so / 结果异常回落 Dart 原实现。
    final nativeStarts = nativeChapterMergeStarts(
      names,
      [for (final b in bodies) b?.length ?? -1],
    );
    final starts = _startsValid(nativeStarts, names.length)
        ? nativeStarts!
        : _startsDart(names, bodies);
    final merged = names.length - starts.length;
    // 全局守门：砍得太狠说明判据整本失效（比如整本都用「第N节」命名）。
    // 【只在样本够大时才看比例】短目录里并掉一章就是 30%，按比例卡会把
    // 正确的合并也一起否掉 —— 少于 8 条时直接信逐条的判据。
    if (names.length >= 8 && merged * 100 > names.length * 35) {
      return MergeResult(
        names: names,
        bodies: bodies,
        merged: 0,
        note:
            '目录里有 $merged 条像分页残片，但占比过高（>35%），'
            '更像是这个站本来就用这种章名 —— 没有合并，按原样入库。',
      );
    }

    if (merged == 0) {
      return MergeResult(names: names, bodies: bodies, merged: 0);
    }
    final outNames = <String>[];
    final outBodies = <String?>[];
    for (var k = 0; k < starts.length; k++) {
      final start = starts[k];
      final end = k + 1 < starts.length ? starts[k + 1] : names.length;
      outNames.add(names[start]);
      outBodies.add(
        end == start + 1
            ? bodies[start]
            : bodies.getRange(start, end).map((b) => b ?? '').join('\n\n'),
      );
    }
    return MergeResult(
      names: outNames,
      bodies: outBodies,
      merged: merged,
      note:
          '把 $merged 条分页残片并回了上一章（目录 ${names.length} 条 → ${outNames.length} 章）。',
    );
  }
}
