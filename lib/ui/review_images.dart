/// 书评图片：容错加载 + 全屏可缩放查看。
library;


import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/review_models.dart';
import 'ios27/icons.dart';
import 'ios27/tablet.dart';
import 'widgets.dart';

/// 不同平台的图片请求 Referer；图片 CDN 有防盗链，缺 Referer 会 403。
String reviewRefererFor(ReviewPlatform p) {
  switch (p) {
    case ReviewPlatform.qimao:
      return 'https://www.qimao.com/';
    case ReviewPlatform.renren:
      return 'https://www.renrenshuku.com/';
    case ReviewPlatform.fanqie:
    case ReviewPlatform.other:
      return 'https://fanqienovel.com/';
  }
}

const String _kImageUa =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

/// 把接口返回的图片地址整理成可直接请求的绝对 URL。
String normalizeReviewImageUrl(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return '';
  if (s.contains('\\/')) s = s.replaceAll('\\/', '/');
  if (s.startsWith('//')) return 'https:$s';
  if (s.startsWith('http://')) return 'https://${s.substring(7)}';
  if (s.startsWith('https://')) return s;
  if (s.startsWith('/')) return 'https://fanqienovel.com$s';
  return s;
}

Map<String, String> _headersFor(String referer) => <String, String>{
  'User-Agent': _kImageUa,
  'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
  'Referer': referer.trim().isEmpty ? 'https://fanqienovel.com/' : referer.trim(),
};

/// 单张书评图：先带 Referer/UA 请求，失败后自动去头重试一次，再失败显示占位。
class ReviewImage extends StatefulWidget {
  const ReviewImage({
    super.key,
    required this.url,
    required this.referer,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
  });

  final String url;
  final String referer;
  final BoxFit fit;
  final double? width;
  final double? height;

  @override
  State<ReviewImage> createState() => _ReviewImageState();
}

class _ReviewImageState extends State<ReviewImage> {
  int _attempt = 0;
  String _url = '';

  @override
  void initState() {
    super.initState();
    _url = normalizeReviewImageUrl(widget.url);
  }

  @override
  void didUpdateWidget(covariant ReviewImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _url = normalizeReviewImageUrl(widget.url);
      _attempt = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    if (_url.isEmpty) return _broken();
    return Image.network(
      _url,
      key: ValueKey<String>('$_url|$_attempt'),
      fit: widget.fit,
      width: widget.width,
      height: widget.height,
      headers: _attempt == 0 ? _headersFor(widget.referer) : null,
      loadingBuilder: (context, child, progress) {
        if (progress == null) return child;
        return Container(
          color: AppColors.surfaceAlt,
          alignment: Alignment.center,
          child: const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 1.6),
          ),
        );
      },
      errorBuilder: (context, error, stack) {
        if (_attempt == 0) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _attempt == 0) {
              setState(() => _attempt = 1);
            }
          });
        }
        return _broken();
      },
    );
  }

  Widget _broken() => Container(
    color: AppColors.surfaceAlt,
    alignment: Alignment.center,
    child: Icon(
      IosIcons.broken_image_outlined,
      size: 18,
      color: AppColors.inkFaint,
    ),
  );
}

/// 书评图缩略图网格：最多显示 [max] 张，多出的在最后一张上标 +N，点击全屏可缩放。
class ReviewImageGrid extends StatelessWidget {
  const ReviewImageGrid({
    super.key,
    required this.urls,
    this.referer = '',
    this.max = 3,
    this.size = 76,
  });

  final List<String> urls;
  final String referer;
  final int max;
  final double size;

  @override
  Widget build(BuildContext context) {
    final clean = <String>[];
    for (final u in urls) {
      final n = normalizeReviewImageUrl(u);
      if (n.isNotEmpty && !clean.contains(n)) clean.add(n);
    }
    if (clean.isEmpty) return const SizedBox.shrink();
    final shown = clean.take(max).toList();
    final more = clean.length - shown.length;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (var i = 0; i < shown.length; i++)
          Pressable(
            scale: 0.96,
            onTap: () => openReviewImageViewer(
              context,
              urls: clean,
              initialIndex: i,
              referer: referer,
            ),
            child: ClipRRect(
              borderRadius: Ios27Radii.radius(Ios27Radii.xs),
              child: SizedBox(
                width: size,
                height: size,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ReviewImage(
                      url: shown[i],
                      referer: referer,
                      fit: BoxFit.cover,
                    ),
                    if (more > 0 && i == shown.length - 1)
                      Container(
                        color: Colors.black.withValues(alpha: 0.48),
                        alignment: Alignment.center,
                        child: Text(
                          '+$more',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 打开全屏图片查看器（左右翻页、双指缩放、双击放大）。
Future<void> openReviewImageViewer(
  BuildContext context, {
  required List<String> urls,
  int initialIndex = 0,
  String referer = '',
}) {
  final clean = <String>[];
  for (final u in urls) {
    final n = normalizeReviewImageUrl(u);
    if (n.isNotEmpty) clean.add(n);
  }
  if (clean.isEmpty) return Future.value();
  final index = initialIndex.clamp(0, clean.length - 1);
  return Navigator.of(context).push(
    PageRouteBuilder<void>(
      opaque: true,
      barrierColor: Colors.black,
      transitionDuration: const Duration(milliseconds: 180),
      reverseTransitionDuration: const Duration(milliseconds: 160),
      pageBuilder: (_, _, _) => ReviewImageViewer(
        urls: clean,
        initialIndex: index,
        referer: referer,
      ),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    ),
  );
}

class ReviewImageViewer extends StatefulWidget {
  const ReviewImageViewer({
    super.key,
    required this.urls,
    this.initialIndex = 0,
    this.referer = '',
  });

  final List<String> urls;
  final int initialIndex;
  final String referer;

  @override
  State<ReviewImageViewer> createState() => _ReviewImageViewerState();
}

class _ReviewImageViewerState extends State<ReviewImageViewer> {
  late final PageController _pc;
  late int _index;
  final Set<int> _pointers = <int>{};

  /// 双指落下（>=2 指针）或当前页已放大时锁住 PageView 横滑翻页，
  /// 否则 PageView 的水平拖动会和 InteractiveViewer 的捏合缩放抢手势，
  /// 表现为「捏合时图片被翻走 / 缩不进去」。抬手且回 1× 后恢复翻页。
  bool _multiTouch = false;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex;
    _pc = PageController(initialPage: _index);
  }

  @override
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  void _onPointerDown(PointerDownEvent e) {
    _pointers.add(e.pointer);
    if (_pointers.length >= 2 && !_multiTouch) {
      setState(() => _multiTouch = true);
    }
  }

  void _onPointerEnd(PointerEvent e) {
    if (_pointers.remove(e.pointer) && _pointers.length < 2 && _multiTouch) {
      setState(() => _multiTouch = false);
    }
  }

  void _onZoomChanged(bool z) {
    if (z != _zoomed && mounted) setState(() => _zoomed = z);
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.urls.length;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: _onPointerDown,
            onPointerUp: _onPointerEnd,
            onPointerCancel: _onPointerEnd,
            child: PageView.builder(
              controller: _pc,
              physics: (_multiTouch || _zoomed)
                  ? const NeverScrollableScrollPhysics()
                  : const BouncingScrollPhysics(),
              itemCount: n,
              onPageChanged: (i) {
                setState(() {
                  _index = i;
                  _zoomed = false;
                });
              },
              itemBuilder: (_, i) => _ReviewZoomPage(
                key: ValueKey<int>(i),
                url: widget.urls[i],
                referer: widget.referer,
                onZoomChanged: _onZoomChanged,
              ),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                children: [
                  NavClose(color: Colors.white),
                  const Spacer(),
                  if (n > 1)
                    Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: Text(
                        '${_index + 1} / $n',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (n > 1)
            Positioned(
              left: 0,
              right: 0,
              bottom: 26,
              child: SafeArea(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < n && i < 8; i++)
                      Container(
                        width: i == _index ? 16 : 6,
                        height: 6,
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        decoration: BoxDecoration(
                          color: i == _index
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.4),
                          borderRadius: Ios27Radii.radius(Ios27Radii.xs),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 查看器里的单页：独立 TransformationController + 双指捏合（1×～5×）/
/// 双击 2.4× 切换，缩放后手势交给 InteractiveViewer 拖动平移。
class _ReviewZoomPage extends StatefulWidget {
  const _ReviewZoomPage({
    super.key,
    required this.url,
    required this.referer,
    required this.onZoomChanged,
  });

  final String url;
  final String referer;
  final ValueChanged<bool> onZoomChanged;

  @override
  State<_ReviewZoomPage> createState() => _ReviewZoomPageState();
}

class _ReviewZoomPageState extends State<_ReviewZoomPage> {
  final TransformationController _tc = TransformationController();
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _tc.addListener(_onTransform);
  }

  @override
  void dispose() {
    _tc.removeListener(_onTransform);
    _tc.dispose();
    super.dispose();
  }

  void _onTransform() {
    final z = _tc.value.getMaxScaleOnAxis() > 1.02;
    if (z != _zoomed) {
      _zoomed = z;
      widget.onZoomChanged(z);
      if (mounted) setState(() {});
    }
  }

  void _toggleZoom() {
    if (_tc.value.getMaxScaleOnAxis() > 1.02) {
      _tc.value = Matrix4.identity();
    } else {
      _tc.value = Matrix4.identity()..scaleByDouble(2.4, 2.4, 1.0, 1.0);
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onDoubleTap: _toggleZoom,
      child: InteractiveViewer(
        transformationController: _tc,
        minScale: 1,
        maxScale: 5,
        clipBehavior: Clip.none,
        panEnabled: _zoomed,
        child: Center(
          child: ReviewImage(
            url: widget.url,
            referer: widget.referer,
            fit: BoxFit.contain,
          ),
        ),
      ),
    );
  }
}