/// 本地 TXT 整本切章（目录扫描 + 强弱两轮评分 + 卷/章切分 + 章首元信息剥离）。
///
/// Android 上优先走 `txt_split_native.dart` 的 `han_txt_split`（Rust 一次
/// 完成扫描/评分/切章/剥离，返回同一份 [TxtSplitResult]）；不可用/失败时
/// 由本文件的 [splitTxtChaptersDart] 回落原 Dart 实现。
///
/// 注意：章节名 60 字截断、`maxBody` 二次切块、6000 字退路、简介提取与
/// `tocNote` 警告都由 `importer.dart` 统一处理，保证原生与回落两条路径在
/// 这些环节逐字一致。
library;

import 'txt_toc.dart';

/// 整本切章的统计 + 章节正文结果（原生与回落共用）。
class TxtSplitResult {
  const TxtSplitResult({
    required this.ok,
    required this.weakUsed,
    required this.chapterCount,
    required this.volumeCount,
    required this.headingsLength,
    required this.hits,
    required this.closeHits,
    required this.likeCount,
    required this.ruleIds,
    required this.note,
    required this.dropped,
    required this.names,
    required this.bodies,
  });

  /// 是否认出可用目录（`TocScan.ok`）。
  final bool ok;

  /// 是否动用了弱规则（对应 `TocScan.weakUsed`）。
  final bool weakUsed;

  final int chapterCount;
  final int volumeCount;

  /// 选中轮次的标题总数（对应 `TocScan.headings.length`）。
  final int headingsLength;

  final int hits;
  final int closeHits;

  /// 所有启用规则命中的「章」标题数（导入核对闸用）。
  final int likeCount;

  /// 选中轮次用到的规则 id（去重、字典序）。
  final List<String> ruleIds;

  /// 弱规则提示 / 未识别提示（与 `TocScan.note` 相同；强规则命中且 ≥8 时为 null）。
  final String? note;

  /// 被丢弃的分段数（卷标题剥掉 / 空正文章），对应 `_parseTxt` 的 `dropped`。
  final int dropped;

  final List<String> names;
  final List<String> bodies;
}

final RegExp _kMetaLineRe = RegExp(
  r'^(?:作者|作\s*者|更新|更新时间|字数|字\s*数)\s*[:：]',
);
final RegExp _kMetaTokenRe = RegExp(r'(?:作者|更新时间|字数)\s*[:：]');

/// 剥掉正文**开头**连续的元信息行（最多 3 行，多剥无益且可能误伤）。
String stripLeadingMeta(String body) {
  var out = body;
  for (var i = 0; i < 3; i++) {
    final nl = out.indexOf('\n');
    final first = (nl < 0 ? out : out.substring(0, nl)).trim();
    if (first.isEmpty) {
      if (nl < 0) {
        out = '';
        continue;
      }
      out = out.substring(nl + 1).trimLeft();
      continue;
    }
    if (first.length > 120) break;
    if (!_kMetaLineRe.hasMatch(first)) break;
    if (_kMetaTokenRe.allMatches(first).length < 2) break;
    if (nl < 0) {
      out = '';
      continue;
    }
    out = out.substring(nl + 1).trimLeft();
  }
  return out.trim();
}

/// 挑出「卷标题到下一个标题之间确实有正文」的卷（公告型卷不能当卷剥掉）。
Set<int> _volumesCarryingBody(List<TocHeading> headings, List<String> lines) {
  final out = <int>{};
  for (var i = 0; i < headings.length; i++) {
    final h = headings[i];
    if (h.role != TocRole.volume) continue;
    final end = i + 1 < headings.length ? headings[i + 1].line : lines.length;
    if (end <= h.line + 1) continue;
    final body = stripLeadingMeta(
      lines.sublist(h.line + 1, end).join('\n').trim(),
    );
    if (body.isNotEmpty) out.add(h.line);
  }
  return out;
}

/// 纯 Dart 回落实现：沿用 `analyzeToc` + 原 `_parseTxt` 切章逻辑。
TxtSplitResult splitTxtChaptersDart(
  String text, {
  required Set<String> disabledIds,
}) {
  final lines = text.split('\n');
  final tocTally = analyzeToc(lines, text: text, disabledIds: disabledIds);
  final scan = tocTally.scan;
  final names = <String>[];
  final bodies = <String>[];
  var dropped = 0;

  if (scan.headings.isNotEmpty) {
    final promotedVolumes = _volumesCarryingBody(scan.headings, lines);
    final useN = scan.chapterCount >= 2 || promotedVolumes.isNotEmpty;
    final use = <TocHeading>[
      for (final h in scan.headings)
        if (h.role == TocRole.chapter ||
            (useN && promotedVolumes.contains(h.line)))
          h,
    ];
    dropped += scan.headings.length - use.length;

    if (use.isNotEmpty) {
      final head = lines.sublist(0, use.first.line).join('\n').trim();
      if (head.length > 200) {
        names.add('前言');
        bodies.add(head);
      }
      var nextHeading = 0;
      for (var i = 0; i < use.length; i++) {
        final start = use[i].line;
        while (nextHeading < scan.headings.length &&
            scan.headings[nextHeading].line <= start) {
          nextHeading++;
        }
        final end = nextHeading < scan.headings.length
            ? scan.headings[nextHeading].line
            : lines.length;
        var name = lines[start].trim();
        var body = lines.sublist(start + 1, end).join('\n').trim();
        if (name.isEmpty) name = '第 ${i + 1} 节';
        body = stripLeadingMeta(body);
        if (body.isEmpty) {
          dropped++;
          continue;
        }
        names.add(name);
        bodies.add(body);
      }
    }
  }

  return TxtSplitResult(
    ok: scan.ok,
    weakUsed: scan.weakUsed,
    chapterCount: scan.chapterCount,
    volumeCount: scan.volumeCount,
    headingsLength: scan.headings.length,
    hits: scan.hits,
    closeHits: scan.closeHits,
    likeCount: tocTally.likeCount,
    ruleIds: scan.ruleIds,
    note: scan.note,
    dropped: dropped,
    names: names,
    bodies: bodies,
  );
}