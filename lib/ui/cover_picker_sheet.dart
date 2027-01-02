/// 自由搜索关键词换封面：放大看图 + 底部「保存图片 / 换封面」。
///
/// 用户反馈：以前点封面直接弹「正在去内置书源搜索封面」，既不能先看图，
/// 也只能用书架里那个固定书名去搜（改名 / 别名 / 台版原名都搜不到）。
/// 现在拆成两件事：
///   · 点封面 → 放大看当前这张图（可缩放，旁边有「保存图片 / 换封面」）；
///   · 换封面 → 输入框先用书名预填，可自由改关键词，按「搜索封面」才去跑全源；
///     详情页里换过 / 没换过 / 自带 / 没封面的书全都走同一个入口。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../assistant/tools/cover_tools.dart';
import '../core/ios27.dart';
import '../core/native.dart';
import '../core/theme.dart';
import '../data/cover_store.dart';
import '../data/models.dart';
import 'ios27/icons.dart';
import 'ios27/tablet.dart';
import 'widgets.dart';

/// 放大看封面；旁边给「保存图片」「换封面」两个按钮。
Future<void> showCoverViewerSheet(
  BuildContext context, {
  required String coverUrl,
  required String title,
  String referer = '',
  required Future<void> Function() onSearchCover,
}) async {
  if (!context.mounted) return;
  await Navigator.of(context).push<void>(
    PageRouteBuilder<void>(
      opaque: false,
      barrierColor: Colors.black.withValues(alpha: 0.94),
      transitionDuration: const Duration(milliseconds: 180),
      reverseTransitionDuration: const Duration(milliseconds: 150),
      pageBuilder: (_, _, _) => _CoverViewerPage(
        coverUrl: coverUrl,
        title: title,
        referer: referer,
        onSearchCover: onSearchCover,
      ),
      transitionsBuilder: (_, anim, _, child) =>
          FadeTransition(opacity: anim, child: child),
    ),
  );
}

class _CoverViewerPage extends StatefulWidget {
  const _CoverViewerPage({
    required this.coverUrl,
    required this.title,
    required this.referer,
    required this.onSearchCover,
  });

  final String coverUrl;
  final String title;
  final String referer;
  final Future<void> Function() onSearchCover;

  @override
  State<_CoverViewerPage> createState() => _CoverViewerPageState();
}

class _CoverViewerPageState extends State<_CoverViewerPage> {
  Uint8List? _bytes;
  bool _loading = true;

  /// 已经点过「换封面」：短时间内吸收落在按钮上的重复点击，只放行第一次。
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final u = widget.coverUrl.trim();
    Uint8List? b;
    if (u.startsWith('file://')) {
      b = await CoverStore.instance.load(u);
    } else {
      b = CoverStore.instance.peek(u) ?? CoverStore.instance.peekThumb(u);
      b ??= await CoverStore.instance.load(u, referer: widget.referer);
    }
    if (!mounted) return;
    setState(() {
      _bytes = b;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Scaffold(
      backgroundColor: Colors.black.withValues(alpha: 0.96),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        foregroundColor: Colors.white,
        title: Text(
          widget.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        actions: [
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(IosIcons.close_rounded),
            tooltip: '关闭',
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Center(
              child: _loading
                  ? const CircularProgressIndicator(strokeWidth: 2)
                  : _bytes == null
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(IosIcons.broken_image_outlined,
                                size: 48, color: Colors.white70),
                            const SizedBox(height: 12),
                            const Text('这张封面暂时加载不出来',
                                style: TextStyle(color: Colors.white70)),
                          ],
                        )
                      : InteractiveViewer(
                          minScale: 0.5,
                          maxScale: 4,
                          child: Image.memory(
                            _bytes!,
                            fit: BoxFit.contain,
                            errorBuilder: (_, _, _) => const Icon(
                              IosIcons.broken_image_outlined,
                              size: 48,
                              color: Colors.white70,
                            ),
                          ),
                        ),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _bytes == null ? null : _saveImage,
                      icon: const IosIcon(IosIcons.download_outlined, size: 18),
                      label: const Text('保存图片'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white54),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    // 点过「换封面」后短时间内吞掉落在按钮上的重复点击：
                    // 若直接 pop，退场期间路由不接收点击，快速双击的第二下
                    // 会穿透到详情页底部（实测会把「开始阅读」点开）；
                    // 若立刻弹面板，第二下会落在面板遮罩上把它关掉。
                    child: AbsorbPointer(
                      absorbing: _leaving,
                      child: FilledButton.icon(
                        onPressed: () async {
                          if (_leaving) return;
                          setState(() => _leaving = true);
                          // 等一小段（大于常见双击间隔）再关放大页、弹搜索面板。
                          await Future<void>.delayed(
                            const Duration(milliseconds: 180),
                          );
                          if (!context.mounted) return;
                          Navigator.pop(context);
                          await widget.onSearchCover();
                        },
                        icon: const Icon(IosIcons.search_rounded, size: 18),
                        label: const Text('换封面'),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                      ),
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

  /// 把当前这张封面存成图片：优先落相册/系统下载目录，退而用系统分享。
  Future<void> _saveImage() async {
    final bytes = _bytes;
    if (bytes == null) return;
    final ext = _guessExt(bytes);
    final base = coverExportStem(widget.title);
    final name = '${base}_封面.$ext';
    try {
      final dir = Directory('/storage/emulated/0/Pictures/耄耋阅读');
      if (!await dir.exists()) await dir.create(recursive: true);
      {
        var file = File('${dir.path}/$name');
        var n = 2;
        while (await file.exists()) {
          file = File('${dir.path}/${base}_封面_$n.$ext');
          n++;
        }
        await file.writeAsBytes(bytes, flush: true);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已保存图片：${file.path}')),
          );
        }
        return;
      }
    } catch (_) {}
    try {
      final dir = await Native.filesDir();
      final file = File('$dir/local/covers/export_$name');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes, flush: true);
      final ok = await Native.shareFile(
        file.path,
        mime: 'image/$ext',
        subject: name,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(ok ? '已调起分享，可保存到相册' : '已导出：${file.path}'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
    }
  }

  String _guessExt(Uint8List b) {
    if (b.length >= 3 && b[0] == 0xff && b[1] == 0xd8 && b[2] == 0xff) return 'jpg';
    if (b.length >= 8 &&
        b[0] == 0x89 && b[1] == 0x47 && b[2] == 0x50 && b[3] == 0x4e) {
      return 'png';
    }
    if (b.length >= 12 &&
        String.fromCharCodes(b.sublist(0, 12)).contains('WEBP')) {
      return 'webp';
    }
    return 'jpg';
  }
}

/// 把书名变成安全的导出文件名主体：替换文件系统非法字符，并按字符（rune）
/// 截到 48 个以内。长书名原样当文件名会超过 255 字节上限，写文件直接失败，
/// 相册路径和兜底导出路径都会挂。
String coverExportStem(String title) {
  final trimmed = title.trim();
  final safe = trimmed.replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]'), '_').trim();
  if (safe.isEmpty) return 'cover';
  final runes = safe.runes.toList();
  const maxRunes = 48;
  return runes.length > maxRunes
      ? String.fromCharCodes(runes.take(maxRunes))
      : safe;
}

/// 自由改关键词搜索封面 → 带编号候选 → 点选落盘。
/// 不区分「换过 / 没换过 / 自带 / 没封面」，书架任意一本都能调。
Future<void> showCoverPickerSheet(
  BuildContext context,
  Book book, {
  String initialKeyword = '',
}) async {
  final ctrl = TextEditingController(text: initialKeyword.isEmpty
      ? book.name
      : initialKeyword);
  var keyword = ctrl.text.trim();
  var items = CoverTools.lastProposed(book.id);
  var loading = false;
  var busy = false;
  var searched = items.isNotEmpty;
  String? notice;
  StateSetter? setSheet;
  BuildContext? sheetCtx;
  var closed = false;

  void safeSet(void Function() fn) {
    if (closed) return;
    try {
      setSheet?.call(fn);
    } catch (_) {}
  }

  Future<void> search() async {
    final kw = ctrl.text.trim();
    if (loading) return;
    if (kw.isEmpty) {
      // 以前这里直接 return：用户清空输入框再点搜索什么都不发生，像按钮坏了。
      safeSet(() => notice = '请先输入书名或关键词');
      return;
    }
    keyword = kw;
    safeSet(() {
      loading = true;
      busy = false;
      notice = null;
      items = const [];
    });
    List<CoverCandidate> found;
    try {
      found = await CoverTools.collect(book, limit: 9, keyword: kw);
    } catch (_) {
      found = const <CoverCandidate>[];
    }
    safeSet(() {
      items = found;
      loading = false;
      searched = true;
    });
  }

  Future<void> pick(CoverCandidate c) async {
    if (busy) return;
    safeSet(() => busy = true);
    bool ok;
    try {
      final r = await CoverTools.apply(book, c.url, referer: c.referer);
      ok = r.ok;
      if (!ok) {
        safeSet(() => busy = false);
        if (!closed && context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(r.message)));
        }
        return;
      }
    } catch (_) {
      ok = false;
      safeSet(() => busy = false);
      return;
    }
    if (!closed && context.mounted) {
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已换封面：${c.source}')));
    }
  }

  await showSheet<void>(
    context,
    StatefulBuilder(
      builder: (ctx, setSt) {
        ThemeScope.watch(ctx);
        setSheet = setSt;
        sheetCtx = ctx;
        return TabletFrame(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(left: 4, bottom: 8),
                  child: Text('搜索封面',
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                ),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: ctrl,
                        textInputAction: TextInputAction.search,
                        onChanged: (v) {
                          if (notice != null && v.trim().isNotEmpty) {
                            safeSet(() => notice = null);
                          }
                        },
                        onSubmitted: (_) => search(),
                        decoration: InputDecoration(
                          hintText: '可修改书名 / 别名 / 原名再搜',
                          border: const OutlineInputBorder(),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                        ),
                        style: TextStyle(fontSize: 14, color: AppColors.ink),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Semantics(
                      button: true,
                      enabled: !loading,
                      label: loading ? '正在搜索封面' : '搜索封面',
                      child: Pressable(
                        onTap: loading ? null : search,
                        child: ExcludeSemantics(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 14,
                            ),
                            decoration: ShapeDecoration(
                              color: AppColors.accent,
                              shape: Ios27Radii.shape(Ios27Radii.md),
                            ),
                            child: Text(
                              loading ? '搜索中' : '搜索封面',
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (loading)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 36),
                    child: Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                else if (items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 22),
                    child: Text(
                      notice ??
                          (searched
                              ? '「$keyword」没搜到可用封面，改个关键词再试。'
                              : '上方可以改书名再点「搜索封面」。'),
                      style: T.caption,
                    ),
                  )
                else ...[
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 430),
                    child: SingleChildScrollView(
                      child: Wrap(
                        spacing: 12,
                        runSpacing: 14,
                        children: [
                          for (final c in items)
                            _coverPickCell(c, busy: busy, onTap: pick),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text('点哪张就用哪张；换过的书也可以再换。', style: T.caption),
                ],
              ],
            ),
          ),
        );
      },
    ),
  );
  closed = true;
  setSheet = null;
  // showModalBottomSheet 的 Future 在 pop 那一刻就完成，退出动画期间 TextField
  // 还会重建并监听 ctrl；原来立刻 dispose 会抛 “TextEditingController was used
  // after being disposed”。改成等面板真正从树上卸载（退场动画结束）再释放。
  // 不用 Future.delayed：那会留一个定时器，测试收尾会报 pending timer。
  final sheetElementCtx = sheetCtx;
  void disposeWhenUnmounted() {
    if (sheetElementCtx == null || !sheetElementCtx.mounted) {
      ctrl.dispose();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => disposeWhenUnmounted());
  }

  WidgetsBinding.instance.addPostFrameCallback((_) => disposeWhenUnmounted());
}

Widget _coverPickCell(
  CoverCandidate c, {
  required bool busy,
  required ValueChanged<CoverCandidate> onTap,
}) {
  final numLabel = '${c.index > 0 ? c.index : '?'}';
  final srcLabel = c.source.isEmpty ? '封面 ${c.index}' : c.source;
  // 读屏原来只能读到左上角徽标的数字「1」，不知道是哪个来源的封面；
  // 这里把编号 + 来源拼成候选格自己的语义标签，内部装饰性文字不再重复播报。
  return Semantics(
    button: true,
    enabled: !busy,
    label: '候选封面 $numLabel：$srcLabel，点击使用',
    child: SizedBox(
      width: 86,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Pressable(
            onTap: busy ? null : () => onTap(c),
            child: ExcludeSemantics(
              child: Stack(
                children: [
                  ClipPath(
                    clipper: Ios27Radii.clipper(Ios27Radii.md),
                    child: Cover(
                      radius: Ios27Radii.md,
                      url: c.url,
                      title: c.source,
                      width: 86,
                      height: 116,
                      referer: c.referer.isEmpty ? null : c.referer,
                    ),
                  ),
                  Positioned(
                    left: 5,
                    top: 5,
                    child: Container(
                      width: 18,
                      height: 18,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AppColors.bg.withValues(alpha: 0.82),
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        numLabel,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.ink,
                        ),
                      ),
                    ),
                  ),
                  if (busy)
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          color: AppColors.bg.withValues(alpha: 0.45),
                          shape: Ios27Radii.shape(Ios27Radii.md),
                        ),
                        child: const Center(
                          child: SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 1.6),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 4),
          ExcludeSemantics(
            child: Text(
              srcLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10, color: AppColors.inkFaint),
            ),
          ),
        ],
      ),
    ),
  );
}
