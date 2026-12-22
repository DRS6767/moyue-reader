/// 只读图片「头部」拿宽高比，不解像素。
///
/// 背景（C5 卡）：混排插图与条漫在放进列表之前就要确定高度，否则
/// 「占位高度 → 真实高度」那一下会把下面的内容整体推走。旧做法有两种：
///   - 混排插图：`readAsBytes()` 读整份压缩文件，再 `instantiateImageCodec`
///     解一张 32px 小图首帧拿宽高（真解码）；
///   - 条漫：读整份字节后走 `ImageDescriptor.encoded`（不解像素，但仍要
///     把整份压缩字节搬进 `ImmutableBuffer`）。
///
/// 这里先用纯 Dart 解析 PNG / JPEG / GIF / WebP 的头部，只需要前若干 KB
/// 就能拿到宽高比；解析不出（罕见格式 / 损坏段）再回退到原有通道，保证
/// 正确性不降。[imageAspectCounters] 记录每条路径走了多少次、读了多少字节，
/// 用来证明头解析路径没有再走完整解码。
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

/// 头解析能拿到的尺寸。
class ImageSize {
  const ImageSize(this.width, this.height);

  final int width;
  final int height;

  /// 宽 / 高（宽高比），非法尺寸返回 0。
  double get aspect => (width > 0 && height > 0) ? width / height : 0.0;
}

/// 各路径计数（进程内，测试可重置后断言）。
///
/// - [filesRead]：尝试从文件读头的次数；
/// - [headerBytesRead]：头路径实际读到的字节总数；
/// - [headerHit]：纯头解析成功；
/// - [headerMiss]：头没解析出来，走了回退；
/// - [descriptorFallback]：回退到 `ImageDescriptor.encoded`；
/// - [decodeFallback]：回退到 descriptor 也失败；
/// - [decodeCalls]：最后兜底真解码（`instantiateImageCodec` + 首帧）次数。
class ImageAspectCounters {
  int filesRead = 0;
  int headerBytesRead = 0;
  int headerHit = 0;
  int headerMiss = 0;
  int descriptorFallback = 0;
  int decodeFallback = 0;
  int decodeCalls = 0;

  void reset() {
    filesRead = 0;
    headerBytesRead = 0;
    headerHit = 0;
    headerMiss = 0;
    descriptorFallback = 0;
    decodeFallback = 0;
    decodeCalls = 0;
  }
}

/// 全局计数单例。
final ImageAspectCounters imageAspectCounters = ImageAspectCounters();

/// 读文件头时最多读取的字节数。
///
/// JPEG 的 SOF 段可能排在若干 APP / 量化段之后，给 64KB 上限足够覆盖；
/// 超长图头也不会把整份压缩文件读进内存。
const int kImageHeaderLimit = 64 * 1024;

/// 同步解析图片头。认得出格式且尺寸合法返回 [ImageSize]，否则返回 null
/// （调用方按回退路径处理）。纯函数，不碰解码器、不分配原生缓冲。
ImageSize? imageSizeFromBytes(List<int> b) {
  if (b.length < 4) return null;
  return _png(b) ?? _gif(b) ?? _jpeg(b) ?? _webp(b);
}

/// 宽高比便捷封装：拿不到返回 null。
double? imageAspectFromBytes(List<int> b) {
  final s = imageSizeFromBytes(b);
  if (s == null) return null;
  final a = s.aspect;
  return (a.isFinite && a > 0) ? a : null;
}

ImageSize? _png(List<int> b) {
  // PNG 签名 89 50 4E 47 0D 0A 1A 0A；IHDR 紧跟在 8 字节签名之后：
  // 长度(4) 类型(4, "IHDR") 宽(4 BE) 高(4 BE)。
  const sig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (b.length < 24) return null;
  for (var i = 0; i < 8; i++) {
    if (b[i] != sig[i]) return null;
  }
  final w = (b[16] << 24) | (b[17] << 16) | (b[18] << 8) | b[19];
  final h = (b[20] << 24) | (b[21] << 16) | (b[22] << 8) | b[23];
  if (w <= 0 || h <= 0) return null;
  return ImageSize(w, h);
}

ImageSize? _gif(List<int> b) {
  // GIF87a / GIF89a：宽、高各为 2 字节小端，偏移 6 / 8。
  if (b.length < 10) return null;
  if (b[0] != 0x47 || b[1] != 0x49 || b[2] != 0x46 || b[3] != 0x38) {
    return null;
  }
  final w = b[6] | (b[7] << 8);
  final h = b[8] | (b[9] << 8);
  if (w <= 0 || h <= 0) return null;
  return ImageSize(w, h);
}

ImageSize? _jpeg(List<int> b) {
  if (b.length < 4 || b[0] != 0xFF || b[1] != 0xD8) return null;
  var i = 2;
  while (i + 1 < b.length) {
    if (b[i] != 0xFF) return null;
    i++;
    if (i >= b.length) return null;
    final marker = b[i];
    i++;
    // 独立标记（SOI/EOI/RSTn）不带段，直接继续。
    if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD9)) continue;
    if (i + 1 >= b.length) return null;
    final len = (b[i] << 8) | b[i + 1];
    if (len < 2) return null;
    final isSof =
        marker == 0xC0 ||
        marker == 0xC1 ||
        marker == 0xC2 ||
        marker == 0xC3 ||
        marker == 0xC5 ||
        marker == 0xC6 ||
        marker == 0xC7 ||
        marker == 0xC9 ||
        marker == 0xCA ||
        marker == 0xCB ||
        marker == 0xCD ||
        marker == 0xCE ||
        marker == 0xCF;
    if (isSof) {
      // 段内：长度(2) 精度(1) 高(2 BE) 宽(2 BE)。
      final hOff = i + 3;
      if (hOff + 4 > b.length) return null;
      final h = (b[hOff] << 8) | b[hOff + 1];
      final w = (b[hOff + 2] << 8) | b[hOff + 3];
      if (w <= 0 || h <= 0) return null;
      return ImageSize(w, h);
    }
    if (i + len > b.length) return null;
    i += len;
  }
  return null;
}

ImageSize? _webp(List<int> b) {
  if (b.length < 16) return null;
  if (b[0] != 0x52 || b[1] != 0x49 || b[2] != 0x46 || b[3] != 0x46) {
    return null;
  }
  if (b[8] != 0x57 || b[9] != 0x45 || b[10] != 0x42 || b[11] != 0x50) {
    return null;
  }
  final fourcc = String.fromCharCodes(b.sublist(12, 16));
  // RIFF(4)+size(4)+WEBP(4)+fourcc(4)+chunkSize(4) = 20；
  // 以前 base 写成 16，把 chunkSize 当成了负载起点，读到的宽高是块长度
  // 和压缩数据，WebP（禁漫常见）会被算成极窄的宽高比 → 图被压成细长条。
  const base = 20;
  if (fourcc == 'VP8X') {
    // 负载：flags(1) reserved(3)，宽/高各 24-bit 小端（存储值 +1）。
    if (b.length < base + 10) return null;
    final w = b[base + 4] | (b[base + 5] << 8) | (b[base + 6] << 16);
    final h = b[base + 7] | (b[base + 8] << 8) | (b[base + 9] << 16);
    if (w <= 0 || h <= 0) return null;
    return ImageSize(w + 1, h + 1);
  }
  if (fourcc == 'VP8L') {
    if (b.length < base + 5 || b[base] != 0x2F) return null;
    final w = (((b[base + 2] & 0x3F) << 8) | b[base + 1]) & 0x3FFF;
    final h =
        (((b[base + 4] & 0x0F) << 10) |
            (b[base + 3] << 2) |
            (b[base + 2] >> 6)) &
        0x3FFF;
    return ImageSize(w + 1, h + 1);
  }
  if (fourcc == 'VP8 ') {
    // 负载：帧标签(3) + 同步码 9D 01 2A(3) + 宽/高各 2 字节小端（14 位，值 +1）。
    if (b.length < base + 10) return null;
    if (b[base + 3] != 0x9D || b[base + 4] != 0x01 || b[base + 5] != 0x2A) {
      return null;
    }
    final w = (b[base + 6] | (b[base + 7] << 8)) & 0x3FFF;
    final h = (b[base + 8] | (b[base + 9] << 8)) & 0x3FFF;
    return ImageSize(w + 1, h + 1);
  }
  return null;
}

/// 从已在内存的压缩字节取宽高比：先头解析，失败再回退。
///
/// 回退顺序：`ImageDescriptor.encoded`（原生读头，不解像素）→
/// `instantiateImageCodec` 真解码首帧（最后兜底，计数到 [ImageAspectCounters.decodeCalls]）。
Future<double?> aspectFromCompressedBytes(Uint8List bytes) async {
  final head = imageAspectFromBytes(bytes);
  if (head != null) return head;

  ui.ImmutableBuffer? buf;
  ui.ImageDescriptor? desc;
  try {
    buf = await ui.ImmutableBuffer.fromUint8List(bytes);
    desc = await ui.ImageDescriptor.encoded(buf);
    final a = desc.width / desc.height;
    imageAspectCounters.descriptorFallback++;
    return (a.isFinite && a > 0) ? a : null;
  } catch (_) {
    imageAspectCounters.decodeFallback++;
  } finally {
    desc?.dispose();
    buf?.dispose();
  }

  // 最后兜底：真解一张小图首帧拿尺寸。只在头解析与 descriptor 都认不出时走到。
  ui.Codec? codec;
  ui.FrameInfo? frame;
  try {
    codec = await ui.instantiateImageCodec(bytes, targetWidth: 32);
    frame = await codec.getNextFrame();
    final w = frame.image.width;
    final h = frame.image.height;
    imageAspectCounters.decodeCalls++;
    if (w <= 0 || h <= 0) return null;
    return w / h;
  } catch (_) {
    imageAspectCounters.decodeFallback++;
    return null;
  } finally {
    frame?.image.dispose();
    codec?.dispose();
  }
}

/// 从本地文件取宽高比：只读前 [headerLimit] 字节解析头；
/// 头解析不出来再读整份字节走 [aspectFromCompressedBytes] 回退。
///
/// 任何异常都吞掉返回 null，不抛到 UI 层（与旧 `_readAspect` 行为一致）。
Future<double?> readAspectFromFile(
  File f, {
  int headerLimit = kImageHeaderLimit,
}) async {
  imageAspectCounters.filesRead++;
  RandomAccessFile? ra;
  try {
    ra = await f.open();
    final head = await ra.read(headerLimit);
    imageAspectCounters.headerBytesRead += head.length;
    final size = imageSizeFromBytes(head);
    if (size != null) {
      imageAspectCounters.headerHit++;
      return size.aspect;
    }
    imageAspectCounters.headerMiss++;
    await ra.close();
    ra = null;
    final bytes = await f.readAsBytes();
    final fallback = await aspectFromCompressedBytes(bytes);
    return fallback;
  } catch (_) {
    return null;
  } finally {
    if (ra != null) {
      try {
        await ra.close();
      } catch (_) {}
    }
  }
}
