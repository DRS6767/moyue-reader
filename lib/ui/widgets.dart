/// 通用组件：按压反馈、入场动画、封面、按钮
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../core/haptics.dart';
import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import '../data/cover_store.dart';
import '../data/cover_thumb_native.dart';
import '../data/models.dart';
import 'cover_flow_gate.dart';
import 'cover_paint_memo.dart';
import 'ios27/components.dart';
import 'ios27/icons.dart';
import 'motion/hero_occlusion.dart';
import 'motion/stagger.dart';

/// 按压缩放：pointer-down 立刻响应，临界阻尼弹簧可随时中断/反向。
///
/// 保留原来的 `scale` 参数（老调用点传 0.95 / 0.985 / 0.995 都照旧生效），
/// 实现换成 [IosPressable] 的弹簧，全应用按压手感只有一处事实来源。
class Pressable extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;

  /// 点按触感档位（见 `core/haptics.dart`）；null = 不震动（默认，列表项用）。
  final HapticLevel? haptic;

  const Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.scale = 0.97,
    this.haptic,
  });

  @override
  Widget build(BuildContext context) => IosPressable(
    onTap: onTap,
    onLongPress: onLongPress,
    pressedScale: scale,
    haptic: haptic,
    child: child,
  );
}

/// 入场：极轻的 opacity + 上移，iOS 系统曲线，不做爆炸式交错。
///
/// 【v1.32.0】改走统一的错峰入场（`motion/stagger.dart`）。
///
/// 以前这里是自己写的 `TweenAnimationBuilder`（淡入 + 6dp 上移，30ms 步长、
/// 5 项封顶）。现在换成 [StaggerItem]：位移 / 缩放幅度、步长、曲线全部读
/// `AppleMotion` 的令牌，并且尊重系统的「减弱动态效果」。
///
/// `track: false`：老调用点里同一个页面有好几张列表、下标会撞车、也没法给
/// 每张列表起分组名，所以不记「已播过」，保持原来「每个元素实例播一次」
/// 的行为。
class EnterIn extends StatelessWidget {
  final Widget child;
  final int index;
  const EnterIn({super.key, required this.child, this.index = 0});

  @override
  Widget build(BuildContext context) =>
      StaggerItem(index: index, track: false, child: child);
}

/// 封面：命中内存字节后**按顺序一张张**出图，否则后台取字节。
///
/// 【v1.26.5 排队出图】用户口径：「书架图片可以一张张的加载，加载的慢也可以，
/// 但是要有顺序一张张加载，不要一下子全部加载出来。」所以出图走
/// [CoverFlowGate] 的排队制：一次只出一张，按 [order]（列表下标 = 视觉
/// 顺序）放行。内存命中也不例外 —— 冷启动 `warmFromDisk` 把整架封面搬进
/// 内存，若命中即 setState，一帧里会冒出几十张 `Image`。
///
/// 【v1.26.0 保留的部分】按格子宽度用**固定低档** `cacheWidth` 解一张，
/// 命中 imageCache 直接出图；冷启动的字节预热交给 `CoverStore.warmFromDisk()`
/// 在启动阶段一次做完。视觉（圆角、淡入、Hero 飞行）全部保留。
class Cover extends StatefulWidget {
  final String url;
  final String title;
  final double width;
  final double height;
  final String? referer;
  final double? radius;
  final double? cellWidth;

  /// 该封面在列表里的位置（下标）。出图顺序按它升序 —— 即视觉顺序。
  ///
  /// 不传（默认 0）时退化成「按领票顺序」，也就是「按 build 顺序」。
  final int order;

  /// 【v1.30.5】跳过出图队列：首帧就用已命中的字节上屏，不再等票。
  ///
  /// 只给**独占大图**用（详情页 / 漫画详情页顶部那张）。理由：Hero 落地
  /// 那一帧才第一次 build 目标侧的 `Cover`，而 [CoverFlowGate] 是「一次只
  /// 出一张」——落地瞬间若别的格子正占着名额，这张就得排队，屏幕上先是
  /// 灰底占位 + 首字，几帧后图才顶上来，用户看到的就是「已经到了，又闪一下」。
  /// 详情页只有这一张封面，不存在「一帧几十张」的问题，跳过队列没有副作用。
  final bool immediate;

  const Cover({
    super.key,
    required this.url,
    required this.title,
    this.width = 72,
    this.height = 100,
    this.referer,
    this.radius,
    this.cellWidth,
    this.order = 0,
    this.immediate = false,
  });

  static void evict(Iterable<String> urls) => CoverStore.instance.evict(urls);
  static void evictAll() => CoverStore.instance.evictAll();

  /// 只给测试用：把「已出过图」的记账清掉（见 [CoverPaintMemo]）。
  static void resetPaintedOnce() => CoverPaintMemo.clear();

  @override
  State<Cover> createState() => _CoverState();
}

class _CoverState extends State<Cover> {
  Uint8List? _bytes;
  bool _missed = false;
  String? _loading;
  CoverTicket? _ticket;
  Timer? _loadTimer;
  Completer<Uint8List?>? _loadCompleter;
  int _loadSeq = 0;

  String get _u => widget.url.trim();

  @override
  void initState() {
    super.initState();
    final u = _u;
    if (widget.immediate) {
      final hit =
          CoverStore.instance.peekThumb(u) ?? CoverStore.instance.peek(u);
      if (hit != null) {
        _bytes = hit;
        return;
      }
      _loadImmediate(u);
      return;
    }
    if (u.isEmpty) return;
    // 已经画过这张图（滚回来 / Hero 落地 / 页面重建）：直接上屏，不再排队。
    if (CoverPaintMemo.has(u)) {
      final hit =
          CoverStore.instance.peekThumb(u) ?? CoverStore.instance.peek(u);
      if (hit != null) {
        _bytes = hit;
        return;
      }
    }
    _open();
  }

  @override
  void didUpdateWidget(covariant Cover old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url || old.order != widget.order) {
      _missed = false;
      _loading = null;
      _cancelPendingLoad();
      _dropTicket();
      final u = _u;
      if (u.isEmpty) return;
      if (widget.immediate) {
        final hit =
            CoverStore.instance.peekThumb(u) ?? CoverStore.instance.peek(u);
        if (hit != null) {
          setState(() {
            _bytes = hit;
            _missed = false;
          });
        } else {
          _loadImmediate(u);
        }
        return;
      }
      if (CoverPaintMemo.has(u)) {
        final hit =
            CoverStore.instance.peekThumb(u) ?? CoverStore.instance.peek(u);
        if (hit != null) {
          setState(() {
            _bytes = hit;
            _missed = false;
          });
          return;
        }
      }
      _open();
    }
  }

  @override
  void dispose() {
    _cancelPendingLoad();
    _dropTicket();
    super.dispose();
  }

  void _cancelPendingLoad() {
    _loadSeq++;
    _loading = null;
    _loadTimer?.cancel();
    _loadTimer = null;
    final c = _loadCompleter;
    _loadCompleter = null;
    if (c != null && !c.isCompleted) c.complete(null);
  }

  void _dropTicket() {
    final t = _ticket;
    _ticket = null;
    CoverFlowGate.abandon(t);
  }

  /// 领票并请求放行；真正取字节要等闸门按顺序点到这一张。
  void _open() {
    final u = _u;
    if (u.isEmpty) return;
    final t = CoverFlowGate.join(order: widget.order);
    _ticket = t;
    CoverFlowGate.request(t);
    unawaited(_afterTurn(t, u));
  }

  Future<void> _afterTurn(CoverTicket t, String u) async {
    await CoverFlowGate.turn(t);
    if (!mounted || _u != u || t.done) return;
    final hit = CoverStore.instance.peekThumb(u) ?? CoverStore.instance.peek(u);
    if (hit != null) {
      _paint(u, hit);
      return;
    }
    await _loadSerial(u, t);
  }

  void _paint(String u, Uint8List b) {
    if (!mounted || _u != u) return;
    _loading = null;
    CoverPaintMemo.mark(u);
    setState(() {
      _bytes = b;
      _missed = false;
    });
  }

  Future<void> _loadSerial(String u, CoverTicket t) async {
    if (identical(_loading, u)) return;
    final seq = ++_loadSeq;
    _loading = u;
    final c = Completer<Uint8List?>();
    _loadCompleter = c;
    _loadTimer = Timer(const Duration(seconds: 12), () {
      if (!c.isCompleted) c.complete(null);
    });
    unawaited(
      CoverStore.instance
          .load(u, referer: widget.referer)
          .then(
            (v) {
              if (!c.isCompleted) c.complete(v);
            },
            onError: (_) {
              if (!c.isCompleted) c.complete(null);
            },
          ),
    );
    final b = await c.future;
    // 被 didUpdateWidget / dispose 取消：新轮次已经接管字段与票据，
    // 旧轮次不能清掉新轮次的 loading / timer，更不能释放新票据。
    if (seq != _loadSeq) return;
    _loadTimer?.cancel();
    _loadTimer = null;
    if (identical(_loadCompleter, c)) _loadCompleter = null;
    if (!mounted || _u != u) return;
    _loading = null;
    if (b != null && b.isNotEmpty) {
      var display = CoverStore.instance.peekThumb(u);
      if (display == null) {
        final made = await makeCoverThumb(b);
        if (seq != _loadSeq || !mounted || _u != u) return;
        if (made != null &&
            made.length > 4 &&
            made[0] == 0xFF &&
            made[1] == 0xD8) {
          CoverStore.instance.putThumb(u, made);
          display = made;
        } else {
          display = b;
        }
      }
      _paint(u, display);
      return;
    }
    if (_bytes == null) {
      setState(() => _missed = true);
    }
    if (identical(_ticket, t)) {
      _ticket = null;
      CoverFlowGate.release(t);
    }
  }

  void _loadImmediate(String u) {
    if (u.isEmpty || identical(_loading, u)) return;
    _loading = u;
    unawaited(() async {
      Uint8List? b;
      try {
        b = await CoverStore.instance.load(u, referer: widget.referer);
      } catch (_) {
        b = null;
      }
      if (!mounted || _u != u) return;
      _loading = null;
      if (b != null && b.isNotEmpty) {
        _paint(u, b);
      } else if (_bytes == null) {
        setState(() => _missed = true);
      }
    }());
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final r =
        widget.radius ??
        AppleSquircle.radiusFor(widget.width.isFinite ? widget.width : 72.0);
    final hasUrl = widget.url.trim().isNotEmpty;
    final showTitle = !hasUrl || _missed;

    Widget placeholderOf(double w) => Container(
      width: widget.width.isFinite ? widget.width : null,
      height: widget.height.isFinite ? widget.height : null,
      decoration: ShapeDecoration(
        shape: Ios27Radii.shape(r),
        color: AppColors.surfaceAlt,
      ),
      alignment: Alignment.center,
      child: showTitle
          ? Text(
              widget.title.isEmpty ? '·' : widget.title.characters.first,
              style: TextStyle(
                fontSize: w * 0.36,
                fontWeight: FontWeight.w600,
                color: AppColors.inkFaint,
              ),
            )
          : null,
    );

    final cw0 = widget.cellWidth;
    final Widget placeholder = widget.width.isFinite
        ? placeholderOf(widget.width)
        : (cw0 != null && cw0.isFinite && cw0 > 0)
        ? placeholderOf(cw0)
        : LayoutBuilder(
            builder: (context, box) =>
                placeholderOf(box.maxWidth.isFinite ? box.maxWidth : 72.0),
          );

    final bytes = _bytes;
    if (bytes == null) return placeholder;

    return ClipPath(
      clipper: Ios27Radii.clipper(r),
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: _cellWidthOrAuto(
          (w, dpr) => Image.memory(
            bytes,
            fit: BoxFit.cover,
            cacheWidth: coverDecodeWidth(w, dpr),
            filterQuality: FilterQuality.low,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) {
              final t = _ticket;
              _ticket = null;
              CoverFlowGate.release(t);
              return placeholder;
            },
            frameBuilder: (context, child, frame, wasSynchronous) {
              if ((frame != null || wasSynchronous) && _ticket != null) {
                final t = _ticket;
                _ticket = null;
                CoverFlowGate.release(t);
              }
              if (frame == null && !wasSynchronous) return placeholder;
              return child;
            },
          ),
        ),
      ),
    );
  }

  Widget _cellWidthOrAuto(Widget Function(double w, double dpr) build) {
    final cw = widget.cellWidth;
    if (cw != null && cw.isFinite && cw > 0) {
      return build(cw, MediaQuery.devicePixelRatioOf(context));
    }
    return LayoutBuilder(
      builder: (context, box) {
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final w = box.maxWidth.isFinite
            ? box.maxWidth
            : (widget.width.isFinite ? widget.width : 72.0);
        return build(w, dpr);
      },
    );
  }
}

/// Hero 飞行前的预解和详情页布局共用这两个常量：只改一边的话预解会落到
/// 另一个档位，imageCache 的 key 对不上，等于白做一次解码。
const double kBookDetailCoverWidth = 92;
const double kMangaDetailCoverWidth = 104;

/// 点封面进详情页之前，把**目标档位**的解码结果先备好。
///
/// Hero 默认飞行载体取的是 `toHero.child`（详情页那一侧的子树，见
/// flutter/widgets/heroes.dart 的 `_defaultHeroFlightShuttleBuilder`），所以
/// 整个飞行期间画的是详情页的 `Cover`：它按 92dp/104dp 对应的档位解码，
/// 而列表里那张是按 62dp 之类的档位解的 —— imageCache 的 key 带着
/// `cacheWidth`，两边不共用。于是每一趟飞行都会撞上一次真实解码，名额被占、
/// 帧预算被吃，落地那一下最明显。
///
/// 点击瞬间先 `precacheImage` 一次：这时用户手指还在抬、路由还没推，
/// 解码落在点击帧而不是动画帧；飞行开始时缓存已命中，整段动画零解码。
/// 必须在列表侧调用（那里才有 `CoverStore` 里现成的字节），详情页侧拿到的
/// 可能是书源重新解析后的另一个 url，预解那张没用。
///
/// 名额满了不放弃、也不抢名额：`precacheImage` 自己不会碰 [CoverDecodeGate]，
/// 这里只是不再用闸门拦自己。理由——预解的是**一张**、且发生在用户点按到
/// 路由推完这 200ms 里，此时没有滚动、也没有一屏新封面同时在解；反过来，
/// 一旦因为「名额被别的封面占着」而跳过预解，详情页落地那一刻就得现解，
/// 正是用户报的「动画已经到了，停在那里又闪一下」。
/// 字节不在内存里就直接返回：真要去下载的话，等详情页自己走正常流程。
Future<void> prefetchHeroCover(
  BuildContext context,
  String url,
  double targetWidth,
) async {
  final u = url.trim();
  if (u.isEmpty || u.startsWith('file://') || !context.mounted) return;
  // 先查内存；没命中再查一轮磁盘（纯本地，几微秒，绝不联网）。
  // 冷启动第一次点封面时内存是空的，只查 `peek()` 会直接放弃预解 →
  // 详情页落地那帧才现解 → 又闪一下。磁盘上早就钉住了这张图，读出来即可。
  var bytes = CoverStore.instance.peek(u);
  if (bytes == null) {
    bytes = await CoverStore.instance.diskPeek(u);
    if (bytes == null || !context.mounted) return;
  }
  final px = coverDecodeWidth(
    targetWidth,
    MediaQuery.devicePixelRatioOf(context),
  );
  try {
    await precacheImage(ResizeImage(MemoryImage(bytes), width: px), context);
  } catch (_) {
    // 预解失败无所谓：详情页 `Cover` 会按正常路径自己取一次。
  }
}

/// Hero 飞行期间把封面压成 **同一张已解好的图**，两侧尺寸差异只由 Hero 的
/// Rect 插值表达。
///
/// 为什么需要它：`Cover` 解码时会带 `cacheWidth`（列表 62dp→192 档、详情页
/// 92dp→288 档）。Hero 的默认飞行载体用的是目标侧（详情页）那棵子树，于是
/// 每趟飞行都要**重新解码一次 288 档**。哪怕字节就在内存里、哪怕点击时预解过，
/// 解码出来的新纹理也要等一两帧才上屏 —— 用户看到的就是「飞到了，停在那里
/// 又闪一下」。点按预解只是把这一次解码提前，治不了「两个 key 必须各解一遍」
/// 这个结构性问题。
///
/// 这里的做法：飞行期间画的 `Image.memory` 取**目标侧 Cover 的同一档位**
/// 作为 `cacheWidth`（同一份字节 + 同一档位 → provider 相等 → 同一个
/// imageCache 条目），飞行图和落地图**本就是同一张纹理**；配合目标侧
/// `Cover(immediate: true)`（见下文），落地那一帧不排队、不重解，完全静止。
///
/// 注意 `fit: BoxFit.cover` 是必须的：飞行中 Rect 比例与封面 3:4 不一致时，
/// 等比裁切才不会把图拉扁。
/// 封面 Hero 的矩形补间工厂：带 tag 交给 [HeroCoverRectTween]，让被 Dock /
/// 输入区 / 顶部渐进模糊挡住的封面先完整脱出遮挡层，再飞往详情页；返回时
/// 路径完全反向。所有挂 `heroFlightCover` 的 Hero 都要同时挂这个工厂。
CreateRectTween heroCoverRectTween(Object tag) =>
    (Rect? begin, Rect? end) =>
        HeroCoverRectTween(tag: tag, begin: begin, end: end);

Widget heroFlightCover(
  BuildContext context,
  Animation<double> animation,
  HeroFlightDirection flightDirection,
  BuildContext fromHeroContext,
  BuildContext toHeroContext,
) {
  final hero = toHeroContext.widget as Hero;

  // 量出起落两端各自被什么遮住（顶部模糊带、Dock、输入区等），记在 tag 下
  // 给本次飞行的 HeroCoverRectTween 使用。
  HeroFlightOcclusion.prepareCoverFlight(
    tag: hero.tag,
    flightContext: context,
    fromHeroContext: fromHeroContext,
    toHeroContext: toHeroContext,
  );

  // AI 对话结果卡的飞行层要在顶部/底部组件下面穿过（见 hero_occlusion.dart）。
  Widget occluded(Widget child) => applyHeroFlightOcclusion(
    flightContext: context,
    flightDirection: flightDirection,
    fromHeroContext: fromHeroContext,
    toHeroContext: toHeroContext,
    tag: hero.tag,
    child: child,
  );

  // 【v1.30.5 修「到详情页后封面还要闪一下」】
  //
  // 以前这里只认两种结构：`Hero -> Cover` 和 `Hero -> ClipRRect -> Cover`，
  // 其余一律 `return hero.child`。可**详情页那一侧实际是
  // `Hero -> Pressable -> Cover`**（封面可点，点一下换封面候选）——
  // 于是判定落空，飞行期间画的是详情页自己的 `Cover`：它按 92dp 那档解码
  // （cacheWidth=288），而列表侧是 62dp 那档（192）。两个 `MemoryImage`
  // provider 的 cacheWidth 不同 -> imageCache key 不同 -> 同一份字节要
  // **各解一遍**，落地那一帧新档位才上屏。这就是用户看到的
  // 「已经飞到位了，停在那里又闪一下」。
  //
  // 现在：往下钻到真正的 `Cover`（中间允许隔着 Pressable / IosPressable /
  // ClipRRect / SizedBox / Padding / Center / Align / DecoratedBox 这些
  // 纯容器），拿到它的 url 和尺寸后，按目标封面的解码档位绘制。
  final Widget child = hero.child;
  BorderRadius? clip;
  Cover? found;

  Widget? probe = child;
  for (var depth = 0; depth < 8 && probe != null; depth++) {
    final cur = probe;
    if (cur is Cover) {
      found = cur;
      break;
    }
    if (cur is ClipRRect) {
      clip ??= cur.borderRadius as BorderRadius?;
      probe = cur.child;
      continue;
    }
    if (cur is Pressable) {
      probe = cur.child;
      continue;
    }
    if (cur is IosPressable) {
      probe = cur.child;
      continue;
    }
    if (cur is SizedBox) {
      probe = cur.child;
      continue;
    }
    if (cur is Padding) {
      probe = cur.child;
      continue;
    }
    if (cur is Center) {
      probe = cur.child;
      continue;
    }
    if (cur is Align) {
      probe = cur.child;
      continue;
    }
    if (cur is DecoratedBox) {
      probe = cur.child;
      continue;
    }
    break;
  }

  final cover = found;
  if (cover == null) return occluded(hero.child);
  // 返回书架小格时 width 是 infinity。沿用落地 Cover 的格宽和字节，
  // 避免转场单独解一张原尺寸图；大图和未知格宽保持原路径。
  final cw = cover.cellWidth;
  var decodeWidth = cover.width;
  Uint8List? bytes;
  if (flightDirection == HeroFlightDirection.pop &&
      !cover.immediate &&
      cover.width == double.infinity &&
      cw != null &&
      cw > 0 &&
      cw <= Layout.bookCellMaxWidth) {
    decodeWidth = cw;
    bytes = CoverStore.instance.peekThumb(cover.url);
  }
  bytes ??= CoverStore.instance.peek(cover.url);
  if (bytes == null) {
    return occluded(hero.child); // 没有现成字节：交给它自己按档位取
  }

  // 【v1.30.5 第二处】飞行图和落地图必须共用**同一个 imageCache key**。
  //
  // 一开始这里画的是不带 `cacheWidth` 的 `Image.memory`（key = 原始字节），
  // 而落地后的 `Cover` 画的是 `cacheWidth: 288`（key = ResizeImage(…, 288)）。
  // 两个 key 不同 -> 落地那一帧仍然要现解一张，闪动只是从「飞行中」挪到了
  // 「落地后」。现在这里按**目标侧 Cover 的同一档位**取宽，飞行末尾画的那张
  // 就是落地后要画的那张，纹理直接复用，一帧都不重解。
  final dpr = MediaQuery.devicePixelRatioOf(context);
  final px = decodeWidth.isFinite ? coverDecodeWidth(decodeWidth, dpr) : null;
  final img = Image.memory(
    bytes,
    fit: BoxFit.cover,
    cacheWidth: px,
    filterQuality: FilterQuality.low,
    gaplessPlayback: true,
  );
  final w = cover.width;
  final h = cover.height;
  final r = cover.radius ?? AppleSquircle.radiusFor(w.isFinite ? w : 72.0);
  return occluded(
    SizedBox(
      width: w.isFinite ? w : null,
      height: h.isFinite ? h : null,
      child: clip != null
          ? ClipRRect(borderRadius: clip, child: img)
          : ClipPath(
              clipper: Ios27Radii.clipper(r, textDirection: TextDirection.ltr),
              child: img,
            ),
    ),
  );
}

/// 书籍行：搜索结果与书架共用
class BookRow extends StatelessWidget {
  final Book book;
  final String? subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;

  /// 封面 Hero 标签；为 null 时不挂 Hero（默认）。
  ///
  /// 为什么做成可选：`BookRow` 同时被搜书列表和书架复用。只有搜书列表点
  /// 进去是 `DetailPage`，需要和详情页封面配对飞行；书架点进去走的是阅读器
  /// 或另一套详情，硬挂同一个 tag 会出现「同一个 tag 在一个页面上出现两次」
  /// 的 Hero 冲突（书架一屏十几行、每行 tag 还各不相同，但如果将来出现同书
  /// 多行就会撞车）。所以把 tag 交给调用方按场景显式传。
  final Object? heroTag;

  const BookRow({
    super.key,
    required this.book,
    this.subtitle,
    this.onTap,
    this.trailing,
    this.heroTag,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final cover = Cover(
      url: book.coverUrl,
      title: book.name,
      width: 62,
      height: 86,
      referer: book.bookUrl,
    );
    return Pressable(
      onTap: onTap,
      scale: 0.985,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (heroTag == null)
              cover
            else
              Hero(
                tag: heroTag!,
                flightShuttleBuilder: heroFlightCover,
                createRectTween: heroCoverRectTween(heroTag!),
                child: cover,
              ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 2),
                  Text(
                    book.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Ios27Type.headline,
                  ),
                  SizedBox(height: 5),
                  Text(
                    subtitle ??
                        [
                          if (book.author.isNotEmpty) book.author,
                          if (book.kind.isNotEmpty) book.kind,
                        ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.caption,
                  ),
                  const SizedBox(height: 6),
                  if (book.lastChapter.isNotEmpty)
                    Text(
                      book.lastChapter,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: AppColors.inkFaint),
                    ),
                ],
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 8), trailing!],
          ],
        ),
      ),
    );
  }
}

class PrimaryButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool dense;

  const PrimaryButton({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
    this.dense = false,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final enabled = onTap != null;
    return Pressable(
      onTap: onTap,
      haptic: HapticLevel.medium,
      child: Container(
        height: dense ? Ios27Sizes.buttonDense : Ios27Sizes.button,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        decoration: ShapeDecoration(
          shape: Ios27Radii.shape(Ios27Radii.pill),
          color: enabled ? AppColors.accent : AppColors.surfaceAlt,
          shadows: enabled ? Ios27Shadow.forSurface(AppColors.isDark) : null,
        ),
        // 和 GhostButton 一致：系统字号放大到 130%~200% 时，按钮被 Expanded
        // 压窄后这一行文字会 RenderFlex 溢出（详情页「开始阅读」实测 320 宽
        // 溢出 59px、390 宽溢出 24px）；scaleDown 只在装不下时等比缩一点。
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                IosIcon(
                  icon!,
                  size: 17,
                  color: enabled ? Colors.white : AppColors.inkFaint,
                ),
                const SizedBox(width: 7),
              ],
              Text(
                label,
                style: Ios27Type.button.copyWith(
                  color: enabled ? Colors.white : AppColors.inkFaint,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class GhostButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool dense;

  const GhostButton({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
    this.dense = false,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Pressable(
      onTap: onTap,
      haptic: HapticLevel.light,
      child: Container(
        height: dense ? Ios27Sizes.buttonDense : Ios27Sizes.button,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        decoration: ShapeDecoration(
          shape: Ios27Radii.shape(Ios27Radii.pill),
          color: AppColors.surfaceAlt,
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                IosIcon(icon!, size: 17, color: AppColors.inkSoft),
                const SizedBox(width: 7),
              ],
              Text(
                label,
                style: Ios27Type.button.copyWith(color: AppColors.ink),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 空态：一句提示 + 可选操作
class EmptyHint extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? hint;
  final Widget? action;

  const EmptyHint({
    super.key,
    required this.icon,
    required this.title,
    this.hint,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(26, 28, 26, 24),
            decoration: ShapeDecoration(
              shape: Ios27Radii.shape(Ios27Radii.lg),
              color: AppColors.surface,
              shadows: Ios27Shadow.forSurface(AppColors.isDark),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: ShapeDecoration(
                    shape: Ios27Radii.shape(Ios27Radii.inner(Ios27Radii.lg, 26)),
                    color: AppColors.accentSoft,
                  ),
                  child: IosIcon(icon, size: 30, color: AppColors.accent),
                ),
                const SizedBox(height: 18),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: Ios27Type.title.copyWith(fontSize: 20),
                ),
                if (hint != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    hint!,
                    textAlign: TextAlign.center,
                    style: Ios27Type.body.copyWith(
                      fontSize: 15,
                      height: 1.45,
                      color: AppColors.inkSoft,
                    ),
                  ),
                ],
                if (action != null) ...[const SizedBox(height: 22), action!],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 底部浮出面板：轻薄半透明玻璃 + 低透明度暗色遮罩 + 连续曲率。
///
/// 所有页面仍调用这个同名函数，改成委托 [showIosSheet] 即可整体换材质。
Future<R?> showSheet<R>(
  BuildContext context,
  Widget child, {
  bool draggable = true,
  Color? tint,
}) => showIosSheet<R>(context, child, draggable: draggable, tint: tint);
