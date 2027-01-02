/// 源商店：从公开的 Legado 书源仓库拉取规则，并让它们跟着上游更新。
///
/// 说明写得很直白：这些仓库的规则里有相当一部分依赖 JS 脚本，
/// 本引擎只支持 CSS 选择器规则，导入后可能没有结果 —— 用「书源体检」能立刻看出来。
///
/// 【一次性导入 vs 订阅更新】
/// 手动点「导入」是把那一刻的规则抄进本地，之后上游再改就跟不上了。
/// 打开某个仓库的「自动更新」之后，应用启动时（12 小时间隔）会重新拉
/// 这一份，比对规则指纹，只把**变了的**写回内置源：
///   * 用户自己导入的源不碰；
///   * 用户对这个源的启用 / 关闭状态保留；
///   * 上游删掉的源不删本地，只标记「上游已移除」，免得书架里的书取不到正文。
library;

import 'dart:async';

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../data/net.dart';
import '../data/source_sync.dart';
import '../main.dart';
import 'glass/glass_components.dart';
import 'health_page.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'motion/stagger.dart';

class SourceStorePage extends StatefulWidget {
  const SourceStorePage({super.key});

  @override
  State<SourceStorePage> createState() => _SourceStorePageState();
}

class _SourceStorePageState extends State<SourceStorePage> {
  final Set<String> _busy = {};
  final Set<String> _toggleBusyUrls = {};
  bool _allToggleBusy = false;
  bool _syncing = false;
  bool _synced = false;
  String _note = '';

  Future<void> _setAllSubs(bool v) async {
    if (_allToggleBusy) return;
    setState(() => _allToggleBusy = true);
    final snapshot = {for (final s in sources.subscriptions) s.url: s.enabled};
    try {
      for (final s in sources.subscriptions) {
        await sources.setSubscriptionEnabled(s.url, v);
      }
      if (mounted) setState(() {});
    } catch (e) {
      // 中途某一份写盘失败：把前面已经成功的也一起退回，避免一半开一半关。
      for (final s in sources.subscriptions) {
        final old = snapshot[s.url];
        if (old != null && s.enabled != old) {
          try {
            await sources.setSubscriptionEnabled(s.url, old);
          } catch (_) {}
        }
      }
      if (mounted) {
        setState(() {});
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存订阅开关失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _allToggleBusy = false);
    }
  }

  Future<void> _toggleSub(String url, bool v) async {
    if (_toggleBusyUrls.contains(url)) return;
    setState(() => _toggleBusyUrls.add(url));
    try {
      await sources.setSubscriptionEnabled(url, v);
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) {
        setState(() {});
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存订阅开关失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _toggleBusyUrls.remove(url));
    }
  }

  Future<void> _import(String url) async {
    if (_busy.contains(url)) return;
    setState(() => _busy.add(url));
    try {
      final res = await Net.get(url, timeout: const Duration(seconds: 25));
      if (res.status >= 400) throw Exception('HTTP ${res.status}');
      final n = await sources.importFromJson(res.body);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          persist: false,
          content: Text('已导入 $n 个书源，去「书源管理」启用'),
          action: SnackBarAction(label: '去体检', onPressed: _openHealth),
        ),
      );
      setState(() {});
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('导入失败：$err')));
    } finally {
      if (mounted) setState(() => _busy.remove(url));
    }
  }

  /// 跳到「书源体检」页：导入后立刻看看哪些源是红色的。
  void _openHealth() {
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const HealthPage()));
  }

  /// 立即检查全部订阅，把变了的规则写回。
  Future<void> _syncNow() async {
    if (_syncing) return;
    setState(() {
      _synced = false;
      _syncing = true;
      _note = '';
    });
    try {
      final r = await sources.syncSources(
        force: true,
        onProgress: (n) {
          if (mounted) setState(() => _note = n);
        },
      );
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _note = r.summary;
        _synced = r.failed.isEmpty;
      });
      final msg = r.failed.isEmpty
          ? r.summary
          : '${r.summary}；${r.failed.length} 份没拉到：${r.failed.first}';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _note = '同步失败';
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('同步失败：$err')));
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final subs = sources.subscriptions;
    final allOn = subs.isNotEmpty && subs.every((s) => s.enabled);

    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
        child: Row(
          children: [
            const NavBack(),
            const SizedBox(width: 4),
            Expanded(child: Text('源商店', style: T.title)),
            TextButton(
              onPressed: _syncing ? null : _syncNow,
              child: _syncing
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('立即检查'),
            ),
          ],
        ),
      ),
      content: ListView(
        // 【v1.26.38】平板上两侧各让出 `side`，内容列收到 720 居中。
        padding: EdgeInsets.only(
          top: topInset,
          bottom: 30,
          left: tabletSideInset(context),
          right: tabletSideInset(context),
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '这些是公开的 Legado 书源仓库。导入前请先看清两件事：\n\n'
                  '1. 站点要能访问。轻小说文库、ESJ、真白萌、哔哩轻小说在中国大陆直连基本不通。\n'
                  '2. 规则要能解析。本引擎只支持 CSS 选择器 + 简单管道，遇到 @js: 规则会取不到值。\n\n'
                  '导入后建议先跑一次「书源体检」，红色的直接关掉。',
                  style: T.caption,
                ),
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _openHealth,
                    icon: Icon(
                      IosIcons.monitor_heart_outlined,
                      size: 18,
                      color: AppColors.accent,
                    ),
                    label: const Text('去书源体检'),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: AppColors.accent,
                      textStyle: const TextStyle(fontSize: 13),
                    ),
                  ),
                ),
              ],
            ),
          ),
          // 【v1.32.0 错峰入场】总开关卡先落位，订阅仓库一张一张跟上。
          StaggerItem(
            index: 0,
            group: 'store',
            child: _syncCard(allOn, subs.length),
          ),
          for (var i = 0; i < subs.length; i++)
            StaggerItem.maybe(
              index: i + 1,
              group: 'store',
              child: _row(subs[i]),
            ),
        ],
      ),
    );
  }

  /// 「自动更新」总开关 + 上次更新时间。
  Widget _syncCard(bool allOn, int total) {
    final at = sources.lastSyncAt;
    final when = at == 0
        ? '还没同步过'
        : _ago(DateTime.fromMillisecondsSinceEpoch(at * 1000));
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(IosIcons.sync_rounded, size: 19, color: AppColors.accent),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '自动更新规则',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _note.isEmpty
                          ? '启动时检查（12 小时间隔）· 默认 4 个并行下载 · $when'
                          : _note,
                      style: T.caption,
                    ),
                    if (_syncing || _synced)
                      TaskProgress(label: '同步书源', success: _synced,
                        budget: const Duration(seconds: 15)),
                  ],
                ),
              ),
              GlassToggle(
                value: allOn,
                onChanged: _allToggleBusy
                    ? null
                    : (v) => unawaited(_setAllSubs(v)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '更新只改内置规则，不会覆盖你导入的源。实测通过的新源首次会默认打开；'
            '你手动关掉之后，后续更新不会再把它重新打开。\n'
            '下载时切到后台会挂通知栏继续跑，多个订阅并行拉；系统强行杀进程仍会中断。\n'
            '上游删掉的源会标成「已移除」但不删除 —— 书架里用它的书还要靠这份规则取正文。',
            style: T.caption,
          ),
        ],
      ),
    );
  }

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return '刚刚';
    if (d.inHours < 1) return '${d.inMinutes} 分钟前';
    if (d.inDays < 1) return '${d.inHours} 小时前';
    return '${d.inDays} 天前';
  }

  Widget _row(SourceSubscription sub) {
    final name = sub.name;
    final url = sub.url;
    final kind = sub.kind;
    final auto = sub.enabled;
    final busy = _busy.contains(url);

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: ShapeDecoration(
              color: AppColors.surfaceAlt,
              shape: Ios27Radii.shape(Ios27Radii.inner(Ios27Radii.md, 13)),
            ),
            child: Text(
              kind,
              style: TextStyle(fontSize: 10.5, color: AppColors.inkSoft),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(auto ? '自动更新已开启' : '仅手动导入', style: T.caption),
              ],
            ),
          ),
          GlassToggle(
            value: auto,
            onChanged: _toggleBusyUrls.contains(url)
                ? null
                : (v) => unawaited(_toggleSub(url, v)),
          ),
          busy
              ? const Padding(
                  padding: EdgeInsets.all(10),
                  child: SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : IconButton(
                  onPressed: () => _import(url),
                  icon: IosIcon(
                    IosIcons.download_rounded,
                    size: 20,
                    color: AppColors.accent,
                  ),
                  tooltip: '导入一次',
                ),
        ],
      ),
    );
  }
}
