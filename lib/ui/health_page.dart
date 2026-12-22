/// 书源体检：并发探测每个源是否还能搜到东西
library;

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../data/models.dart';
import '../data/source_repo.dart';
import '../main.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'motion/stagger.dart';
import 'widgets.dart';

class HealthPage extends StatefulWidget {
  const HealthPage({super.key});

  @override
  State<HealthPage> createState() => _HealthPageState();
}

class _HealthPageState extends State<HealthPage> {
  final Map<String, SourceHealth> _result = {};
  final Map<String, bool> _running = {};
  bool _all = false;
  MediaKind _kind = MediaKind.novel;

  Future<void> _check(BookSource s) async {
    setState(() => _running[s.url] = true);
    final h = await sources.checkHealth(s);
    if (!mounted) return;
    setState(() {
      _result[s.url] = h;
      _running.remove(s.url);
    });
  }

  Future<void> _checkAll() async {
    // 只体检「已启用」的源：批量导入后库里可能有几百个源，
    // 把关闭的一起测要跑几十分钟，用户真正关心的是正在用的这些。
    final list = sources
        .byKind(_kind)
        .where((s) => s.enabled && s.canSearch)
        .toList();
    if (list.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('没有启用中的源，先在上面的列表里开启几个')));
      return;
    }
    setState(() => _all = true);
    var i = 0;
    final workers = List.generate(4, (_) async {
      while (true) {
        final k = i++;
        if (k >= list.length) return;
        final s = list[k];
        if (!mounted) return;
        setState(() => _running[s.url] = true);
        final h = await sources.checkHealth(s);
        if (!mounted) return;
        setState(() {
          _result[s.url] = h;
          _running.remove(s.url);
        });
      }
    });
    await Future.wait(workers);
    if (mounted) setState(() => _all = false);
  }

  Future<void> _autoDisableDead() async {
    final dead = _result.values
        .where((h) => h.state == SourceHealthState.dead)
        .map((h) => h.source.url)
        .toSet();
    if (dead.isEmpty) return;
    var n = 0;
    for (final s in sources.all) {
      if (dead.contains(s.url) && s.enabled) {
        s.enabled = false;
        n++;
      }
    }
    await sources.persist();
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已关闭 $n 个失效书源')));
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final list = sources.byKind(_kind);
    final okCount = list
        .where((s) => _result[s.url]?.state == SourceHealthState.ok)
        .length;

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
            Expanded(child: Text('书源体检', style: T.title)),
            TextButton(
              onPressed: _all ? null : _checkAll,
              child: _all
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('全部检测'),
            ),
          ],
        ),
      ),
      content: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16 + tabletSideInset(context),
                topInset + 6,
                16 + tabletSideInset(context),
                10,
              ),
              child: Row(
                children: [
                  _tab('小说', MediaKind.novel),
                  const SizedBox(width: 8),
                  _tab('漫画', MediaKind.comic),
                  const Spacer(),
                  Text(
                    '${_result.length}/${list.length} 已检测',
                    style: T.caption,
                  ),
                ],
              ),
            ),
          ),
          if (list.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyHint(
                icon: IosIcons.hub_outlined,
                title: _kind == MediaKind.comic ? '还没有漫画源' : '还没有小说源',
                hint: _kind == MediaKind.comic
                    ? '去「书源管理 → 导入书源」粘贴漫画源 JSON。'
                    : '内置源在「书源管理」里可以开启。',
              ),
            )
          else
            SliverPadding(
              // 【v1.26.38】平板两侧补足让边，源列表收到 720 居中。
              padding: EdgeInsets.only(
                bottom: 28,
                left: tabletSideInset(context),
                right: tabletSideInset(context),
              ),
              sliver: SliverList.builder(
                itemCount: list.length + 1,
                itemBuilder: (context, i) {
                  if (i == list.length) {
                    return _footer(okCount, list.length);
                  }
                  final s = list[i];
                  // 【v1.32.0 错峰入场】头两屏逐行落位；切到另一个分类时
                  // 换一张表重新入场。
                  return StaggerItem.maybe(
                    index: i,
                    group: 'health:${_kind.name}',
                    child: _row(s),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _tab(String label, MediaKind k) {
    final active = _kind == k;
    return Pressable(
      onTap: () => setState(() => _kind = k),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: ShapeDecoration(
          color: active ? AppColors.accentSoft : Colors.transparent,
          shape: Ios27Radii.shape(Ios27Radii.pill),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: active ? AppColors.accent : AppColors.inkSoft,
          ),
        ),
      ),
    );
  }

  Widget _row(BookSource s) {
    final h = _result[s.url];
    final busy = _running[s.url] == true;
    final (label, color) = switch (h?.state) {
      SourceHealthState.ok => ('可用', AppColors.accent),
      SourceHealthState.empty => ('能连但无结果', AppColors.inkSoft),
      SourceHealthState.dead => ('失效', AppColors.danger),
      null => (s.enabled ? '未检测' : '已关闭', AppColors.inkFaint),
    };

    return Pressable(
      onTap: busy ? null : () => _check(s),
      scale: 0.995,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: AppColors.line)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14, height: 1.4),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    h == null ? s.host : '${s.host} · ${h.ms} ms',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.caption,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            if (busy)
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 1.8),
              )
            else
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  color: color,
                  fontWeight: FontWeight.w500,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _footer(int ok, int total) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$ok / $total 可用', style: T.body),
          const SizedBox(height: 10),
          Text(
            '检测只发一次搜索请求，能返回结构化结果才算可用。\n'
            '「能连但无结果」多数是站点改了结构或关键词不是它擅长的题材，不代表一定坏了。',
            style: T.caption,
          ),
          if (_result.values.any((h) => h.state == SourceHealthState.dead)) ...[
            const SizedBox(height: 16),
            GhostButton(
              label: '关闭全部失效源',
              icon: IosIcons.cleaning_services_outlined,
              onTap: _autoDisableDead,
            ),
          ],
        ],
      ),
    );
  }
}
