/// 把用户挑的文件读成纯文本，喂给模型分析。
///
/// 【用户口径 · v1.26.18】
/// 「原来的语音输入变成一个圈里面有个加号，可以导入文件 TXT PDF EPUB 等，
/// AI 可以分析这些东西。」
///
/// 支持：TXT / MD / CSV / JSON / LOG / HTML / EPUB / DOCX。
/// **PDF 不做**：本地没有可靠的 PDF 文本抽取（中文书多半还是 CID 字体 + 子集
/// 编码，抽出来是乱码），与其糊一段乱的给模型，不如直接说清楚。这条限制写在
/// [AttachmentException] 的文案里，用户看得到。
library;

import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data' show Uint8List;

import 'package:archive/archive.dart';

import '../../core/native.dart';
import '../../data/file_kind.dart';
import '../../data/importer.dart' show decodeText;
import '../../data/markup_text_native.dart';
import '../../data/zip_native.dart';

/// 读取失败（不支持的类型 / 空文件 / 解不开）。
class AttachmentException implements Exception {
  final String message;
  const AttachmentException(this.message);
  @override
  String toString() => message;
}

/// 一份读好的附件。
class Attachment {
  /// 文件名（带扩展名）。
  final String name;
  final String path;

  /// 纯文本（可能被截断）。
  final String text;

  /// 原文字数（截断前）。
  final int chars;

  /// 是否被截断（只看前 [maxChars] 字）。
  final bool truncated;

  const Attachment({
    required this.name,
    required this.path,
    required this.text,
    required this.chars,
    required this.truncated,
  });

  /// 输入框上方那颗 chip 上的说明：`报告.pdf · 1.2 万字`。
  String get label {
    final n = chars >= 10000
        ? '${(chars / 10000).toStringAsFixed(1)} 万字'
        : '$chars 字';
    return '$name · $n${truncated ? '（已截断）' : ''}';
  }
}

class AttachmentReader {
  AttachmentReader._();

  /// 单个附件最多喂多少字。
  ///
  /// 30k 汉字 ≈ 20k~30k token，加上对话历史已经够呛；再多就是拿用户的
  /// 钱和时间换「模型看完整本书」，那不现实。截断了要在 UI 上写明。
  static const int maxChars = 30000;

  static const Set<String> textExts = {
    'txt',
    'md',
    'markdown',
    'csv',
    'json',
    'log',
    'xml',
    'html',
    'htm',
    'yaml',
    'yml',
  };

  /// 读取并抽取附件文本。
  ///
  /// EPUB/DOCX 解压、GBK 转码、去标签都是纯 CPU/IO 活，放后台 isolate 做，
  /// 避免在对话页选一个大文件时把主线程卡住（新起 isolate 约几十毫秒，
  /// 只有选附件这种低频操作才发生，稳赚）。
  static Future<Attachment> read(PickedFile file) =>
      Isolate.run(() => _readSync(file.path, file.name));

  static Attachment _readSync(String path, String name) {
    final ext = _extOf(name);
    final f = File(path);
    if (!f.existsSync()) {
      throw const AttachmentException('文件不存在了，重新选一次。');
    }
    final bytes = f.readAsBytesSync();
    if (bytes.isEmpty) {
      throw const AttachmentException('这是个空文件。');
    }

    String raw;
    // 【v1.26.50】按文件头判类型，而不是只看后缀。
    //
    // 用户常把 EPUB 改成 `.txt` 再发（或者站点下载时后缀就被改了），
    // 以前会当纯文本读出一屏 ZIP 二进制乱码，模型再说一句「这个文件
    // 打不开」——两边都不知道哪里错了。
    final kind = sniffKind(bytes, tail: tailOf(bytes));
    if (kind == FileKind.pdf) {
      throw const AttachmentException(
        'PDF 的文本提取还没做：中文 PDF 多是子集字体，抽出来是乱码，'
        '不如不给。先转成 TXT / EPUB / DOCX 再发给我。',
      );
    }
    if (kind == FileKind.image) {
      throw const AttachmentException('这是图片，不是文档：我只能读文字类文件。');
    }
    if (kind == FileKind.epub) {
      raw = _readEpub(bytes);
    } else if (kind == FileKind.docx) {
      raw = _readDocx(bytes);
    } else if (kind == FileKind.txt || textExts.contains(ext)) {
      raw = _decodeText(bytes);
      if (ext == 'html' || ext == 'htm' || ext == 'xml') raw = _stripHtml(raw);
    } else {
      final what = kind == FileKind.unknown
          ? ''
          : '（内容看着是 ${fileKindLabel(kind)}）';
      final shown = ext.isEmpty ? '这个文件' : '.$ext 文件';
      throw AttachmentException(
        '暂不支持$shown$what。可以发 TXT / MD / EPUB / DOCX / CSV / JSON。',
      );
    }

    raw = raw.replaceAll('\r\n', '\n').trim();
    if (raw.isEmpty) {
      throw const AttachmentException('文件里没读出文字（可能是扫描件或纯图片）。');
    }
    final chars = raw.length;
    final truncated = chars > maxChars;
    // 截断时别劈开 UTF-16 代理对（emoji / 生僻字扩展区），否则半截代理
    // 进文案或 JSON 会变成乱码。
    var cut = truncated ? maxChars : chars;
    if (truncated && cut > 0) {
      final u = raw.codeUnitAt(cut - 1);
      if (u >= 0xD800 && u <= 0xDBFF) cut--;
    }
    return Attachment(
      name: name,
      path: path,
      text: truncated ? raw.substring(0, cut) : raw,
      chars: chars,
      truncated: truncated,
    );
  }

  static String _extOf(String name) {
    final i = name.lastIndexOf('.');
    return i < 0 ? '' : name.substring(i + 1).toLowerCase();
  }

  /// 文本解码：UTF-8 → UTF-16（含 BOM 与无 BOM 的 ASCII 样本）→ GBK → 宽松 UTF-8。
  ///
  /// 【为什么要试 GBK】国内书站导出的 TXT 大多数是 GBK。只按 UTF-8 解会得到
  /// 一屏「锟斤拷」——而且不报错，用户只会觉得「AI 读不懂我发的书」。项目里
  /// 已经有 `fast_gbk`（抓网页在用），这里没有理由不复用。
  ///
  /// 【v1.26.50】和导入链合并成同一份实现：两处各写一遍的话，下次补编码
  /// （UTF-16 这次就是）必然漏一边。
  static String _decodeText(List<int> bytes) {
    var s = decodeText(bytes);
    if (s.startsWith('\uFEFF')) s = s.substring(1);
    return s;
  }

  /// 按「UTF-16 启发 → UTF-8 严解 → GBK → UTF-8 宽松」的顺序猜编码。
  ///
  /// 保留这个入口是因为别的调用点可能只想要「字节 → 字符串」而不想要
  /// 导入链的语义；实现直接转发。
  static String decodeBytes(List<int> bytes) => decodeText(bytes);

  /// EPUB 正文文件名：xhtml/html/htm，且不是 nav / toc / cover。
  static bool _isEpubBodyName(String lowerName) {
    if (!(lowerName.endsWith('.xhtml') ||
        lowerName.endsWith('.html') ||
        lowerName.endsWith('.htm'))) {
      return false;
    }
    return !(lowerName.contains('nav.') ||
        lowerName.contains('toc.') ||
        lowerName.contains('cover.'));
  }

  /// EPUB：按文件名顺序拼所有 xhtml，跳过目录本身。
  static String _readEpub(Uint8List bytes) {
    // 优先走 Rust ZIP 解压（与漫画 CBZ / EPUB 导入共用 han_zip_extract）：
    // 纯 Dart ZipDecoder 对每个条目逐字节解压，大 EPUB 要慢一个量级。
    final native = nativeZipExtract(bytes);
    if (native != null) {
      final parts = <ZipExtractEntry>[
        for (final f in native)
          if (_isEpubBodyName(f.name.toLowerCase())) f,
      ];
      parts.sort((a, b) => a.name.compareTo(b.name));
      final buf = StringBuffer();
      for (final f in parts) {
        try {
          buf.writeln(_stripHtml(_decodeText(f.data)));
          buf.writeln();
        } catch (_) {}
      }
      return buf.toString();
    }

    final Archive ar;
    try {
      ar = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const AttachmentException('这个 EPUB 打不开（压缩包损坏）。');
    }
    final parts = <ArchiveFile>[];
    for (final f in ar.files) {
      if (!f.isFile) continue;
      if (!_isEpubBodyName(f.name.toLowerCase())) continue;
      parts.add(f);
    }
    parts.sort((a, b) => a.name.compareTo(b.name));
    final buf = StringBuffer();
    for (final f in parts) {
      try {
        buf.writeln(_stripHtml(_decodeText(f.content as List<int>)));
        buf.writeln();
      } catch (_) {}
    }
    return buf.toString();
  }

  static final RegExp _kDocxParagraphRe = RegExp(
    r'</w:p\s*>',
    caseSensitive: false,
  );
  static final RegExp _kDocxBreakRe = RegExp(
    r'<w:br\b[^>]*>',
    caseSensitive: false,
  );

  /// DOCX：只取 `word/document.xml`，段落当换行。
  static String _readDocx(Uint8List bytes) {
    final native = nativeZipExtract(bytes);
    if (native != null) {
      for (final f in native) {
        if (f.name == 'word/document.xml') {
          final xml = _decodeText(f.data)
              .replaceAll(_kDocxParagraphRe, '\n')
              .replaceAll(_kDocxBreakRe, '\n');
          return _stripHtml(xml);
        }
      }
      throw const AttachmentException('这个 DOCX 里没有正文（可能是旧版 .doc）。');
    }

    final Archive ar;
    try {
      ar = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const AttachmentException('这个 DOCX 打不开（压缩包损坏）。');
    }
    ArchiveFile? doc;
    for (final f in ar.files) {
      if (f.name == 'word/document.xml') {
        doc = f;
        break;
      }
    }
    if (doc == null) {
      throw const AttachmentException('这个 DOCX 里没有正文（可能是旧版 .doc）。');
    }
    final xml = _decodeText(doc.content as List<int>)
        .replaceAll(_kDocxParagraphRe, '\n')
        .replaceAll(_kDocxBreakRe, '\n');
    return _stripHtml(xml);
  }

  static final RegExp _kScriptStyleRe = RegExp(
    r'<(script|style)[\s\S]*?</\1>',
    caseSensitive: false,
  );
  static final RegExp _kBrRe = RegExp(r'<br\s*/?>', caseSensitive: false);
  static final RegExp _kBlockEndRe = RegExp(
    r'</(p|div|h[1-6]|li|tr)>',
    caseSensitive: false,
  );
  static final RegExp _kAnyTagRe = RegExp(r'<[^>]+>');
  static final RegExp _kBlankRunRe = RegExp(r'\n{3,}');

  /// 去标签 + 解常见实体。够用就好，不引 HTML 解析器。
  static String _stripHtml(String s) {
    final native = nativeMarkupText(s);
    if (native != null) return native;
    var t = s
        .replaceAll(_kScriptStyleRe, '')
        .replaceAll(_kBrRe, '\n')
        .replaceAll(_kBlockEndRe, '\n')
        .replaceAll(_kAnyTagRe, '');
    const entities = {
      '&nbsp;': ' ',
      '&amp;': '&',
      '&lt;': '<',
      '&gt;': '>',
      '&quot;': '"',
      '&#39;': "'",
      '&apos;': "'",
    };
    entities.forEach((k, v) => t = t.replaceAll(k, v));
    // 三个以上连续空行压成一个
    return t.replaceAll(_kBlankRunRe, '\n\n');
  }
}
