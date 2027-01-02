/// 文献详情页（二级页）：搜索结果 / 我的下载 / 书架三处都落到这里。
///
/// 和「找书」的详情页同一个意思——先看这本文献是什么，再决定读、下、存、分享：
/// · EPUB / TXT：下载后转成本地书进书架，内置阅读器直接读；
/// · PDF：落到本机后用原生 `PdfRenderer` 在应用内逐页读（见 [PdfPage]）；
/// · DOC / CAJ / DJVU / MOBI：只存原文件，点开交给系统里的应用。
///
/// 【为什么要有自己的不透明背景】
/// 这里是从文献库 push 上来的独立路由。如果 Scaffold 透明，下面那一页的
/// 列表会一直透着，看起来就像「把组件切过去了」而不是「进了下一页」。
/// 所以这一页自带整屏底色渐变，压住栈底的一切。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/native.dart';
import '../core/theme.dart';
import '../data/app_history.dart';
import '../data/models.dart';
import '../lit/lit_models.dart';
import '../lit/lit_net.dart';
import '../lit/lit_repo.dart';
import '../lit/unpaywall_source.dart';
import '../main.dart';
import 'ios27/components.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'motion/stagger.dart';
import 'pdf_page.dart';
import 'reader_page.dart';
import 'widgets.dart';

class LitDetailPage extends StatefulWidget {
  /// 检索命中的一条结果。
  final LitHit? hit;

  /// 我的下载里的一份文件。
  final LitFile? file;

  /// 书架里的一本文献。
  final ShelfItem? shelf;

  const LitDetailPage({super.key, this.hit, this.file, this.shelf});

  @override
  State<LitDetailPage> createState() => _LitDetailPageState();
}

class _LitDetailPageState extends State<LitDetailPage> {
  final _repo = LitRepo.instance;

  String? _path;
  bool _busy = false;
  bool _downloaded = false;
  Future<String?>? _pendingFile;
  Future<void>? _pendingAdd;

  /// 书架 / 下载页进来，但本机文件已经不在了。
  bool _missing = false;
  double? _progress;

  /// 已下载字节 / 总字节（总字节 -1 表示服务端没给长度）。
  ///
  /// 以前服务端不给 `Content-Length` 时进度恒为 null，底部就是一条**无限
  /// 转圈的进度条**，用户完全看不出到底在不在动 —— 配合卡死的 CDN，就
  /// 是「下载了转半天不出结果」。现在始终把字节数报上来。
  int _gotBytes = 0;
  int _totalBytes = -1;

  /// 当前阶段文案（「正在获取下载地址…」「正在下载…」）。
  ///
  /// 换票据 / 探格式那几秒一个字节都没下，光看进度条会像卡死；有这句至少
  /// 知道卡在哪一步。
  String _phase = '';

  /// 上一次下载失败的原因。显示成一条可重试的横幅，而不是一闪而过的 toast。
  String? _error;

  /// 失败原因里那个**可以点进去的页面**（原文落地页）。
  ///
  /// 有些失败不是「没东西可下」，而是「有，但要过一次网页」：Unpaywall 给的
  /// PMC / 机构库地址就属于这种。以前这类信息只能拼在报错文案里，用户得先
  /// 从一段话里手动选中一条 URL 再复制 —— 手机上做这件事基本等于放弃。
  /// 现在把它单独存下来，横幅上直接出「打开原文页」。
  String? _landing;

  String _summary = '';
  bool _summaryLoading = false;

  @override
  void initState() {
    super.initState();
    _path = _initialPath();
    _downloaded = _path != null;
    _summary = widget.shelf?.book.intro ?? widget.hit?.summary ?? '';
    if (_summary.trim().isEmpty) _loadSummary();
    _refreshShelfState();
    // 打开文献详情页即记入统一历史（已有进度保留）。
    final hb = _historyBook();
    AppHistory.instance.touchBook(hb, kind: AppHistory.kindOfBook(hb));
  }

  Book _historyBook() {
    final item = _shelfItem();
    if (item != null) return item.book;
    final key = (widget.hit == null
            ? null
            : '${widget.hit!.source}:${widget.hit!.id}') ??
        widget.file?.path ??
        (widget.hit?.detailUrl.isNotEmpty == true
            ? widget.hit!.detailUrl
            : _title);
    return Book(
      name: _title,
      author: _author,
      intro: _summary,
      kind: _ext.toUpperCase(),
      bookUrl: 'lit://$key',
      sourceUrl: 'lit',
      sourceName: '文献',
    );
  }

  String? _initialPath() {
    final f = widget.file;
    if (f != null) return f.path;
    final b = widget.shelf?.book;
    if (b != null && b.bookUrl.startsWith('lit://')) {
      return b.bookUrl.substring(6);
    }
    return null;
  }

  String get _title =>
      widget.hit?.title ??
      widget.file?.title ??
      widget.shelf?.book.name ??
      '未命名文献';

  String get _author =>
      widget.hit?.author ??
      widget.file?.author ??
      widget.shelf?.book.author ??
      '';

  String get _ext {
    final e = widget.hit?.ext ?? widget.file?.ext ?? '';
    if (e.isNotEmpty) return e.toLowerCase();
    return (widget.shelf?.book.kind ?? '').toLowerCase();
  }

  bool get _readableInApp => _ext == 'epub' || _ext == 'txt';

  /// PDF 也在应用内读——原生 PdfRenderer 出图，不需要第三方阅读器。
  bool get _isPdf => _ext == 'pdf';

  /// 应用内能直接翻的（EPUB / TXT / PDF）。
  bool get _opensInApp => _readableInApp || _isPdf;

  /// 有没有可操作的本机文件来源（检索命中还能现下）。
  bool get _canFile => widget.hit != null || _path != null;

  /// 这条命中**根本没给直链**，只给了原文落地页。
  ///
  /// 只有 Unpaywall 会出现这种情况（PMC / 机构库：有全文，但要进页面再点一次
  /// 下载）。判定收在 [UnpaywallSource.isLandingOnly]，界面只读结果 —— 那里
  /// 写着为什么不能靠 `directUrl == null` 自己判。
  ///
  /// 判出来之后底部主键改说「打开原文页」：让人先点一次注定失败的「下载并打开」
  /// 拿报错，是最差的引导方式。
  bool get _landingOnly =>
      widget.hit != null && UnpaywallSource.isLandingOnly(widget.hit!);

  bool get _inShelf {
    if (widget.shelf != null) return true;
    final p = _path;
    if (p != null && app.hasLitEntry(p)) return true;
    // EPUB / TXT 转成本地书后 bookUrl 是 local://，路径已经变了，
    // 这种情况只能按名字 + 'lit' 来源认。
    return app.shelf.any(
      (e) => e.book.sourceUrl == 'lit' && e.book.name == _title,
    );
  }

  Future<void> _refreshShelfState() async {
    final p = _readablePath() ?? _path;
    if (p == null) return;
    final ok = await File(p).exists();
    if (!mounted) return;
    if (!ok && widget.hit == null) {
      // 从书架 / 下载页进来的，原件已经不在了（用户删了、或者是很早以前
      // 只存在 cache 里的）。这里直接把状态摆明，别让「阅读」按下去没反应。
      setState(() {
        _downloaded = false;
        _missing = true;
      });
      return;
    }
    if (ok) {
      setState(() {
        _downloaded = true;
        _missing = false;
      });
    }
  }

  Future<void> _loadSummary() async {
    final hit = widget.hit;
    if (hit == null) return;
    setState(() => _summaryLoading = true);
    final t = await _repo.summaryOf(hit);
    if (!mounted) return;
    setState(() {
      _summary = t;
      _summaryLoading = false;
    });
  }

  // ---------------- 下载 ----------------

/// 多个入口（阅读 / 加入书架 / 分享）可能同时触发下载：共用同一个在途
/// Future，避免重复下载、重复写同一路径和重复占用进度状态。
Future<String?> _ensureFile() {
    final pending = _pendingFile;
    if (pending != null) return pending;
    final fut = _ensureFileNow();
    _pendingFile = fut;
    fut.then<void>(
      (_) {
        if (identical(_pendingFile, fut)) _pendingFile = null;
      },
      onError: (Object _, StackTrace __) {
        if (identical(_pendingFile, fut)) _pendingFile = null;
      },
    );
    return fut;
  }

  Future<String?> _ensureFileNow() async {
    final cachedPath = _path;
    if (cachedPath != null && await File(cachedPath).exists()) {
      if (mounted) {
        setState(() {
          _downloaded = true;
          _missing = false;
        });
      }
      return cachedPath;
    }
    final hit = widget.hit;
    if (hit == null) return _path;

    final existing = await _repo.existingPath(hit);
    if (existing != null) {
      _path = existing;
      if (mounted) {
        setState(() {
          _downloaded = true;
          _missing = false;
        });
      }
      return existing;
    }

    setState(() {
      _busy = true;
      _progress = null;
      _gotBytes = 0;
      _totalBytes = -1;
      _phase = '正在准备下载…';
      _error = null;
      _landing = null;
    });
    try {
      final dl = await _repo.download(
        hit,
        onStatus: (s) {
          if (mounted) setState(() => _phase = s);
        },
        onProgress: (v, got, total) {
          if (!mounted) return;
          setState(() {
            _progress = v;
            _gotBytes = got;
            _totalBytes = total;
          });
        },
      );
      _path = dl.path;
      if (mounted) {
        setState(() {
          _downloaded = true;
          _missing = false;
        });
      }
      return dl.path;
    } catch (e) {
      // LitNetException 会把「值得点进去的落地页」单独带出来；其它异常
      // （超时、SocketException）就没有可去的页面，横幅只给「重试」。
      if (mounted) {
        setState(() {
          _error = '$e';
          _landing = e is LitNetException ? e.landingUrl : null;
        });
      }
      return null;
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
          _gotBytes = 0;
          _totalBytes = -1;
          _phase = '';
        });
      }
    }
  }

  // ---------------- 书架 / 阅读 ----------------

  ShelfItem? _shelfItem() {
    if (widget.shelf != null) return widget.shelf;
    final p = _path;
    // 先按路径精确认（addLitEntry 落的是稳定副本，路径可能与 _path 不同）
    if (p != null) {
      final hit = app.litEntry(p);
      if (hit != null) return hit;
    }
    for (final e in app.shelf) {
      if (e.book.sourceUrl != 'lit') continue;
      if (e.book.name != _title) continue;
      // 同名多份时优先取路径存在的那条
      final bp = e.book.bookUrl.startsWith('lit://')
          ? e.book.bookUrl.substring(6)
          : '';
      if (bp.isEmpty || File(bp).existsSync()) return e;
    }
    return null;
  }

  /// 真正用来读的路径：书架条目里存的稳定副本优先于 cache 里的临时文件。
  String? _readablePath() {
    final item = _shelfItem();
    if (item != null && item.book.bookUrl.startsWith('lit://')) {
      final p = item.book.bookUrl.substring(6);
      if (File(p).existsSync()) return p;
    }
    return _path;
  }

  Future<void> _addToShelf() async {
    if (_inShelf) {
      _toast('已经在书架里了');
      return;
    }
    final pending = _pendingAdd;
    if (pending != null) {
      await pending;
      return;
    }
    final fut = _addToShelfNow();
    _pendingAdd = fut;
    try {
      await fut;
    } finally {
      if (identical(_pendingAdd, fut)) _pendingAdd = null;
    }
  }

  Future<void> _addToShelfNow() async {
    final path = await _ensureFile();
    if (path == null || !mounted) return;

    // EPUB/TXT 要整本解析出目录，大书（几十 MB 的 EPUB）解析要几秒。这一段
    // 原来完全静默：用户点「加入书架」后界面一动不动，像没点着。用同一个
    // busy 态 + 阶段文案顶住，解析完自动撤。
    final parsing = _readableInApp;
    if (parsing) {
      setState(() {
        _busy = true;
        _phase = '正在解析文献…';
        _gotBytes = 0;
        _totalBytes = -1;
      });
    }
    try {
      if (_readableInApp) {
        await app.importLocalFile(
          PickedFile(path, path.split(Platform.pathSeparator).last),
          sourceUrl: 'lit',
          sourceName: '文献',
          titleOverride: _title,
          authorOverride: _author,
          introOverride: _summary,
          kindOverride: _ext.toUpperCase(),
        );
      } else {
        await app.addLitEntry(
          path: path,
          title: _title,
          author: _author,
          intro: _summary,
          ext: _ext,
        );
      }
      if (!mounted) return;
      setState(() {});
      _toast('已加入书架 · 文献');
    } catch (e) {
      _toast('加入书架失败：$e');
    } finally {
      if (parsing && mounted) {
        setState(() {
          _busy = false;
          _phase = '';
        });
      }
    }
  }

  Future<void> _read() async {
    // PDF：落盘后进应用内的翻页阅读器。
    if (_isPdf) {
      final path = await _ensureFile();
      if (path == null || !mounted) return;
      // 【v1.26.40】PDF 也要先入库再读。
      // EPUB / TXT 分支早就这么做了（`if (item == null) await _addToShelf()`），
      // PDF 这条漏了一句 —— 从对话里点「阅读」直接进翻页器，读完书架里
      // 没有这本书，用户报的就是这个「读了却没进书架」。
      // 顺序不能反：`_readablePath()` / `_shelfItem()` 都依赖架上条目，
      // 而 `_addToShelf` 落的才是稳定副本（cache 里那份随时会被清）。
      if (_shelfItem() == null) {
        await _addToShelf();
        if (!mounted) return;
      }
      // 架上条目存的是稳定副本：优先读那份，别读 cache 里随时会被清掉的。
      final item = _shelfItem();
      final master = _readablePath() ?? path;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PdfPage(
            path: master,
            title: _title,
            author: _author,
            startIndex: item?.chapterIndex ?? 0,
            onPageChanged: (i) => app.updateLitProgress(master, pageIndex: i),
            onPageCount: (n) => app.updateLitProgress(master, pageCount: n),
          ),
        ),
      );
      if (mounted) setState(() {});
      return;
    }

    // EPUB / TXT：进书架用内置阅读器；其它格式交给系统应用。
    if (_readableInApp) {
      var item = _shelfItem();
      if (item == null) {
        await _addToShelf();
        if (!mounted) return;
        item = _shelfItem();
      }
      if (item == null) return;
      final ready = await app.ensureToc(item);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) =>
              ReaderPage(item: ready, startIndex: ready.chapterIndex),
        ),
      );
      if (mounted) setState(() {});
      return;
    }

    final path = await _ensureFile();
    if (path == null || !mounted) return;
    await _openExternal(path);
  }

  Future<void> _openExternal(String path) async {
    final ok = await Native.openFile(path, mime: litMimeOf(_ext));
    if (ok || !mounted) return;
    final shared = await Native.shareFile(
      path,
      mime: litMimeOf(_ext),
      subject: _title,
    );
    if (!mounted) return;
    _toast(
      shared
          ? '没有能打开 ${_ext.toUpperCase()} 的应用，已调起分享'
          : '没有能打开 ${_ext.toUpperCase()} 的应用，文件在 $path',
    );
  }

  Future<void> _share() async {
    final path = await _ensureFile();
    if (path == null || !mounted) return;
    final ok = await Native.shareFile(
      path,
      mime: litMimeOf(_ext),
      subject: _title,
    );
    if (!ok) _toast('没有找到可以接收文件的应用');
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  // ---------------- UI ----------------

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 60.0;
    return Scaffold(
      // 不透明底色：这是压栈进来的二级页，必须把栈底的列表盖住。
      backgroundColor: AppColors.bg,
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[AppColors.bg, AppColors.bgEnd],
          ),
        ),
        child: PageChrome(
          headerHeight: headH,
          // 与文献列表同一套定宽：本页是「一篇文献的元数据 + 操作」，
          // 平板上拉到整屏宽后摘要在左、按钮在右，视线要横跨半个屏。
          contentMaxWidth: Layout.listMaxWidth,
          header: Padding(
            padding: const EdgeInsets.fromLTRB(NavBack.leading, 4, 20, 4),
            child: Row(
              children: [
                const NavBack(),
                Text('文献', style: T.display),
              ],
            ),
          ),
          content: ListView(
            padding: EdgeInsets.fromLTRB(
              20,
              PageChrome.topInsetOf(context, headH) + 4,
              20,
              PageChrome.bottomInsetOf(context) + 96,
            ),
            children: [
              if (_missing) ...[_missingBanner(), const SizedBox(height: 12)],
              if (_error != null) ...[
                _errorBanner(_error!),
                const SizedBox(height: 12),
              ],
              // 【v1.32.0 错峰入场】标题区 → 元数据卡 → 摘要卡，依次落位。
              StaggerItem(
                index: 0,
                group: 'lit-detail',
                track: false,
                child: _head(),
              ),
              const SizedBox(height: 16),
              if (_metaRows().isNotEmpty)
                StaggerItem(
                  index: 1,
                  group: 'lit-detail',
                  track: false,
                  child: _metaCard(),
                ),
              if (_metaRows().isNotEmpty) const SizedBox(height: 12),
              StaggerItem(
                index: 2,
                group: 'lit-detail',
                track: false,
                child: _summaryCard(),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: LitActionBar(
        readLabel: _landingOnly
            ? '打开原文页'
            : (_opensInApp
                  ? (_missing
                        ? '文件不在了'
                        : (_readableInApp && _inShelf ? '继续阅读' : '阅读'))
                  : '下载并打开'),
        inShelf: _inShelf,
        downloaded: _downloaded,
        busy: _busy,
        progress: _progress,
        gotBytes: _gotBytes,
        totalBytes: _totalBytes,
        phase: _phase,
        onRead: _landingOnly
            ? () => _openLanding(widget.hit!.detailUrl)
            : (_missing ? null : _read),
        onAdd: _missing || _landingOnly ? null : _addToShelf,
        // 没有直链时不给「下载」：那颗键按下去只会得到同一句失败。
        onDownload: _canFile && !_missing && !_landingOnly
            ? _shareOrDownload
            : null,
        // 分享 / 进书架都要先有本地文件，同样按不出来就干脆不给按。
        onShare: _canFile && !_missing && !_landingOnly ? _share : null,
      ),
    );
  }

  /// 底部的「下载」键：只负责落盘，不跳转。
  Future<void> _shareOrDownload() async {
    final p = await _ensureFile();
    if (p == null || !mounted) return;
    _toast('已下载到本机 · 可在「我的 → 下载」里找到');
  }

  /// 原件不在了的提示条：说清发生了什么、给一条出路（回文献库重新下）。
  Widget _missingBanner() {
    return Container(
      decoration: ShapeDecoration(
        color: AppColors.danger.withValues(alpha: 0.08),
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      padding: const EdgeInsets.fromLTRB(13, 11, 13, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            IosIcons.error_outline_rounded,
            size: 17,
            color: AppColors.danger,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              '本机找不到这个文件了（可能被清理或移动过）。'
              '回「文献库」重新下一份，或从书架里把这条移掉。',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.5,
                color: AppColors.inkSoft,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 下载失败的横幅：说明原因 + 一个「重试」键（有落地页时多一个「打开原文页」）。
  ///
  /// 用横幅而不是 toast：下载失败往往要重试，toast 一闪而过，用户只能再点一遍
  /// 底部那颗键并重新猜发生了什么。
  Widget _errorBanner(String message) {
    final landing = _landing;
    return Container(
      decoration: ShapeDecoration(
        color: AppColors.danger.withValues(alpha: 0.08),
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      padding: const EdgeInsets.fromLTRB(13, 11, 13, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(IosIcons.cloud_off_rounded, size: 17, color: AppColors.danger),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '下载没成功',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  message,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.45,
                    color: AppColors.inkSoft,
                  ),
                ),
                // 有原文页就先让人去页面里取，别逼着他「重试」同一件注定失败的事。
                if (landing != null) ...[
                  const SizedBox(height: 9),
                  _bannerAction(
                    label: '打开原文页',
                    icon: IosIcons.public_rounded,
                    onTap: () => _openLanding(landing),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          _bannerAction(
            label: '重试',
            onTap: () {
              setState(() {
                _error = null;
                _landing = null;
              });
              _shareOrDownload();
            },
          ),
        ],
      ),
    );
  }

  Widget _bannerAction({
    required String label,
    required VoidCallback onTap,
    IconData? icon,
  }) {
    return IosPressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(Ios27Radii.sm),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              IosIcon(icon, size: 12, color: AppColors.accent),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.accent,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 把落地页交给系统浏览器。
  ///
  /// 为什么不在应用内开 WebView：这类页面（PMC / 机构库 / 出版社）常常要
  /// 过 JS 质询、要发 Cookie、还会直接吐 `application/pdf` 让浏览器自己接管
  /// 下载 —— 内嵌一份 WebView 等于把这些全部重做一遍，且做完还是不如浏览器。
  /// 这件事本来就是「交出去」，不是「留下来」。
  Future<void> _openLanding(String url) async {
    final ok = await Native.openUrl(url);
    if (!mounted) return;
    if (ok) {
      _toast('已用浏览器打开原文页');
    } else {
      // 没有浏览器（或 scheme 不是 http(s)）：把地址留在剪贴板，至少能粘出去。
      await Clipboard.setData(ClipboardData(text: url));
      if (!mounted) return;
      _toast('没有可用的浏览器，原文页地址已复制');
    }
  }

  Widget _head() {
    final color = _formatColor;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 66,
          height: 88,
          decoration: ShapeDecoration(
            color: color.withValues(alpha: 0.10),
            shape: Ios27Radii.shape(Ios27Radii.md),
          ),
          alignment: Alignment.center,
          child: Text(
            _ext.isEmpty ? '文献' : _ext.toUpperCase(),
            style: TextStyle(
              fontSize: _ext.length > 4 ? 11 : 13,
              height: 1.1,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
              color: color,
            ),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _title,
                style: const TextStyle(
                  fontSize: 17,
                  height: 1.35,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.2,
                ),
              ),
              if (_author.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  _author,
                  style: TextStyle(fontSize: 13, color: AppColors.inkSoft),
                ),
              ],
              const SizedBox(height: 8),
              Text(
                _subtitleLine(),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.4,
                  color: AppColors.inkFaint,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _subtitleLine() {
    final bits = <String>[
      if (widget.hit != null) _sourceLabel(widget.hit!.source),
      if (widget.file != null && widget.file!.source.isNotEmpty)
        _sourceLabel(widget.file!.source),
      if ((widget.hit?.size ?? '').isNotEmpty) widget.hit!.size,
      if (widget.file != null) _fmtBytes(widget.file!.bytes),
      if (_downloaded) '已下载',
    ];
    return bits.join(' · ');
  }

  List<(String, String)> _metaRows() {
    final hit = widget.hit;
    final rows = <(String, String)>[
      if ((hit?.year ?? '').isNotEmpty) ('年份', hit!.year),
      if ((hit?.language ?? '').isNotEmpty) ('语言', hit!.language),
      if ((hit?.publisher ?? '').isNotEmpty) ('出版社', hit!.publisher),
      if ((hit?.pages ?? '').isNotEmpty) ('页数', hit!.pages),
      if ((hit?.size ?? '').isNotEmpty) ('大小', hit!.size),
      if ((hit?.id ?? '').isNotEmpty && hit!.source == 'libgen')
        ('指纹', hit.id.substring(0, hit.id.length.clamp(0, 8))),
    ];
    return rows;
  }

  Widget _metaCard() {
    final rows = _metaRows();
    return Container(
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
        shadows: Ios27Shadow.forSurface(AppColors.isDark),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: 18, color: AppColors.line),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 56,
                  child: Text(
                    rows[i].$1,
                    style: TextStyle(fontSize: 12.5, color: AppColors.inkFaint),
                  ),
                ),
                Expanded(
                  child: Text(
                    rows[i].$2,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.4,
                      color: AppColors.inkSoft,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _summaryCard() {
    return Container(
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
        shadows: Ios27Shadow.forSurface(AppColors.isDark),
      ),
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('简介', style: T.section),
          const SizedBox(height: 8),
          if (_summaryLoading)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: AppColors.inkFaint,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '正在取简介…',
                    style: TextStyle(fontSize: 12.5, color: AppColors.inkFaint),
                  ),
                ],
              ),
            )
          else
            Text(
              _summary.trim().isEmpty
                  ? (_readableInApp
                        ? '这个来源没有提供简介。点下面的按钮下载后直接读。'
                        : '这个来源没有提供简介。下载后可以用系统里的阅读器打开。')
                  : _summary.trim(),
              style: TextStyle(
                fontSize: 13.5,
                height: 1.65,
                color: _summary.trim().isEmpty
                    ? AppColors.inkFaint
                    : AppColors.inkSoft,
              ),
            ),
        ],
      ),
    );
  }

  Color get _formatColor => switch (_ext) {
    'pdf' => const Color(0xFFB3261E),
    'epub' => const Color(0xFF2E7D32),
    'txt' => const Color(0xFF4A6FA5),
    _ => AppColors.inkSoft,
  };

  static String _sourceLabel(String id) => switch (id) {
    'libgen' => 'Libgen',
    'scihub' => 'Sci-Hub',
    'arxiv' => 'arXiv',
    'se' => '标准电子书',
    'unpaywall' => 'Unpaywall',
    'crossref' => 'Crossref',
    _ => id,
  };

  static String _fmtBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
}

/// 下载进度条高度（圆角取它的一半）。
const double _kBarHeight = 4;

/// 底部操作条：阅读 / 加入书架 / 下载 / 分享。
class LitActionBar extends StatelessWidget {
  final VoidCallback? onRead;
  final VoidCallback? onAdd;
  final VoidCallback? onDownload;
  final VoidCallback? onShare;
  final bool inShelf;
  final bool downloaded;
  final bool busy;
  final double? progress;

  /// 已下载 / 总字节（totalBytes < 0 表示服务端没给长度）。
  final int gotBytes;
  final int totalBytes;

  /// 阶段文案（「正在获取下载地址…」等）；空表示没有额外信息。
  final String phase;
  final String readLabel;

  const LitActionBar({
    super.key,
    this.onRead,
    this.onAdd,
    this.onDownload,
    this.onShare,
    this.inShelf = false,
    this.downloaded = false,
    this.busy = false,
    this.progress,
    this.gotBytes = 0,
    this.totalBytes = -1,
    this.phase = '',
    this.readLabel = '阅读',
  });

  /// 1 字节以上就换算成人看的单位。服务端不给长度时只能报已下多少。
  static String _fmtBytes(int n) {
    if (n < 1024) return '$n B';
    if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(0)} KB';
    return '${(n / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  /// 进度条下面那行小字：优先「阶段 + 进度」，没有长度就只报已下载量。
  String get _statusLine {
    final head = phase.isEmpty ? '下载中' : phase;
    if (totalBytes > 0) {
      final pct = (gotBytes * 100 / totalBytes)
          .clamp(0, 100)
          .toStringAsFixed(0);
      return '$head  ${_fmtBytes(gotBytes)} / ${_fmtBytes(totalBytes)} · $pct%';
    }
    if (gotBytes > 0) return '$head  ${_fmtBytes(gotBytes)}（对方未告知总长）';
    return head;
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Container(
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border(top: BorderSide(color: AppColors.line)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (busy)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        // 进度条轨道 4 高，圆角取一半。
                        borderRadius: BorderRadius.circular(_kBarHeight / 2),
                        child: LinearProgressIndicator(
                          // 有长度走真实进度；没长度就走不确定动画 —— 不是
                          // 一条永远 0% 的静止条（那才像卡死）。
                          value: progress,
                          minHeight: _kBarHeight,
                          backgroundColor: AppColors.surfaceAlt,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        _statusLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.inkFaint,
                        ),
                      ),
                    ],
                  ),
                ),
              // 【v1.26.39】平板上按钮不拉长：主按钮（开始阅读）+ 三颗图标按钮
              // 平分整屏会变成「一条 500dp 的主按钮 + 三颗散落」。内容上限
              // 与上方正文列一致（listMaxWidth），手机不受影响。
              TabletFrame(
                maxWidth: Layout.listMaxWidth,
                child: Row(
                  children: [
                    Expanded(
                      child: PrimaryButton(
                        label: busy ? '下载中…' : readLabel,
                        icon: IosIcons.menu_book_rounded,
                        onTap: busy ? null : onRead,
                      ),
                    ),
                    const SizedBox(width: 10),
                    _iconBtn(
                      inShelf ? IosIcons.check_rounded : IosIcons.add_rounded,
                      inShelf ? '已在书架' : '加入书架',
                      busy ? null : onAdd,
                      active: inShelf,
                    ),
                    const SizedBox(width: 8),
                    _iconBtn(
                      downloaded
                          ? IosIcons.check_circle_rounded
                          : IosIcons.download_rounded,
                      downloaded ? '已下载' : '下载',
                      busy ? null : onDownload,
                      active: downloaded,
                    ),
                    const SizedBox(width: 8),
                    _iconBtn(IosIcons.ios_share_rounded, '分享', onShare),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _iconBtn(
    IconData icon,
    String tip,
    VoidCallback? onTap, {
    bool active = false,
  }) {
    return Tooltip(
      message: tip,
      child: Pressable(
        onTap: onTap,
        child: Container(
          width: 46,
          height: 46,
          decoration: ShapeDecoration(
            color: active
                ? AppColors.accent.withValues(alpha: 0.12)
                : AppColors.surfaceAlt.withValues(alpha: 0.8),
            shape: Ios27Radii.shape(Ios27Radii.sm),
          ),
          child: IosIcon(
            icon,
            size: 20,
            color: onTap == null
                ? AppColors.inkFaint
                : (active ? AppColors.accent : AppColors.inkSoft),
          ),
        ),
      ),
    );
  }
}
