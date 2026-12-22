/// 应用内 PDF：原生 `PdfRenderer` 逐页光栅化，Dart 侧只管缓存与翻页。
///
/// 为什么走原生：Flutter 没有内置的 PDF 光栅化，引第三方插件要加 CMake /
/// NDK 工具链（本机没有，见 memory 的硬约束）。AOSP 自带 `PdfRenderer`
/// 够用且零依赖，Kotlin 侧约 90 行（MainActivity 的 `moyue/pdf` 通道）。
///
/// 缓存策略：
/// · 每页 PNG 落在 `files/pdfcache/<书指纹>/<页号>.png`，翻回来不重渲染；
/// · 只保留当前页 ±[kPdfWindow] 页，超出的删掉——一本 300 页的书全存下来
///   是几百 MB，手机受不了。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'atomic_io.dart';
import 'native.dart';

/// 整本 PDF 的版式信息。
class PdfDoc {
  final int pageCount;

  /// 第一页的逻辑宽度与高度（pt），用来定翻页比例，不做内容缩放。
  final double width;
  final double height;

  /// 原生侧会话代次：`open` 时分配，`close` 带上它做归属校验，
  /// 避免旧页面退出时把已经打开的另一本文档关掉。
  final int session;

  /// 文件内容签名（原生侧 `mtime-length`）：同一路径被替换成新文件后与旧值
  /// 不同，用来丢弃旧页图缓存；旧通道 / 原生未返回时为空串，走兼容旧行为。
  final String fileStamp;

  const PdfDoc({
    required this.pageCount,
    required this.width,
    required this.height,
    this.session = 0,
    this.fileStamp = '',
  });

  double get aspectRatio => height <= 0 ? 1.414 : width / height;
}

/// 前后各预渲染几页。翻页方向不确定，两边都给同样预算最省事。
const int kPdfWindow = 2;

class PdfBridge {
  PdfBridge._();

  static const _ch = MethodChannel('moyue/pdf');

  /// 打开一次（原生侧保持 renderer 常驻），返回页数与尺寸。
  static Future<PdfDoc> open(String path) async {
    final r = await _ch.invokeMapMethod<String, dynamic>('open', {
      'path': path,
    });
    if (r == null) throw const FormatException('PDF 打不开');
    return PdfDoc(
      pageCount: (r['pageCount'] as int?) ?? 0,
      width: (r['width'] as num?)?.toDouble() ?? 595,
      height: (r['height'] as num?)?.toDouble() ?? 842,
      session: (r['session'] as int?) ?? 0,
      fileStamp: (r['stamp'] as String?) ?? '',
    );
  }

  /// 渲染一页，返回 PNG 字节。宽度按阅读区宽 × dpr 传进来。
  static Future<Uint8List> page(int index, {required int width}) async {
    final bytes = await _ch.invokeMethod<Uint8List>('page', {
      'index': index,
      'width': width,
    });
    if (bytes == null || bytes.isEmpty) {
      throw FormatException('第 ${index + 1} 页渲染失败');
    }
    return bytes;
  }

  /// 关闭当前 renderer。[session] 为打开时拿到的代次：带上后原生侧只在
  /// 仍是同一文档时才真关，避免旧页面 dispose 关掉已经打开的另一本。
  static Future<void> close({int? session}) async {
    try {
      final args = <String, dynamic>{};
      if (session != null) args['session'] = session;
      await _ch.invokeMethod<bool>('close', args);
    } on PlatformException {
      // 关不上也不影响：下次 open 会先 close 一次。
    }
  }
}

/// 一页的磁盘缓存：书指纹目录下 `<页号>_w<宽度>_s<签名>.png`。
///
/// 宽度进文件名：旋转 / 缩放后渲染宽度变了，旧宽度出的图不会被读到，
/// 不拿错误画质的旧图凑数；旧宽度的孤儿文件由 trim 清掉。
///
/// 签名（stamp）进文件名：同一路径被替换成新文件后，签名不同，旧文件的
/// 页图不会被读到；旧签名 / 旧宽度 / 老格式文件由一次 trim 清掉。签名为空
/// （旧通道或原生未返回）时退化为 `<页号>_w<宽度>.png` 老格式，保持兼容。
class PdfPageCache {
  final String bookKey;

  /// 当前文件签名；可在重开 / 换文件后通过 [setStamp] 或方法参数更新。
  String fileStamp;
  Directory? _dir;

  PdfPageCache(this.bookKey, {this.fileStamp = ''});

  /// 重开 / 换文件后换上新签名。目录归属不变（同一书指纹目录）。
  void setStamp(String stamp) => fileStamp = stamp;

  Future<Directory> dir() async {
    final cached = _dir;
    if (cached != null) return cached;
    final base = await Native.filesDir();
    final d = Directory('$base/pdfcache/$bookKey');
    if (!await d.exists()) await d.create(recursive: true);
    _dir = d;
    return d;
  }

  File _fileOf(Directory d, int index, int width) {
    final suffix = fileStamp.isEmpty ? '' : '_s$fileStamp';
    return File('${d.path}/${index}_w$width$suffix.png');
  }

  /// 读缓存；没有、宽度或签名不匹配就返回 null（调用方去渲染）。
  Future<Uint8List?> read(
    int index, {
    required int width,
    String? stamp,
  }) async {
    if (stamp != null) fileStamp = stamp;
    final f = _fileOf(await dir(), index, width);
    if (!await f.exists()) return null;
    try {
      return await f.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<void> write(
    int index,
    Uint8List bytes, {
    required int width,
    String? stamp,
  }) async {
    if (stamp != null) fileStamp = stamp;
    final f = _fileOf(await dir(), index, width);
    // 先写临时文件再 rename：渲染中途被杀不会留下半张图。
    await atomicWriteBytes(f, bytes);
  }

  static final _reNew = RegExp(r'^(\d+)_w(\d+)_s(.+)\.png$');
  static final _reWidth = RegExp(r'^(\d+)_w(\d+)\.png$');
  static final _rePlain = RegExp(r'^(\d+)\.png$');

  /// 只保留 [keep] 集合内、当前宽度与当前签名的页，其余删掉（按最新视口
  /// 一次合并 trim）。旧签名、旧宽度、老格式（`7_w1000.png` / `7.png`）
  /// 一并清掉。
  Future<void> trimPages(
    Set<int> keep, {
    required int width,
    String? stamp,
  }) async {
    if (stamp != null) fileStamp = stamp;
    final d = await dir();
    try {
      await for (final e in d.list()) {
        if (e is! File) continue;
        final name = e.uri.pathSegments.last;
        int? page;
        int? fileWidth;
        String? fileStamp;

        final mn = _reNew.firstMatch(name);
        if (mn != null) {
          page = int.tryParse(mn.group(1)!);
          fileWidth = int.tryParse(mn.group(2)!);
          fileStamp = mn.group(3);
        } else {
          final mo = _reWidth.firstMatch(name);
          if (mo != null) {
            page = int.tryParse(mo.group(1)!);
            fileWidth = int.tryParse(mo.group(2)!);
          } else {
            final moo = _rePlain.firstMatch(name);
            if (moo != null) page = int.tryParse(moo.group(1)!);
          }
        }
        if (page == null) continue;

        // 老格式（无宽度，如 `7.png`）一律视为过期；当前有签名时，老宽度格式
        // （`7_w1000.png`）也属于旧文件身份，一并清掉。
        final staleWidth = fileWidth != null && fileWidth != width;
        final legacyNoWidth = fileWidth == null;
        final legacyFormat = fileStamp == null &&
            fileWidth != null &&
            this.fileStamp.isNotEmpty;
        final staleStamp = fileStamp != null &&
            this.fileStamp.isNotEmpty &&
            fileStamp != this.fileStamp;

        if (!keep.contains(page) ||
            staleWidth ||
            legacyNoWidth ||
            legacyFormat ||
            staleStamp) {
          try {
            await e.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// 书被移出书架时整本清掉。
  Future<void> clear() async {
    try {
      final d = await dir();
      if (await d.exists()) await d.delete(recursive: true);
      _dir = null;
    } catch (_) {}
  }
}
