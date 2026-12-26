/// 漫画图片 widget 的构造（v1.25.1）。
///
/// 【为什么抽出来】条漫连读（comicMode==0）的图片是 `fitWidth` 撑满屏宽、
/// **没有缩放手势**，按原图全尺寸解码是纯浪费：一张 1200×1800 的条漫解成
/// RGBA 约 8MB，一屏两三张、缓存 36 张就是几百 MB，滚动时反复解码 / 驱逐
/// 正是「翻漫画卡一下」。这里统一按屏宽档位下采样，视觉零差别。
///
/// 翻页 / 双页模式有 `_Zoomable`（双击放大到 4×），那种场景传 `decodeWidth: null`
/// 保持原图清晰度 —— 放大的时候不能糊。两种模式共用这一个入口，靠参数分流，
/// 也方便单测用同一个 widget 做「有档位 / 无档位」的对照。
///
/// 【v1.29.1 高清开关】低清源（多数盗版站）给的图常常只有 700~900px 宽，
/// 在 1080p 及以上的机器上按屏宽铺满就是「糊」。高清开关打开后，这张图会
/// 先过一道 [upscaleImage]（Lanczos-3 + 轻量锐化，纯 Dart，跑在后台 isolate）
/// 再交给 `Image.memory`。默认**关**：1080×1500 的条漫要 1.7s，不能白烧。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../manga/upscale.dart';
import '../../core/ios27.dart';

/// 构造一张漫画图片。
///
/// [bytes] 与 [file] 二选一。[decodeWidth] 非 null 时按该物理像素宽度解码
/// （条漫连读）；null 时按原图全尺寸解码（翻页 / 双页，供放大）。
///
/// [upscaleTo] 非 null 时走「高清」路径：把图放大到该物理像素宽。
/// 需要 `bytes`（`file:` 的路径不给优化 —— 那要先读盘，收益不抵一次 IO）。
Widget comicPicture({
  Uint8List? bytes,
  File? file,
  required BoxFit fit,
  required bool fillWidth,
  int? decodeWidth,
  int? upscaleTo,
  required Widget Function() errorBuilder,
}) {
  assert((bytes == null) != (file == null), 'bytes 与 file 必须且只能给一个');
  final w = fillWidth ? double.infinity : null;
  Widget eb(BuildContext ctx, Object e, StackTrace? st) => errorBuilder();
  if (file != null) {
    return Image.file(
      file,
      fit: fit,
      width: w,
      cacheWidth: decodeWidth,
      errorBuilder: eb,
    );
  }
  if (upscaleTo != null && upscaleTo > 0) {
    return _UpscaledImage(
      key: ValueKey<String>('${bytes!.hashCode}:$upscaleTo'),
      bytes: bytes,
      targetWidth: upscaleTo,
      fit: fit,
      width: w,
      // [_UpscaledImage] 内部自己去接 `BuildContext` 那一版 `errorBuilder`，
      // 这里只把「怎么出错误态」这个无参回调交进去。
      errorBuilder: errorBuilder,
    );
  }
  return Image.memory(
    bytes!,
    fit: fit,
    width: w,
    cacheWidth: decodeWidth,
    gaplessPlayback: true,
    errorBuilder: eb,
  );
}

/// 进程内超分结果缓存。
///
/// 条漫连读会被 ListView 来回建 / 毁，同一张图重进视野时不能重新跑一遍
/// 500ms 的卷积。key 用「字节对象身份 + 目标宽」，因为 [_UpscaledImage]
/// 的 Key 就是这么算的；字节对象来自 [_imgCache]（读者页里按 url 稳定复用），
/// 所以身份稳定，命中率够高。
///
/// 上限 12 张：一张 2× 的 720×1000 PNG 约 76KB（压缩后），12 张不到 1MB，
/// 相比解码后的 RGBA（2.9MB/张）便宜两个数量级。再多没必要 —— 超分图交给
/// Flutter 的 imageCache 去管解码后的那份。
final _upscaled = <int, Uint8List>{};
const _upscaledMax = 12;

/// 清空超分缓存（切换高清开关时调，避免「关了还看到高清图」）。
void clearUpscaleCache() => _upscaled.clear();

class _UpscaledImage extends StatefulWidget {
  const _UpscaledImage({
    required super.key,
    required this.bytes,
    required this.targetWidth,
    required this.fit,
    required this.width,
    required this.errorBuilder,
  });

  final Uint8List bytes;
  final int targetWidth;
  final BoxFit fit;
  final double? width;
  final Widget Function() errorBuilder;

  @override
  State<_UpscaledImage> createState() => _UpscaledImageState();
}

class _UpscaledImageState extends State<_UpscaledImage> {
  Uint8List? _out;

  int get _key =>
      Object.hash(widget.bytes.hashCode, widget.targetWidth).hashCode;

  @override
  void initState() {
    super.initState();
    _out = _upscaled[_key];
    if (_out == null) unawaited(_run());
  }

  @override
  void didUpdateWidget(_UpscaledImage old) {
    super.didUpdateWidget(old);
    if (old.bytes != widget.bytes || old.targetWidth != widget.targetWidth) {
      _out = _upscaled[_key];
      if (_out == null) unawaited(_run());
    }
  }

  Future<void> _run() async {
    final key = _key;
    try {
      // 用 targetWidth 而不是固定 2× —— 屏宽 1170、原图 900 时只放 1.3×，
      // 像素量是硬 2× 的 42%。upscaleImageReport 内部会夹住 <=4× 上限。
      final rep = await upscaleImageReport(
        widget.bytes,
        targetWidth: widget.targetWidth,
      );
      // 列表回收复用 / 切章时 widget 可能已经换了图，旧结果回来不能盖到新图；
      // 否则会闪一下上一张的高清图。
      if (!mounted || key != _key) return;
      if (rep == null || rep.scale <= 1.0) {
        // 原图本来就够宽 / 解不开：直接显示原图，不缓存
        setState(() {});
        return;
      }
      final b = rep.png;
      // upscaleImage 失败会原样返回，尺寸没变 —— 那种情况下不缓存，
      // 免得「这次网络抖了一下」的结果被记住 12 张。
      if (_upscaled.length >= _upscaledMax) {
        _upscaled.remove(_upscaled.keys.first);
      }
      _upscaled[key] = b;
      setState(() => _out = b);
    } catch (_) {
      // 失败就继续显示原图（_out 保持 null），不额外提示 ——
      // 用户的诉求是「看图」，不是「知道超分失败了」。
      if (mounted && key == _key) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final out = _out;
    if (out == null) {
      // 超分期间先显示原图 —— 不能让用户对着一块空白等 500ms。
      // 换到高清图时 Flutter 的 gaplessPlayback 会原地替换，不闪一下。
      return Stack(
        fit: StackFit.passthrough,
        children: [
          Image.memory(
            widget.bytes,
            fit: widget.fit,
            width: widget.width,
            errorBuilder: (ctx, e, st) => widget.errorBuilder(),
          ),
          // 右下角一个小指示：明确告诉用户「正在变高清」，
          // 而不是看起来像卡了。
          const Positioned(right: 10, bottom: 10, child: _UpscaleBadge()),
        ],
      );
    }
    return Image.memory(
      out,
      fit: widget.fit,
      width: widget.width,
      gaplessPlayback: true,
      errorBuilder: (ctx, e, st) => widget.errorBuilder(),
    );
  }
}

class _UpscaleBadge extends StatelessWidget {
  const _UpscaleBadge();

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: const Color(0x66000000),
          borderRadius: Ios27Radii.radius(Ios27Radii.xs),
        ),
        child: const Text(
          '高清中…',
          style: TextStyle(fontSize: 9, color: Color(0xCCFFFFFF)),
        ),
      ),
    );
  }
}
