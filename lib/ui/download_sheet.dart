/// 下载面板：正文缓存 / 音频合成 / 导出分享，统一一个入口。
///
/// 阅读页的「目录 → 下载」、书架长按「下载 / 分享」、详情页的「下载」与
/// 「分享」、下载管理页，全部走这里，行为一致：
///   1. 首屏就能看到「已下载 x/y 章」和「分享整本 / 分享本章」两个入口；
///   2. 已经下载过的书点分享**直接导出本地那份**，不再联网重下；
///   3. 缺章节时先补齐再导出分享，期间顺手合成音频是关掉的（分享只要文字）。
library;

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'dart:io';

import 'package:flutter/material.dart';

import '../core/native.dart';
import '../core/theme.dart';
import '../data/export_format.dart';
import '../data/models.dart';
import '../data/offline.dart';
import '../main.dart';
import 'glass/glass_components.dart';
import 'motion/stagger.dart';
import 'widgets.dart';
import 'download_tasks_page.dart';
import 'accounts_page.dart';

/// 下载范围
class DownloadRange {
  const DownloadRange({
    required this.from,
    required this.to,
    required this.label,
    this.indexes,
  });

  final int from;
  final int to;
  final String label;

  /// 明确勾选的章节（目录多选）。为空时就是 from~to 整段。
  final List<int>? indexes;

  List<int> get targets => indexes ?? [for (var i = from; i <= to; i++) i];

  int get count => targets.length;
}

/// 下载任务是否以通用错误收尾。需要登录单独处理，界面会给登录入口。
bool downloadProgressFailed(OfflineProgress? progress) {
  final phase = progress?.phase;
  if (phase == '需要登录') return false;
  return phase == '失败' || (progress?.error?.trim().isNotEmpty ?? false);
}

bool downloadProgressCancelled(OfflineProgress? progress) =>
    progress?.phase == '已取消';

/// 完成态统一按「实际缓存了目标的多少章」说话，不拿目标总数硬减跳过数。
/// 取消时未轮到的章节不计入 skipped，旧写法会把整段目标章数虚报成已缓存。
@visibleForTesting
String downloadCompletionMessage({
  required OfflineProgress? progress,
  required int targetTotal,
  required int cachedTargets,
}) {
  if (targetTotal <= 0) return '没有可下载的章节';
  final cached = cachedTargets < 0
      ? 0
      : (cachedTargets > targetTotal ? targetTotal : cachedTargets);
  final reason = _cleanDownloadError(progress?.error);
  if (progress?.phase == '需要登录') {
    return '下载中断：${reason.isEmpty ? '需要登录后继续' : reason}';
  }
  if (downloadProgressFailed(progress)) {
    return '下载失败：${reason.isEmpty ? '请稍后重试' : reason}';
  }
  if (downloadProgressCancelled(progress)) {
    return '已取消下载，当前已下载 $cached/$targetTotal 章';
  }
  final missing = targetTotal - cached;
  if (missing > 0) return '已下载 $cached/$targetTotal 章，$missing 章未完成';
  return '已下载 $cached/$targetTotal 章';
}

/// 去掉 Dart 异常前缀，留下用户真正需要看的原因。
String _cleanDownloadError(Object? error) {
  return (error?.toString() ?? '')
      .replaceFirst('Exception: ', '')
      .replaceFirst('Bad state: ', '')
      .trim();
}

/// 把异常压成可在页面里展示的一句短原因，避免把 Dart 类型前缀露给用户。
String _downloadActionErrorText(Object? error) {
  final text = _cleanDownloadError(error);
  return text.isEmpty ? '请稍后重试' : text;
}

void _showDownloadActionError(
  BuildContext context,
  String prefix,
  Object error,
) {
  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 3),
        content: Text('$prefix：${_downloadActionErrorText(error)}'),
      ),
    );
}

/// 弹出下载面板；用户点「开始缓存」后才真正开始。
///
/// **默认只下正文**：文字才是离线看书的必需品。朗读音频体积大、
/// 而且只有用过听书的人才会需要，所以「同时缓存朗读音频」这个开关
/// 只在 `settings.ttsEnabled` 为真时出现，且默认关闭。
/// 目录里主动勾选缓存的入口用 [alwaysShowAudio] 绕过这个门槛——
/// 用户已经明确点到这里了，选项就该给他。
///
/// [shareTargets] 不为空时，面板一打开就下这些章、下完直接分享，
/// 这是「分享」这条路的专用形态（用户点的按钮叫分享，不是下载）。
///
/// 返回 true 表示下载完成（或用户选择分享），false 表示取消。
Future<bool?> showDownloadSheet(
  BuildContext context, {
  required ShelfItem item,
  required DownloadRange range,
  bool defaultAudio = false,
  bool allowAudioToggle = true,
  bool alwaysShowAudio = false,
  bool allowShare = true,
  List<int>? shareTargets,
}) async {
  // 冷启动后章节表还没进内存的话，面板会显示「0 章」。
  ShelfItem ready;
  try {
    ready = await app.ensureToc(item);
  } catch (e) {
    if (!context.mounted) return null;
    _showDownloadActionError(context, '读取目录失败', e);
    return null;
  }
  if (!context.mounted) return null;
  return showSheet<bool>(
    context,
    _DownloadSheet(
      item: ready,
      range: range,
      defaultAudio: defaultAudio,
      allowAudioToggle: allowAudioToggle,
      alwaysShowAudio: alwaysShowAudio,
      allowShare: allowShare,
      shareTargets: shareTargets,
    ),
  );
}

class _DownloadSheet extends StatefulWidget {
  const _DownloadSheet({
    required this.item,
    required this.range,
    required this.defaultAudio,
    required this.allowAudioToggle,
    required this.alwaysShowAudio,
    required this.allowShare,
    required this.shareTargets,
  });

  final ShelfItem item;
  final DownloadRange range;
  final bool defaultAudio;
  final bool allowAudioToggle;
  final bool alwaysShowAudio;
  final bool allowShare;
  final List<int>? shareTargets;

  @override
  State<_DownloadSheet> createState() => _DownloadSheetState();
}

class _DownloadSheetState extends State<_DownloadSheet> {
  late bool _audio;
  bool _started = false;
  bool _done = false;
  bool _sharing = false;
  bool _launching = false;
  File? _txt;

  /// 当前这轮实际操作的章节。分享本章 / 分享整本可能不同于面板最初范围，
  /// 完成统计、补缺校验和登录后重跑都必须沿用同一组目标。
  List<int>? _activeTargets;

  /// 弹层内反馈。SnackBar 画在模态遮罩下面，用户看不到，所以下载 / 分享 /
  /// 任务占用这些反馈全部留在面板里。
  String? _notice;
  bool _noticeIsError = false;
  bool _noticeCanOpenTasks = false;

  static const String _runningNotice = '已经有一个下载任务在跑，等它完成再继续';
  static const String _runningShareNotice = '已经有一个下载任务在跑，等它完成再分享';

  /// 导出格式。分享这条路也要跟着走，所以状态放在最外层。
  ExportFormat _format = ExportFormat.txt;

  /// 已下载章数，null = 还在数
  int? _downloaded;

  /// 当前磁盘上已缓存的章号集合（用来把「曾经失败但已补上」的章从失败清单里剔掉）
  Set<int> _cachedNow = const <int>{};

  /// 只有用过听书的人才需要「顺便缓存音频」这个选项
  bool get _audioAvailable =>
      widget.allowAudioToggle &&
      (widget.alwaysShowAudio || app.settings.ttsEnabled);

  /// 这个面板从「分享」入口打开：只补缺并导出分享，没有单独的下载意图。
  bool get _shareOnly => widget.shareTargets != null;

  List<int> get _targets => widget.shareTargets ?? widget.range.targets;

  Set<int> get _targetSet => (_activeTargets ?? _targets)
      .where((i) => i >= 0 && i < _chapters)
      .toSet();

  int get _cachedTargetCount => _targetSet.where(_cachedNow.contains).length;

  int get _chapters => widget.item.chapters.length;

  int get _currentIndex =>
      _chapters == 0 ? 0 : widget.item.chapterIndex.clamp(0, _chapters - 1);

  @override
  void initState() {
    super.initState();
    // 调用方明确「不要开关、就是要音频」（听书面板里的"下载本章"）时，
    // 不再受「用过听书」这个前置条件限制。
    _audio =
        widget.defaultAudio &&
        (widget.allowAudioToggle ? _audioAvailable : true);
    offline.addListener(_onProgress);
    _refreshCount();
    if (widget.shareTargets != null) {
      // 用户点的是「分享」：进来就把缺的补齐，下完自动调起分享
      _sharing = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _run(share: true);
      });
    }
  }

  @override
  void dispose() {
    offline.removeListener(_onProgress);
    super.dispose();
  }

  void _onProgress() {
    if (mounted) setState(() {});
  }

  void _setNotice(
    String? message, {
    bool error = true,
    bool showTasks = false,
  }) {
    if (!mounted) return;
    setState(() {
      _notice = message;
      _noticeIsError = error;
      _noticeCanOpenTasks = showTasks;
    });
  }

  void _openTasks() {
    final nav = Navigator.of(context);
    nav.pop();
    nav.push(
      MaterialPageRoute<void>(builder: (_) => const DownloadTasksPage()),
    );
  }

  Future<void> _refreshCount() async {
    try {
      final cached = await app.cachedIndexSet(widget.item);
      if (mounted) {
        setState(() {
          _cachedNow = cached;
          _downloaded = cached.length;
        });
      }
    } catch (_) {
      // 数已缓存章数失败不影响下载/分享主流程，下次进度刷新还会再数。
    }
  }

  /// 下载 / 重试收尾统一刷新真实缓存数量，再决定完成态还是就地报错。
  ///
  /// 返回 true 表示可以继续自动分享。取消、通用失败、权限中断都不会走到分享。
  Future<bool> _settleDownload({
    required File? file,
    required String failurePrefix,
  }) async {
    await _refreshCount();
    if (!mounted) return false;
    final p = offline.progress;
    if (downloadProgressFailed(p)) {
      final reason = _cleanDownloadError(p?.error);
      setState(() {
        _started = false;
        _done = false;
        _sharing = false;
        _txt = null;
        _activeTargets = null;
        _notice = '$failurePrefix：${reason.isEmpty ? '请稍后重试' : reason}';
        _noticeIsError = true;
        _noticeCanOpenTasks = false;
      });
      return false;
    }
    final cancelled = downloadProgressCancelled(p);
    setState(() {
      _done = true;
      _txt = file;
      _notice = null;
      _noticeIsError = false;
      _noticeCanOpenTasks = false;
      if (cancelled) _sharing = false;
    });
    return file != null && !cancelled;
  }

  /// 分享入口缺章时，先把缺的补齐。补齐后若仍有章节没拿到，不替用户静默
  /// 发出残缺文件；面板里保留导出文件和手动分享按钮，让用户明确选择。
  Future<void> _autoShareIfComplete(File file) async {
    final remaining = _targetSet.length - _cachedTargetCount;
    if (remaining > 0) {
      _setNotice('本次还有 $remaining 章未完成，未自动分享。可补齐后重试，或确认后手动分享。', error: false);
      return;
    }
    await _shareFile(file);
  }

  /// 本次跑完后真正失败、还没补上的章（升序）。用于显示并支持「重试失败章节」。
  List<int> get _failedPending {
    final p = offline.progress;
    if (p == null) return const <int>[];
    return pendingFailedIndexes(failed: p.failedIndexes, cached: _cachedNow);
  }

  /// 只补上次失败的那几章。已缓存的自动秒过，跑完刷新计数。
  Future<void> _retryFailed() async {
    final idx = _failedPending;
    if (idx.isEmpty || _launching) return;
    if (offline.running) {
      _setNotice(_runningNotice, error: false, showTasks: true);
      return;
    }
    final exportTargets = (_targetSet.toList()..sort());
    _launching = true;
    setState(() {
      _started = true;
      _done = false;
      _sharing = false;
      _txt = null;
      _activeTargets = exportTargets;
      _notice = null;
      _noticeIsError = false;
      _noticeCanOpenTasks = false;
    });
    File? file;
    Object? err;
    try {
      file = await offline.retryChapters(
        widget.item,
        indexes: idx,
        audio: _audio,
        exportFormat: _format,
        // 补章后导出的仍是用户原本选定的整段内容，不只是刚重试的那几章。
        exportIndexes: exportTargets,
      );
    } catch (e) {
      err = e;
    } finally {
      _launching = false;
    }
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _started = false;
        _done = false;
        _txt = null;
        _activeTargets = null;
        _notice = '重试失败：${_downloadActionErrorText(err)}';
        _noticeIsError = true;
        _noticeCanOpenTasks = false;
      });
      return;
    }
    await _settleDownload(file: file, failurePrefix: '重试失败');
  }

  Future<void> _run({bool share = false}) async {
    final wantsShare = share || _sharing;
    if (offline.running) {
      if (wantsShare && _sharing) {
        setState(() => _sharing = false);
      }
      _setNotice(
        wantsShare ? _runningShareNotice : _runningNotice,
        error: false,
        showTasks: true,
      );
      return;
    }
    if (_launching) return;
    // 普通下载从面板范围重来；登录后的分享重跑则沿用分享当时的目标。
    final picks = _activeTargets == null
        ? (_targets.where((i) => i >= 0 && i < _chapters).toSet().toList()
            ..sort())
        : (_targetSet.toList()..sort());
    _launching = true;
    setState(() {
      _started = true;
      _done = false;
      _sharing = share;
      _txt = null;
      _activeTargets = picks;
      _notice = null;
      _noticeIsError = false;
      _noticeCanOpenTasks = false;
      if (share) _audio = false;
    });
    File? file;
    Object? err;
    try {
      file = await offline.downloadChapters(
        widget.item,
        indexes: picks,
        audio: _audio,
        // 下完顺手导出：分享这条路直接用它，普通下载也让用户点一下就能发出去
        exportFormat: _format,
        exportIndexes: picks,
      );
    } catch (e) {
      err = e;
    } finally {
      _launching = false;
    }
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _started = false;
        _done = false;
        _sharing = false;
        _txt = null;
        _activeTargets = null;
        _notice = '下载失败：${_downloadActionErrorText(err)}';
        _noticeIsError = true;
        _noticeCanOpenTasks = false;
      });
      return;
    }
    final canShare = await _settleDownload(file: file, failurePrefix: '下载失败');
    if (!mounted) return;
    if (share && canShare && file != null) await _autoShareIfComplete(file);
  }

  Future<void> _shareFile(File f) async {
    if (_notice != null) _setNotice(null);
    try {
      final ok = await Native.shareFile(f.path, subject: widget.item.book.name);
      if (!ok && mounted) {
        _setNotice('没有找到可以接收文件的应用');
      }
    } catch (e) {
      if (mounted) _setNotice('分享失败：$e');
    }
  }

  /// 被「付费章 / 未登录」拦停后直接就地登录，然后原样重跑这次下载。
  ///
  /// 菠萝包走 App 接口登录（手机号 + 密码换会话），**不开 WebView**：
  /// 网页登录要过腾讯滑块，而且网页端对付费章只返回一张订阅提示图。
  Future<void> _login() async {
    final src = sources.sourceByUrl(widget.item.book.sourceUrl);
    if (src == null) return;
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => AccountsPage(
          focus: src.goSite == 'sfacg'
              ? 'sf'
              : src.goSite == 'ciweimao'
              ? 'cwm'
              : 'source',
          source: src,
          popOnLogin: true,
        ),
      ),
    );
    if (!mounted) return;
    if (ok != true) return;
    final shouldShare = _sharing;
    await (shouldShare ? _run(share: true) : _run());
  }

  /// 分享整本 / 分享本章。
  ///
  /// 已下载的部分不去重下——直接拿本地文件拼 TXT 发出去；
  /// 有缺章才走下载流程，下完自动分享。
  Future<void> _share({required bool wholeBook}) async {
    if (_launching) return;
    if (offline.running) {
      _setNotice(_runningShareNotice, error: false, showTasks: true);
      return;
    }
    final targets = wholeBook
        ? [for (var i = 0; i < _chapters; i++) i]
        : [_currentIndex];
    if (targets.isEmpty) return;
    _launching = true;
    if (_notice != null) _setNotice(null);
    try {
      // 只查要分享的这几章：分享一章不必枚举整个缓存目录。
      final cached = await app.cachedIndexSet(widget.item, only: targets);
      if (!mounted) return;

      if (targets.every(cached.contains)) {
        final f = await app.exportChapters(
          widget.item,
          targets,
          format: _format,
        );
        if (!mounted) return;
        setState(() => _txt = f);
        await _shareFile(f);
        return;
      }

      // 缺内容：补齐再分享（分享只要 TXT，音频强制关掉）
      setState(() {
        _started = true;
        _done = false;
        _audio = false;
        _sharing = true;
        _txt = null;
        _activeTargets = targets;
      });
      final f = await offline.downloadChapters(
        widget.item,
        indexes: targets,
        audio: false,
        exportFormat: _format,
        exportIndexes: targets,
      );
      if (!mounted) return;
      final canShare = await _settleDownload(file: f, failurePrefix: '分享失败');
      if (!mounted) return;
      if (canShare && f != null) await _autoShareIfComplete(f);
    } catch (e) {
      if (mounted) {
        setState(() {
          _started = false;
          _done = false;
          _sharing = false;
          _txt = null;
          _activeTargets = null;
          _notice = '分享失败：${_downloadActionErrorText(e)}';
          _noticeIsError = true;
          _noticeCanOpenTasks = false;
        });
      }
    } finally {
      _launching = false;
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final p = offline.progress;
    final running = _started && !_done;
    final total = _targetSet.length;
    final cachedTargets = _cachedTargetCount;
    final completionFailed = downloadProgressFailed(p);
    final completionCancelled = downloadProgressCancelled(p);
    final completionText = downloadCompletionMessage(
      progress: p,
      targetTotal: total,
      cachedTargets: cachedTargets,
    );
    // 有章节因「未登录 / 没买」被跳过，或整本被拦停：两种都给登录入口。
    final needAuth = p?.phase == '需要登录' || (p?.needsAuth ?? false);
    final completionPartial =
        !completionFailed && !needAuth && cachedTargets < total;
    final blockedByOtherTask = !_started && offline.running;
    final primaryLabel = _shareOnly
        ? (_notice != null && !blockedByOtherTask
              ? '重试下载并分享（$total 章）'
              : '下载并分享（$total 章）')
        : '开始下载（$total 章）';
    final notice = _notice ?? (blockedByOtherTask ? _runningNotice : null);
    final noticeIsError = _notice != null ? _noticeIsError : false;
    final noticeCanOpenTasks = _notice != null
        ? _noticeCanOpenTasks
        : blockedByOtherTask;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        20,
        10,
        20,
        MediaQuery.of(context).padding.bottom + 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_title, style: T.section),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(child: Text(widget.range.label, style: T.caption)),
              if (_downloaded != null && _chapters > 0)
                Text('已下载 $_downloaded/$_chapters 章', style: T.caption),
            ],
          ),
          if (notice != null) ...[
            const SizedBox(height: 12),
            _noticeCard(
              notice,
              error: noticeIsError,
              actionLabel: noticeCanOpenTasks ? '查看下载任务' : null,
              onAction: noticeCanOpenTasks ? _openTasks : null,
            ),
          ],
          const SizedBox(height: 16),

          if (!_started) ...[
            if (widget.allowShare) ...[
              _shareRow(),
              const SizedBox(height: 14),
              Divider(height: 1, color: AppColors.line),
              const SizedBox(height: 14),
            ],
            _row(
              icon: IosIcons.description_outlined,
              title: '下载正文',
              trailing: Icon(
                IosIcons.check_circle_rounded,
                size: 20,
                color: AppColors.accent,
              ),
            ),
            const SizedBox(height: 16),
            _formatPicker(),
            if (_audioAvailable) ...[
              const SizedBox(height: 14),
              _row(
                icon: IosIcons.graphic_eq_rounded,
                title: '同时下载朗读音频',
                trailing: GlassToggle(
                  value: _audio,
                  onChanged: (v) => setState(() => _audio = v),
                ),
              ),
            ],
            const SizedBox(height: 14),
            SizedBox(
              height: 46,
              width: double.infinity,
              child: FilledButton(
                onPressed: blockedByOtherTask
                    ? null
                    : (_shareOnly ? () => _run(share: true) : () => _run()),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.accent,
                  shape: Ios27Radii.shape(Ios27Radii.pill),
                ),
                child: Text(
                  primaryLabel,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ] else if (running) ...[
            ClipPath(
              clipper: Ios27Radii.clipper(Ios27Radii.xs),
              child: LinearProgressIndicator(
                value: p?.ratio.clamp(0.0, 1.0),
                minHeight: 6,
                backgroundColor: AppColors.line,
                valueColor: AlwaysStoppedAnimation(AppColors.accent),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: Text(p?.detail ?? '准备中…', style: T.caption)),
                Pressable(
                  onTap: () => offline.cancel(),
                  child: Text(
                    '取消',
                    style: TextStyle(fontSize: 12.5, color: AppColors.inkSoft),
                  ),
                ),
              ],
            ),
          ] else ...[
            Row(
              children: [
                Icon(
                  needAuth
                      ? IosIcons.lock_outline_rounded
                      : completionFailed
                      ? IosIcons.error_outline_rounded
                      : (completionCancelled || completionPartial)
                      ? IosIcons.info_outline_rounded
                      : IosIcons.check_circle_rounded,
                  size: 20,
                  color: completionFailed
                      ? AppColors.danger
                      : (needAuth || completionCancelled || completionPartial)
                      ? AppColors.inkSoft
                      : AppColors.accent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    completionText,
                    style: const TextStyle(fontSize: 13.5, height: 1.5),
                  ),
                ),
              ],
            ),
            if ((p?.skipNote ?? '').isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                '跳过原因：${p!.skipNote}',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.45,
                  color: AppColors.inkSoft,
                ),
              ),
            ],
            // 有章节因权限被跳过（下载跑完了，只是缺一部分）：也给登录入口。
            // 登录后重跑，已下好的章秒过，只补真正缺的那些。
            // 整本被拦停（phase == '需要登录'）同样落进这条件。
            if (p?.phase == '需要登录' || (p?.needsAuth ?? false)) ...[
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                height: 44,
                child: FilledButton.icon(
                  onPressed: _login,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.accent,
                  ),
                  icon: const Icon(IosIcons.login_rounded, size: 18),
                  label: Text(
                    '登录书源后重试',
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ],
            // 有真正下载失败的章（网络 / 写入失败，权限类不在内）：只补这几章，
            // 不必让用户从「开始缓存」整本重来。
            if (_failedPending.isNotEmpty) ...[
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 44,
                child: OutlinedButton.icon(
                  onPressed: _retryFailed,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.accent,
                  ),
                  icon: const Icon(IosIcons.refresh_rounded, size: 18),
                  label: Text(
                    '重试失败章节（${_failedPending.length} 章）',
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                if (_txt != null)
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _shareFile(_txt!),
                      icon: const Icon(IosIcons.ios_share_rounded, size: 18),
                      label: Text('分享 ${_format.label}'),
                    ),
                  ),
                if (_txt != null) const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.accent,
                    ),
                    child: Text('完成', style: TextStyle(color: Colors.white)),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  String get _title {
    if (widget.shareTargets != null || _sharing) return '下载后分享';
    return '下载与分享';
  }

  /// 「分享整本 / 分享本章」两个入口。
  ///
  /// 有本地面板就能分享，不用先点下载——已下载的直接发，没下载的下完自动发。
  Widget _shareRow() {
    final chapterName = _chapters == 0
        ? ''
        : widget.item.chapters[_currentIndex].name;
    final blocked = offline.running || _launching;
    return Row(
      children: [
        Expanded(
          child: _shareButton(
            icon: IosIcons.menu_book_rounded,
            label: '分享整本',
            hint: _downloaded == null ? 'TXT' : '已下载 $_downloaded/$_chapters 章',
            onTap: blocked ? null : () => _share(wholeBook: true),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _shareButton(
            icon: IosIcons.ios_share_rounded,
            label: '分享本章',
            hint: chapterName.isEmpty ? 'TXT' : chapterName,
            onTap: blocked ? null : () => _share(wholeBook: false),
          ),
        ),
      ],
    );
  }

  /// 导出格式选择：TXT / EPUB / HTML 三段等宽胶囊。
  ///
  /// 三种格式的真实差别写在下方的提示行里 —— 不写清楚的话，用户只会
  /// 每次都选默认那个，「可选」等于没选。
  Widget _formatPicker() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: IosIcon(
                IosIcons.download_for_offline_outlined,
                size: 20,
                color: AppColors.inkSoft,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('导出格式', style: const TextStyle(fontSize: 14)),
                  const SizedBox(height: 2),
                  Text(_format.hint, style: T.caption.copyWith(height: 1.35)),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            for (final f in ExportFormat.values) ...[
              Expanded(
                // 【v1.32.0 错峰入场】四颗格式胶囊依次落位。
                // StaggerItem 必须放在 Expanded 里面：它自己不是 Flex 孩子，
                // 包在外面会丢掉 flex parentData。
                child: StaggerItem.maybe(
                  index: f.index,
                  group: 'export-format-row',
                  track: false,
                  child: Pressable(
                    onTap: () => setState(() => _format = f),
                    scale: 0.98,
                    child: Container(
                      height: 40,
                      alignment: Alignment.center,
                      decoration: ShapeDecoration(
                        color: _format == f
                            ? AppColors.accentSoft
                            : AppColors.surfaceAlt,
                        shape: Ios27Radii.shape(Ios27Radii.sm),
                      ),
                      child: Text(
                        f.label,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: _format == f
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: _format == f
                              ? AppColors.accent
                              : AppColors.inkSoft,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (f != ExportFormat.values.last) const SizedBox(width: 8),
            ],
          ],
        ),
      ],
    );
  }

  Widget _shareButton({
    required IconData icon,
    required String label,
    required String hint,
    required VoidCallback? onTap,
  }) {
    return Opacity(
      opacity: onTap == null ? 0.55 : 1,
      child: Pressable(
        onTap: onTap,
        scale: 0.98,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: ShapeDecoration(shape: Ios27Radii.shape(Ios27Radii.md)),
          child: Row(
            children: [
              IosIcon(icon, size: 18, color: AppColors.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      hint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _noticeCard(
    String message, {
    required bool error,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final iconColor = error ? AppColors.danger : AppColors.info;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              error
                  ? IosIcons.error_outline_rounded
                  : IosIcons.info_outline_rounded,
              size: 18,
              color: iconColor,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  message,
                  style: T.caption.copyWith(
                    color: error ? AppColors.danger : AppColors.ink,
                    fontWeight: FontWeight.w600,
                    height: 1.4,
                  ),
                ),
                if (actionLabel != null && onAction != null) ...[
                  const SizedBox(height: 2),
                  Pressable(
                    onTap: onAction,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        actionLabel,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.accent,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _row({
    required IconData icon,
    required String title,
    required Widget trailing,
  }) {
    return Row(
      children: [
        IosIcon(icon, size: 20, color: AppColors.inkSoft),
        const SizedBox(width: 10),
        Expanded(child: Text(title, style: const TextStyle(fontSize: 14))),
        trailing,
      ],
    );
  }
}

/// 弹一个只问「导出成什么格式」的轻量选择框。
///
/// 给不走下载面板的分享入口用（下载管理页里那些已移出书架的残余缓存）。
/// 返回 null = 用户取消。
Future<ExportFormat?> showExportFormatSheet(BuildContext context) {
  ThemeScope.watch(context);
  return showSheet<ExportFormat>(context, _FormatSheet());
}

class _FormatSheet extends StatefulWidget {
  @override
  State<_FormatSheet> createState() => _FormatSheetState();
}

class _FormatSheetState extends State<_FormatSheet> {
  ExportFormat _pick = ExportFormat.txt;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        10,
        20,
        MediaQuery.of(context).padding.bottom + 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('导出格式', style: T.section),
          const SizedBox(height: 14),
          for (final f in ExportFormat.values) ...[
            // 【v1.32.0 错峰入场】格式一项一项落位。
            StaggerItem.maybe(
              index: f.index,
              group: 'export-format',
              track: false,
              child: Pressable(
                onTap: () => setState(() => _pick = f),
                scale: 0.99,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: ShapeDecoration(
                    color: _pick == f
                        ? AppColors.accentSoft
                        : AppColors.surfaceAlt,
                    shape: Ios27Radii.shape(Ios27Radii.md),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              f.label,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: _pick == f
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: _pick == f
                                    ? AppColors.accent
                                    : AppColors.ink,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(f.hint, style: T.caption),
                          ],
                        ),
                      ),
                      if (_pick == f)
                        Icon(
                          IosIcons.check_circle_rounded,
                          size: 20,
                          color: AppColors.accent,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 6),
          SizedBox(
            height: 46,
            width: double.infinity,
            child: FilledButton(
              onPressed: () => Navigator.pop(context, _pick),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.accent,
                shape: Ios27Radii.shape(Ios27Radii.pill),
              ),
              child: Text(
                '导出并分享',
                style: TextStyle(fontSize: 15, color: Colors.white),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 分享一本书的 TXT —— 所有「分享」按钮最终都落到这里。
///
/// [indexes] 为空表示整本，否则只分享这几章（单章分享传一个下标）。
/// 整本都已下载时**直接导出本地文件就发**，不再弹下载面板、不再联网。
Future<void> shareBook(
  BuildContext context,
  ShelfItem item, {
  List<int>? indexes,
}) async {
  if (item.chapters.isEmpty) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('这本书还没有目录')));
    return;
  }
  if (offline.running) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('还有一个下载任务在跑，等它完成再分享')));
    return;
  }

  // 越界下标一律剔除：它导不出东西，也不能拿去访问章节表
  // （以前单传一个越界值会在这里 RangeError，混着传则会弹出范围错乱的面板）。
  final asked = indexes ?? [for (var i = 0; i < item.chapters.length; i++) i];
  final picks =
      asked.where((i) => i >= 0 && i < item.chapters.length).toSet().toList()
        ..sort();
  if (picks.isEmpty) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('要分享的章节不存在')));
    return;
  }

  try {
    // 预检只看要分享的这几章。整本扫描要枚举整个缓存目录，缓存大的
    // 时候（几万个文件）分享一章也得先等它列完；这里只需要看目标文件在不在。
    final cached = await app.cachedIndexSet(item, only: picks);
    if (!context.mounted) return;

    if (picks.every(cached.contains)) {
      // 全部已下载：先问格式，再直接导出，不再弹整个下载面板。
      final format = await showExportFormatSheet(context);
      if (format == null || !context.mounted) return;
      final f = await app.exportChapters(item, picks, format: format);
      if (!context.mounted) return;
      final ok = await Native.shareFile(f.path, subject: item.book.name);
      if (!ok && context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('没有找到可以接收文件的应用')));
      }
      return;
    }
  } catch (e) {
    _showDownloadActionError(context, '分享失败', e);
    return;
  }

  final label = picks.length == 1
      ? '《${item.book.name}》· ${item.chapters[picks.first].name}'
      : (picks.length == item.chapters.length
            ? '《${item.book.name}》整本 · 共 ${item.chapters.length} 章'
            : '《${item.book.name}》· 第 ${picks.first + 1}~${picks.last + 1} 章');
  await showDownloadSheet(
    context,
    item: item,
    range: DownloadRange(
      from: picks.first,
      to: picks.last,
      indexes: picks,
      label: label,
    ),
    allowAudioToggle: false,
    allowShare: false,
    shareTargets: picks,
  );
}

/// 打开某本书的「下载 / 分享」面板（书架长按、详情页的下载按钮都用它）。
Future<bool?> showBookIo(BuildContext context, ShelfItem item) {
  if (item.chapters.isEmpty) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('这本书还没有目录')));
    return Future.value(false);
  }
  return showDownloadSheet(
    context,
    item: item,
    range: DownloadRange(
      from: 0,
      to: item.chapters.length - 1,
      label: '《${item.book.name}》整本 · 共 ${item.chapters.length} 章',
    ),
  );
}

/// 整本分享（保持旧名字，阅读页 / 书架沿用）
Future<void> downloadThenShareTxt(BuildContext context, ShelfItem item) =>
    shareBook(context, item);
