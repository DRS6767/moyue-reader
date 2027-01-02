///
/// 两件事：① 管多组接口档案（快速切换）；② 讲清楚免费源不稳定、建议自备 API。
///
/// 页面顶部常驻不稳定性提示条（**不提供关闭**）：这里是配置的唯一入口，
/// 提示消失了用户就再也没机会知道「免费源随时会挂」。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../ui/ios27/spring_slider.dart';

import '../../core/bus.dart' show toast;
import '../../core/ios27.dart';
import '../../core/layout.dart';
import '../../core/theme.dart';
import '../../ui/glass/glass_components.dart' show GlassToggle;
import '../../ui/ios27/icons.dart';
import '../../ui/ios27/page_chrome.dart';
import '../../ui/ios27/tablet.dart';
import '../../ui/motion/stagger.dart';
import '../../ui/widgets.dart' show Pressable, showSheet;
import '../config/free_sources.dart';
import '../config/model_pick.dart';
import '../config/profile.dart';
import '../config/profile_store.dart';
import '../config/ui_prefs.dart';
import '../core/agent_memory.dart' show AgentMemory;
import '../core/llm_fc.dart';
import '../core/memory_doc.dart' show parseMemoryDoc;
import 'memory_editor_page.dart' show showMemoryEditor;
import 'model_pick_sheet.dart' show showModelPicker;
import '../search/index_warmer.dart';
import '../search/zlib_account.dart';
import '../search/zlib_eapi.dart';
import '../tools/tool_patch.dart';
import 'widgets/assistant_widgets.dart'
    show FreeSourceBanner, PanelCard, confirmDestructive;

class AssistantSettingsPage extends StatefulWidget {
  const AssistantSettingsPage({super.key});

  @override
  State<AssistantSettingsPage> createState() => _AssistantSettingsPageState();
}

class _AssistantSettingsPageState extends State<AssistantSettingsPage> {
  final _store = ProfileStore.instance;
  final _zlib = ZlibAccount.instance;
  final _warm = IndexWarmer.instance;

  bool _testing = false;
  bool? _testOk;
  String _testMsg = '';
  bool _detectingCtx = false;
  String _ctxMsg = '';

  @override
  void initState() {
    super.initState();
    _store.addListener(_onStore);
    _zlib.addListener(_onStore);
    // 预热状态（还剩几个关键词、这一轮补到几条）由它自己算，页面只负责显示。
    _warm.addListener(_onStore);
    unawaited(_warm.refresh());
    unawaited(_refreshMemoryCount());
    // 打开设置页时后台探一次上游 /models 的上下文窗口；不阻塞首帧。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_autoDetectContext());
    });
  }

  void _onStore() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _store.removeListener(_onStore);
    _zlib.removeListener(_onStore);
    _warm.removeListener(_onStore);
    super.dispose();
  }

  Future<void> _test() async {
    final p = _store.active;
    if (p == null || !p.usable) {
      setState(() {
        _testOk = false;
        _testMsg = '还没有填接口地址或模型名。';
      });
      return;
    }
    setState(() {
      _testing = true;
      _testOk = null;
      _testMsg = '';
    });
    final sw = Stopwatch()..start();
    try {
      final c = LlmFcClient(
        baseUrl: p.baseUrl,
        apiKey: p.apiKey,
        model: p.model,
        maxTokens: 64,
        timeout: const Duration(seconds: 45),
      );
      try {
        final r = await c.ping();
        if (!mounted) return;
        setState(() {
          _testOk = true;
          _testMsg =
              '通了，用时 ${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s。'
              '模型回复：${r.length > 60 ? '${r.substring(0, 60)}…' : r}';
        });
      } finally {
        c.dispose();
      }
    } catch (e) {
      if (!mounted) return;
      final hint = _hintFor('$e');
      setState(() {
        _testOk = false;
        _testMsg = '${_clean('$e')}${hint.isEmpty ? '' : '\n$hint'}';
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  /// 打开设置页时自动检测当前档案的上下文窗口（已检测到就不打扰）。
  Future<void> _autoDetectContext() async {
    final p = _store.active;
    if (p == null ||
        !p.usable ||
        (p.contextWindow > 0 && p.modelMaxOutput > 0)) {
      return;
    }
    await _detectContext(p, quiet: true);
  }

  /// 问上游 `/models` 要当前模型的上下文窗口并落盘。
  Future<void> _detectContext(AiProfile p, {bool quiet = false}) async {
    if (_detectingCtx) return;
    if (!p.usable) {
      if (!quiet && mounted) {
        setState(() => _ctxMsg = '还没有填接口地址或模型名。');
      }
      return;
    }
    if (mounted) {
      setState(() {
        _detectingCtx = true;
        if (!quiet) _ctxMsg = '';
      });
    }
    try {
      final info = await LlmFcClient.fetchModelInfo(
        baseUrl: p.baseUrl,
        apiKey: p.apiKey,
        model: p.model,
      );
      if (!mounted) return;
      final cw = info?.contextWindow;
      final out = info?.maxOutputTokens;
      final hasCw = cw != null && cw > 0;
      final hasOut = out != null && out > 0;
      if (hasCw || hasOut) {
        AiProfile? live;
        for (final x in _store.profiles) {
          if (x.id == p.id) {
            live = x;
            break;
          }
        }
        var next = live ?? p;
        if (cw != null && cw > 0) {
          next = next.copyWith(contextWindow: cw);
        }
        if (out != null && out > 0) {
          next = next.copyWith(modelMaxOutput: out);
          if (next.maxTokens == 4096 && out > 4096) {
            next = next.copyWith(
              maxTokens: out > 16384 ? 16384 : out,
            );
          }
        }
        await _store.upsert(next);
        if (mounted) {
          final parts = <String>[];
          if (cw != null && cw > 0) parts.add('${_fmtTokens(cw)} tokens');
          if (out != null && out > 0) parts.add('最大输出 ${_fmtTokens(out)}');
          setState(() => _ctxMsg = '已从上游 /models 读取：${parts.join(' · ')}');
        }
      } else {
        if (mounted) {
          setState(
            () => _ctxMsg =
                '上游 /models 没返回上下文窗口；默认按 ${_fmtTokens(AiProfile.defaultContextWindow)} 计算，可在编辑页手填。',
          );
        }
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => _ctxMsg =
              '检测失败：${_clean('$e')}；默认按 ${_fmtTokens(AiProfile.defaultContextWindow)} 计算。',
        );
      }
    } finally {
      if (mounted) setState(() => _detectingCtx = false);
    }
  }

  String _fmtTokens(int n) {
    if (n >= 1000000) {
      final m = n / 1000000;
      return '${m == m.roundToDouble() ? m.round() : m.toStringAsFixed(1)}M';
    }
    if (n >= 1000) {
      final k = n / 1000;
      return '${k == k.roundToDouble() ? k.round() : k.toStringAsFixed(1)}K';
    }
    return '$n';
  }

  /// 把异常里那一长串 socket 描述压短，留能看懂的部分
  String _clean(String e) {
    final s = e
        .replaceAll('LlmFcException: ', '')
        .replaceAll('Exception: ', '');
    return s.length > 220 ? '${s.substring(0, 220)}…' : s;
  }

  /// 常见失败给一句可操作的建议（不做超时重试，只提示）
  String _hintFor(String e) {
    final s = e.toLowerCase();
    if (s.contains('401') || s.contains('403') || s.contains('unauthor')) {
      return '密钥不对或没有权限：检查 API Key，有的免费源需要注册后才给 key。';
    }
    if (s.contains('404')) {
      return '接口地址可能少写或多写了 /v1：填到 /v1 为止，不用带 /chat/completions。';
    }
    if (s.contains('429')) {
      return '免费源限流了（429）。等一会儿再试，或换一个档案 / 换成自己的 API。';
    }
    if (s.contains('timeout') || s.contains('timed out')) {
      return '超时：免费源排队或网络不通。换档案试试，或用自己的 API。';
    }
    if (s.contains('socket') || s.contains('handshake') || s.contains('host')) {
      return '连不上主机：检查网络/代理；境外源可能需要换网络环境。';
    }
    if (s.contains('model')) {
      return '模型名可能不对：Kilo 只认 kilo-auto/* 与 :free 后缀，其它源看对应文档。';
    }
    return '';
  }

  // ---------------- 档案编辑 ----------------

  Future<void> _editProfile(AiProfile p) async {
    final edited = await Navigator.of(context).push<AiProfile>(
      MaterialPageRoute(builder: (_) => _ProfileEditPage(profile: p)),
    );
    if (edited == null) return;
    final changed =
        edited.baseUrl.trim() != p.baseUrl.trim() ||
        edited.model.trim() != p.model.trim();
    // 换了接口或模型：旧的上下文窗口不再可信，清零后重新探测。
    final toSave = changed
        ? edited.copyWith(contextWindow: 0, modelMaxOutput: 0)
        : edited;
    await _store.upsert(toSave);
    if (changed && toSave.usable) {
      unawaited(_detectContext(toSave, quiet: true));
    }
  }

  Future<void> _addProfile() async {
    final p = await _store.add();
    if (!mounted) return;
    await _editProfile(p);
  }

  /// 点档案下面那行模型名：拉这个渠道的模型列表，选一个立刻生效。
  ///
  /// 这是「每个模型都能被选择」的正门 —— 不用进编辑页、不用手打模型名。
  Future<void> _switchModel(AiProfile p) async {
    if (p.baseUrl.trim().isEmpty) {
      toast('这份配置还没填接口地址，点右边的笔先补上。');
      return;
    }
    final picked = await showModelPicker(
      context,
      baseUrl: p.baseUrl,
      apiKey: p.apiKey,
      current: p.model,
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    final m = picked.first;
    if (m == p.model) return;
    final updated = p.copyWith(model: m, contextWindow: 0, modelMaxOutput: 0);
    await _store.upsert(updated);
    if (mounted) toast('已切到 $m');
    if (updated.usable) unawaited(_detectContext(updated, quiet: true));
  }

  Future<void> _removeProfile(AiProfile p) async {
    if (_store.profiles.length <= 1) {
      toast('至少要留一份配置。');
      return;
    }
    final ok = await confirmDestructive(
      context,
      '删除配置「${p.name}」？密钥会一起从本机清掉。',
      ok: '删除',
    );
    if (!ok) return;
    await _store.remove(p.id);
  }

  Future<void> _restore() async {
    final n = await _store.restoreFreeSources();
    if (!mounted) return;
    toast(n == 0 ? '内置免费源都还在，没有需要补的。' : '已加回 $n 个内置免费源。');
  }

  // ---------------- 构建 ----------------

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 56.0;
    final topInset = PageChrome.topInsetOf(context, headH);

    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      contentMaxWidth: Layout.listMaxWidth,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 2, 16, 6),
        child: Row(
          children: [
            const NavBack(),
            Expanded(child: Text('AI 助手设置', style: T.display)),
          ],
        ),
      ),
      content: ListView(
        padding: EdgeInsets.only(
          top: topInset + 6,
          bottom: PageChrome.bottomInsetOf(context) + 28,
        ),
        children: [
          const FreeSourceBanner(),
          _profilesCard(),
          const SizedBox(height: 14),
          _zlibCard(),
          const SizedBox(height: 14),
          _testCard(),
          const SizedBox(height: 14),
          _genCard(),
          const SizedBox(height: 14),
          _warmCard(),
          const SizedBox(height: 14),
          _optionalCard(),
          const SizedBox(height: 14),
          _memoryCard(),
          const SizedBox(height: 14),
          _taskNotifyCard(),
          const SizedBox(height: 14),
          _toolsCard(),
          const SizedBox(height: 14),
          _steerCard(),
          const SizedBox(height: 14),
          _privacyCard(),
        ],
      ),
    );
  }

  Widget _profilesCard() {
    final active = _store.active;
    return PanelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('接口配置', style: T.section),
              const Spacer(),
              TextButton(
                onPressed: _addProfile,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('新增', style: TextStyle(fontSize: 13)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // 【v1.32.0 错峰入场】渠道一套一套落位。
          for (var i = 0; i < _store.profiles.length; i++)
            StaggerItem.maybe(
              index: i,
              group: 'ai-profiles',
              track: false,
              child: _profileRow(
                _store.profiles[i],
                selected: _store.profiles[i].id == active?.id,
              ),
            ),
          const SizedBox(height: 6),
          Divider(height: 1, color: AppColors.line),
          Row(
            children: [
              TextButton(
                onPressed: _restore,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('一键加回内置免费源', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _profileRow(AiProfile p, {required bool selected}) {
    final preset = _presetOf(p);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _store.setActive(p.id),
      onLongPress: () => _editProfile(p),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Row(
          children: [
            Icon(
              selected
                  ? IosIcons.check_circle_rounded
                  : IosIcons.circle_outlined,
              size: 16,
              color: selected ? AppColors.accent : AppColors.inkFaint,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          p.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      if (preset != null) ...[
                        const SizedBox(width: 6),
                        _tag('内置'),
                      ],
                      if (!p.usable) ...[
                        const SizedBox(width: 6),
                        _tag('未配置', warn: true),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  // 这一行同时也是「换模型」的入口：点它拉这个渠道的模型列表。
                  // 内置免费源挂着几十上百个模型（llm7 87 个、Kilo 461 个），
                  // 手打模型名打错一个字符就是 400，用户只会以为「源挂了」。
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _switchModel(p),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              '${p.model.isEmpty ? '（无模型）' : p.model}'
                              ' · ${_shortUrl(p.baseUrl)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10.5,
                                color: AppColors.inkFaint,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            IosIcons.swap_horiz_rounded,
                            size: 11,
                            color: AppColors.accent.withValues(alpha: 0.75),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            IconButton(
              onPressed: () => _editProfile(p),
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.all(4),
              constraints: const BoxConstraints(),
              icon: Icon(
                IosIcons.edit_note_rounded,
                size: 17,
                color: AppColors.inkFaint,
              ),
              tooltip: '编辑',
            ),
            IconButton(
              onPressed: () => _removeProfile(p),
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.all(4),
              constraints: const BoxConstraints(),
              icon: Icon(
                IosIcons.delete_outline_rounded,
                size: 16,
                color: AppColors.inkFaint,
              ),
              tooltip: '删除',
            ),
          ],
        ),
      ),
    );
  }

  FreeSourcePreset? _presetOf(AiProfile p) {
    for (final e in FreeSources.direct) {
      if (e.baseUrl == p.baseUrl) return e;
    }
    return null;
  }

  Widget _tag(String text, {bool warn = false}) {
    final c = warn ? AppColors.danger : AppColors.inkFaint;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(text, style: TextStyle(fontSize: 9.5, color: c)),
    );
  }

  String _shortUrl(String u) {
    var s = u.trim();
    s = s.replaceFirst('https://', '').replaceFirst('http://', '');
    if (s.endsWith('/')) s = s.substring(0, s.length - 1);
    return s;
  }

  // ---------------- Z-Library 账号 ----------------

  /// Z-Library 账号卡片：登录后「下载」才走 EAPI 直链（搜索不需要登录）。
  ///
  /// 密码**不落盘**：登录成功只保存换来的 remix 凭证。界面明确写出这一点。
  Widget _zlibCard() {
    final logged = _zlib.loggedIn;
    return PanelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('Z-Library 账号', style: T.section),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: (logged ? AppColors.success : AppColors.inkFaint)
                      .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  logged ? '已登录' : '未登录',
                  style: TextStyle(
                    fontSize: 9.5,
                    color: logged
                        ? AppColors.success
                        : AppColors.inkFaint,
                  ),
                ),
              ),
              const Spacer(),
              if (logged) ...[
                TextButton(
                  onPressed: _loginZlib,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    '换域名',
                    style: TextStyle(fontSize: 12, color: AppColors.inkSoft),
                  ),
                ),
                TextButton(
                  onPressed: _logoutZlib,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    '退出',
                    style: TextStyle(fontSize: 12, color: AppColors.inkSoft),
                  ),
                ),
              ] else
                FilledButton(
                  onPressed: _loginZlib,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.accent,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                  ),
                  child: const Text('登录', style: TextStyle(fontSize: 13)),
                ),
            ],
          ),
          if (logged) ...[
            const SizedBox(height: 4),
            Text(
              '账号 ${_zlib.email.isEmpty ? '（未记录邮箱）' : _zlib.email}',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.5,
                color: AppColors.inkFaint,
              ),
            ),
            if (_zlib.domain.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  '当前域名：${_zlib.domain}',
                  style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Future<void> _loginZlib() async {
    // 用标准玻璃 sheet（自带暗色遮罩 + 玻璃背板），不要裸 showModalBottomSheet
    // + Colors.transparent：那样弹窗内容会直接浮在设置页文字上，两层字叠在
    // 一起，读不清也点不准。
    //
    // 【v1.26.14】表单类弹窗再多给一层近不透明的底色：设置页背后是密集的
    // 标题/参数文字，玻璃默认只挡掉六成，模糊后的字影照样透上来，一眼看过去
    // 还是「两个东西重合」。模糊层本身保留，只是把 tint 调到几乎不透。
    final r = await showSheet<({String email, String password, String domain})>(
      context,
      const _ZlibLoginSheet(),
      tint: AppColors.surface.withValues(alpha: 0.985),
    );
    if (r == null || !mounted) return;
    setState(() => _testing = true);
    try {
      // 用户选中的镜像先落一次：下一次搜索/下载会优先用它，省掉一轮探测。
      // 选「自动」（空串）时不动已保存的域名，交给 login 自己按内置表逐个试。
      if (r.domain.trim().isNotEmpty) await _zlib.setDomain(r.domain.trim());
      final s = await ZlibEapi.login(
        email: r.email,
        password: r.password,
        preferredDomain: r.domain.trim().isEmpty
            ? _zlib.domain
            : r.domain.trim(),
      );
      await _zlib.saveSession(
        email: r.email,
        userId: s.userId,
        userKey: s.userKey,
        domain: s.domain,
      );
      if (!mounted) return;
      toast('已登录 Z-Library（${s.domain}）');
    } catch (e) {
      if (!mounted) return;
      final msg = e is ZlibEapiException ? e.message : '$e';
      // 把「全部域名不可达」和「账号密码错」分开说 —— 这两种失败用户能做
      // 的事完全不同（换镜像/换网络 vs 检查密码）。
      final hint = msg.contains('登录被拒') || msg.contains('账号')
          ? ''
          : '\n换一个镜像再试（登录框里能直接挑），或换网络 / 开代理。';
      toast('登录失败：$msg$hint');
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _logoutZlib() async {
    final ok = await confirmDestructive(
      context,
      '退出 Z-Library 账号？已下载的书不受影响。',
      ok: '退出',
    );
    if (!ok) return;
    await _zlib.logout();
    if (mounted) toast('已退出 Z-Library');
  }

  Widget _testCard() {
    return PanelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('连通测试', style: T.section),
              const Spacer(),
              if (_testing)
                SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.6,
                    valueColor: AlwaysStoppedAnimation(AppColors.accent),
                  ),
                )
              else
                FilledButton(
                  onPressed: _test,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.accent,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                  ),
                  child: const Text('测试', style: TextStyle(fontSize: 13)),
                ),
            ],
          ),
          if (_testMsg.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    _testOk == true
                        ? IosIcons.check_circle_rounded
                        : IosIcons.error_outline_rounded,
                    size: 14,
                    color: _testOk == true
                        ? AppColors.success
                        : AppColors.danger,
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    _testMsg,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.55,
                      color: _testOk == true
                          ? AppColors.success
                          : AppColors.danger,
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

  Widget _genCard() {
    final p = _store.active;
    if (p == null) return const SizedBox.shrink();
    return PanelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('生成参数', style: T.section),
          const SizedBox(height: 8),
          _slider(
            label: '温度',
            value: p.temperature,
            min: 0,
            max: 2,
            divisions: 20,
            display: p.temperature.toStringAsFixed(2),
            onChanged: (v) => _store.upsert(p.copyWith(temperature: v)),
          ),
          Row(
            children: [
              Text(
                '上下文窗口',
                style: TextStyle(fontSize: 12.5, color: AppColors.inkSoft),
              ),
              const Spacer(),
              Text(
                p.contextWindow > 0
                    ? '${_fmtTokens(p.contextWindow)} · 上游'
                    : '${_fmtTokens(p.effectiveContextWindow)} · 默认',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.accent,
                ),
              ),
              TextButton(
                onPressed: _detectingCtx ? null : () => _detectContext(p),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: _detectingCtx
                    ? const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(strokeWidth: 1.5),
                      )
                    : const Text('自动检测', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          if (_ctxMsg.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                _ctxMsg,
                style: TextStyle(
                  fontSize: 10.5,
                  height: 1.45,
                  color: AppColors.inkFaint,
                ),
              ),
            ),
          _slider(
            label: '上下文条数',
            value: p.contextMessages.toDouble().clamp(6, 2000),
            min: 6,
            max: 2000,
            divisions: 1994,
            display: '${p.contextMessages} 条',
            onChanged: (v) =>
                _store.upsert(p.copyWith(contextMessages: v.round())),
          ),
          _slider(
            label: '单次上限',
            value: p.maxTokens.toDouble().clamp(512, 32768),
            min: 512,
            max: 32768,
            divisions: 63,
            display: p.modelMaxOutput > 0
                ? '${p.maxTokens} / 模型 ${_fmtTokens(p.modelMaxOutput)}'
                : '${p.maxTokens}',
            onChanged: (v) => _store.upsert(p.copyWith(maxTokens: v.round())),
          ),
        ],
      ),
    );
  }

  Widget _slider({
    required String label,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required String display,
    required ValueChanged<double> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              label,
              style: TextStyle(fontSize: 12.5, color: AppColors.inkSoft),
            ),
            const Spacer(),
            Text(
              display,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.accent,
              ),
            ),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 2,
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            activeTrackColor: AppColors.accent,
            inactiveTrackColor: AppColors.line,
            thumbColor: Colors.white,
          ),
          child: SpringSlider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _warmCard() {
    final w = _warm;
    final pending = w.pendingKeywords;
    final on = w.enabled;
    return PanelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text('空闲索引预热', style: T.section)),
              GlassToggle(value: on, onChanged: (v) => w.setEnabled(v)),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      pending == 0 ? '索引已补齐，没有要补的关键词' : '还有 $pending 个关键词没扫完',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ink,
                      ),
                    ),
                    if (w.status.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        w.status,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.4,
                          color: AppColors.inkSoft,
                        ),
                      ),
                    ],
                    if (w.charging) ...[
                      const SizedBox(height: 3),
                      Text(
                        '已插电 · 不受时间窗限制',
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.4,
                          color: AppColors.accent,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              if (w.running)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    '预热中…',
                    style: TextStyle(fontSize: 12, color: AppColors.accent),
                  ),
                )
              else
                TextButton(
                  onPressed: on && pending > 0
                      ? () => unawaited(w.runNow())
                      : null,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('现在补一轮', style: TextStyle(fontSize: 12.5)),
                ),
            ],
          ),
          if (w.warmedCount > 0) ...[
            const SizedBox(height: 6),
            Text(
              '本次已补到 ${w.warmedCount} 条候选',
              style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
            ),
          ],
        ],
      ),
    );
  }

  Widget _optionalCard() {
    return PanelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('还有这些源（需自备 / 受限）', style: T.section),
          const SizedBox(height: 8),
          for (final s in FreeSources.limited)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          s.name,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: () => _addFromPreset(s),
                        child: Text(
                          '用它',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.accent,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${s.baseUrl}${s.model.isEmpty ? '' : ' · ${s.model}'}',
                    style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _addFromPreset(FreeSourcePreset s) async {
    final p = AiProfile(
      id: AiProfile.genProfileId(),
      name: s.name,
      baseUrl: s.baseUrl,
      apiKey: s.apiKey,
      model: s.model,
    );
    await _store.upsert(p);
    if (!mounted) return;
    await _editProfile(p);
  }

  /// 【v1.26.60】暂存引导的倒计时。这里改的是「输入框旁边那颗时钟键」
  /// 存进去的话多久自动发，不影响「直接点发送」的实时引导。
  /// 【v1.26.61】AI 记忆开关。开着时每轮对话后自动总结经验，下一轮注入；
  /// 记忆文件在「AI 产物 → AI 记忆.md」里，用户随时能点开改。
  Widget _memoryCard() {
    final prefs = AssistantPrefs.instance;
    final on = prefs.memoryEnabled;
    return PanelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text('AI 记忆', style: T.section)),
              GlassToggle(
                value: on,
                onChanged: (v) async {
                  await prefs.setMemoryEnabled(v);
                  if (mounted) setState(() {});
                },
              ),
            ],
          ),
          const SizedBox(height: 10),
          Pressable(
            onTap: () => _openMemory(),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: ShapeDecoration(
                color: AppColors.surfaceAlt,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(Ios27Radii.md),
                  side: BorderSide(color: AppColors.line, width: 0.5),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    IosIcons.article_outlined,
                    size: 16,
                    color: AppColors.accent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '打开 AI 记忆.md（可编辑）',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: AppColors.ink,
                      ),
                    ),
                  ),
                  if (_memEntries > 0)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Text(
                        '$_memEntries 条',
                        style: TextStyle(
                          fontSize: 11,
                          color: AppColors.inkFaint,
                        ),
                      ),
                    ),
                  Icon(
                    IosIcons.chevron_right_rounded,
                    size: 16,
                    color: AppColors.inkFaint,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 【v1.35.23】任务结果通知开关：后台时完成 / 失败 / 可能卡住发系统通知。
  ///
  /// 通知文案固定，不展示对话正文或报错原文（锁屏也不泄露）；应用在前台
  /// 时不发，避免打断正在看结果的人。
  Widget _taskNotifyCard() {
    final prefs = AssistantPrefs.instance;
    final on = prefs.taskNotifications;
    return PanelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text('任务结果通知', style: T.section)),
              GlassToggle(
                value: on,
                onChanged: (v) async {
                  await prefs.setTaskNotifications(v);
                  if (mounted) setState(() {});
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '应用在后台时，AI 对话完成、失败或长时间没有新进展（可能卡住）会发一条系统通知；'
            '通知只写结果类型，不带对话内容，点开回到 App。',
            style: TextStyle(fontSize: 12, height: 1.5, color: AppColors.inkSoft),
          ),
        ],
      ),
    );
  }

  /// 打开记忆文件的编辑页（懒加载：进设置页不读盘）。
  Future<void> _openMemory() async {
    await showMemoryEditor(context);
    await _refreshMemoryCount();
  }

  /// 记忆里当前有多少条非空条目。0 表示「还没记下任何东西」。
  int _memEntries = 0;

  Future<void> _refreshMemoryCount() async {
    try {
      final t = await AgentMemory.instance.read();
      final doc = parseMemoryDoc(t);
      var n = 0;
      for (final s in doc.order) {
        for (final l in doc.body[s] ?? const <String>[]) {
          if (l.trim().isNotEmpty) n++;
        }
      }
      if (mounted && n != _memEntries) setState(() => _memEntries = n);
    } catch (_) {}
  }

  /// 【v1.26.88】工具扩展：AI 临时改过的工具集都在这里，可单条删、可一键恢复默认。
  ///
  /// 「AI 能改自己的工具」听着危险，但它改的是**说明、参数、工具的增删**，
  /// 不是执行代码；所有改动都在这张卡里摊开给用户看，并且能一键清空。
  /// 这张卡的作用就是把「临时」变成可见、可撤销。
  Widget _toolsCard() {
    final book = ToolPatchBook.instance;
    return AnimatedBuilder(
      animation: book,
      builder: (context, _) {
        final list = book.patches;
        return PanelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: Text('工具扩展', style: T.section)),
                  if (list.isNotEmpty)
                    TextButton(
                      onPressed: _resetToolPatches,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        minimumSize: const Size(0, 30),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(
                        '恢复默认',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppColors.danger,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (list.isEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 11,
                  ),
                  decoration: ShapeDecoration(
                    color: AppColors.surfaceAlt,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(Ios27Radii.md),
                      side: BorderSide(color: AppColors.line, width: 0.5),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        IosIcons.tune_rounded,
                        size: 16,
                        color: AppColors.inkFaint,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '工具集是默认状态，AI 没改过任何东西。',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.inkFaint,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else ...[
                // 【v1.32.0 错峰入场】补丁一条一条落位。
                for (var i = 0; i < list.length; i++)
                  StaggerItem.maybe(
                    index: i,
                    group: 'tool-patches',
                    track: false,
                    child: _toolPatchRow(list[i]),
                  ),
                const SizedBox(height: 6),
                Text(
                  '共 ${list.length} / ${ToolPatchBook.maxPatches} 条。',
                  style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _toolPatchRow(ToolPatch p) {
    final warn = p.kind == ToolPatchKind.disable;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: _tag(p.kind.label, warn: warn),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  p.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  p.summary,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.4,
                    color: AppColors.inkFaint,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${p.createdBy == 'ai' ? 'AI 改的' : '你改的'} · ${_ago(p.at)}',
                  style: TextStyle(fontSize: 10, color: AppColors.inkFaint),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Pressable(
            onTap: () => _removeToolPatch(p),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(
                IosIcons.close_rounded,
                size: 16,
                color: AppColors.inkFaint,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _removeToolPatch(ToolPatch p) async {
    final ok = await ToolPatchBook.instance.remove(p.id);
    if (!mounted) return;
    toast(ok ? '已删掉这条补丁，下一个请求生效' : '这条补丁已经不在了');
  }

  Future<void> _resetToolPatches() async {
    final n = ToolPatchBook.instance.length;
    if (n == 0) return;
    final ok = await confirmDestructive(
      context,
      '清掉全部 $n 条工具补丁，工具集回到安装包自带的样子。\n'
      'AI 之后仍可以再改，这里随时能再清一次。',
      ok: '恢复默认',
    );
    if (!ok) return;
    final cleared = await ToolPatchBook.instance.clear();
    if (!mounted) return;
    toast('已恢复默认，清掉 $cleared 条补丁');
  }

  /// 补丁创建时间 → 「刚刚 / 5 分钟前 / 3 小时前 / 12-06」。
  static String _ago(int at) {
    if (at <= 0) return '时间未知';
    final d = DateTime.now().difference(
      DateTime.fromMillisecondsSinceEpoch(at),
    );
    if (d.inMinutes < 1) return '刚刚';
    if (d.inMinutes < 60) return '${d.inMinutes} 分钟前';
    if (d.inHours < 24) return '${d.inHours} 小时前';
    final t = DateTime.fromMillisecondsSinceEpoch(at);
    return '${t.month}-${t.day.toString().padLeft(2, '0')}';
  }

  Widget _steerCard() {
    return PanelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('对话 · 暂存引导', style: T.section),
        ],
      ),
    );
  }

  Widget _privacyCard() {
    return PanelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('隐私与数据', style: T.section),
        ],
      ),
    );
  }

}

/// 单份档案的编辑页（新建 / 修改共用）
class _ProfileEditPage extends StatefulWidget {
  final AiProfile profile;
  const _ProfileEditPage({required this.profile});

  @override
  State<_ProfileEditPage> createState() => _ProfileEditPageState();
}

class _ProfileEditPageState extends State<_ProfileEditPage> {
  late final TextEditingController _name;
  late final TextEditingController _url;
  late final TextEditingController _key;
  late final TextEditingController _model;
  late final TextEditingController _temp;
  late final TextEditingController _ctx;
  late final TextEditingController _ctxWin;
  late final TextEditingController _maxTok;
  bool _obscure = true;
  bool _pullingModels = false;

  @override
  void initState() {
    super.initState();
    final p = widget.profile;
    _name = TextEditingController(text: p.name);
    _url = TextEditingController(text: p.baseUrl);
    _key = TextEditingController(text: p.apiKey);
    _model = TextEditingController(text: p.model);
    _temp = TextEditingController(text: p.temperature.toStringAsFixed(2));
    _ctx = TextEditingController(text: p.contextMessages.toString());
    _ctxWin = TextEditingController(text: p.contextWindow.toString());
    _maxTok = TextEditingController(text: p.maxTokens.toString());
  }

  @override
  void dispose() {
    for (final c in [_name, _url, _key, _model, _temp, _ctx, _ctxWin, _maxTok]) {
      c.dispose();
    }
    super.dispose();
  }

  /// 拉一次模型列表：**选一个就回填，选多个就一份档案一个模型**。
  ///
  /// 一个档案只能有一个模型名，所以「添加多个」等价于「按这个渠道建多份档案」：
  /// 勾三个模型 = 三份只差模型名的配置，之后在列表里点一下就能切。
  /// 以前一次只能回填一个，想加三个模型要「拉列表 → 选 → 保存 → 新增 → 再拉」，
  /// 每轮都要重新等网络。
  Future<void> _pullModels() async {
    final url = _url.text.trim();
    if (url.isEmpty) {
      toast('先填接口地址，例如 https://api.deepseek.com/v1');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _pullingModels = true);
    try {
      final picked = await showModelPicker(
        context,
        baseUrl: url,
        apiKey: _key.text.trim(),
        current: _model.text.trim(),
        multi: true,
      );
      if (picked == null || picked.isEmpty || !mounted) return;

      setState(() => _model.text = picked.first);
      final extra = picked.skip(1).toList();
      if (extra.isEmpty) {
        toast('已填入 ${picked.first}');
        return;
      }
      final stem = _name.text.trim().isEmpty ? '配置' : _name.text.trim();
      final temp = (double.tryParse(_temp.text.trim()) ?? 0.7).clamp(0.0, 2.0);
      final ctx = (int.tryParse(_ctx.text.trim()) ?? 300).clamp(6, 5000);
      final ctxWin = (int.tryParse(_ctxWin.text.trim()) ?? 0).clamp(0, 2000000);
      final maxTok = (int.tryParse(_maxTok.text.trim()) ?? 4096).clamp(
        256,
        32768,
      );
      for (final m in extra) {
        await ProfileStore.instance.upsert(
          AiProfile(
            id: AiProfile.genProfileId(),
            name: modelProfileName(stem, m),
            baseUrl: url,
            apiKey: _key.text.trim(),
            model: m,
            temperature: temp,
            contextMessages: ctx,
            contextWindow: ctxWin,
            maxTokens: maxTok,
          ),
        );
      }
      toast('已填入 ${picked.first}，并新建 ${extra.length} 份模型档案');
    } finally {
      if (mounted) setState(() => _pullingModels = false);
    }
  }

  void _save() {
    final p = widget.profile.copyWith(
      name: _name.text.trim().isEmpty ? widget.profile.name : _name.text.trim(),
      baseUrl: _url.text.trim(),
      apiKey: _key.text.trim(),
      model: _model.text.trim(),
      temperature: (double.tryParse(_temp.text.trim()) ?? 0.7).clamp(0.0, 2.0),
      contextMessages: (int.tryParse(_ctx.text.trim()) ?? 300).clamp(6, 5000),
      contextWindow: (int.tryParse(_ctxWin.text.trim()) ?? 0).clamp(0, 2000000),
      maxTokens: (int.tryParse(_maxTok.text.trim()) ?? 4096).clamp(256, 32768),
    );
    Navigator.of(context).pop(p);
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 56.0;
    final topInset = PageChrome.topInsetOf(context, headH);

    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      contentMaxWidth: Layout.listMaxWidth,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 2, 12, 6),
        child: Row(
          children: [
            NavClose(
              tooltip: '取消',
              onTap: () => Navigator.of(context).maybePop(),
            ),
            Expanded(child: Text('配置', style: T.display)),
            TextButton(
              onPressed: _save,
              child: const Text(
                '保存',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
      content: ListView(
        padding: EdgeInsets.only(
          top: topInset + 8,
          bottom: PageChrome.bottomInsetOf(context) + 28,
        ),
        children: [
          PanelCard(
            child: Column(
              children: [
                _field('名称', _name, '如：DeepSeek / 我的网关'),
                _field('接口地址', _url, 'https://api.deepseek.com/v1', mono: true),
                _field(
                  'API Key',
                  _key,
                  'sk-…（免费源可留空或填 free）',
                  obscure: _obscure,
                  trailing: IconButton(
                    onPressed: () => setState(() => _obscure = !_obscure),
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.all(4),
                    constraints: const BoxConstraints(),
                    icon: Icon(
                      _obscure
                          ? IosIcons.visibility_off_outlined
                          : IosIcons.visibility_outlined,
                      size: 16,
                      color: AppColors.inkFaint,
                    ),
                  ),
                ),
                _field(
                  '模型名',
                  _model,
                  'deepseek-chat',
                  mono: true,
                  trailing: _pullingModels
                      ? const Padding(
                          padding: EdgeInsets.only(right: 2),
                          child: SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 1.4),
                          ),
                        )
                      : IconButton(
                          onPressed: _pullModels,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.all(4),
                          constraints: const BoxConstraints(),
                          tooltip: '拉取模型列表（可多选，一次加多份档案）',
                          icon: IosIcon(
                            IosIcons.download_rounded,
                            size: 16,
                            color: AppColors.accent,
                          ),
                        ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          PanelCard(
            child: Column(
              children: [
                _field('温度', _temp, '0.00 ~ 2.00'),
                _field('上下文条数', _ctx, '6 ~ 5000，扒书档自动 ×3'),
                _field(
                  '上下文窗口',
                  _ctxWin,
                  'tokens；0=自动检测/默认 128000，填 1000000 即 1M',
                  mono: true,
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 88, bottom: 3),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final e in const <(int, String)>[
                        (32768, '32K'),
                        (65536, '64K'),
                        (131072, '128K'),
                        (200000, '200K'),
                        (262144, '256K'),
                        (1000000, '1M'),
                      ])
                        _ctxPresetChip(e.$1, e.$2),
                    ],
                  ),
                ),
                _field(
                  '单次上限',
                  _maxTok,
                  widget.profile.modelMaxOutput > 0
                      ? '上游公布最大输出 ${_fmtTokens(widget.profile.modelMaxOutput)}；实际取较小值'
                      : '256 ~ 32768；检测后取上游上限较小值',
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          PanelCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('地址怎么填', style: T.section),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _ctxPresetChip(int value, String label) {
    final selected = int.tryParse(_ctxWin.text.trim()) == value;
    return GestureDetector(
      onTap: () => setState(() => _ctxWin.text = '$value'),
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.accent.withValues(alpha: 0.10)
              : AppColors.surface.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: selected
                ? AppColors.accent.withValues(alpha: 0.55)
                : AppColors.inkFaint.withValues(alpha: 0.22),
            width: 0.8,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? AppColors.accent : AppColors.inkSoft,
          ),
        ),
      ),
    );
  }

  String _fmtTokens(int n) {
    if (n >= 1000000) {
      final m = n / 1000000;
      return '${m == m.roundToDouble() ? m.round() : m.toStringAsFixed(1)}M';
    }
    if (n >= 1000) {
      final k = n / 1000;
      return '${k == k.roundToDouble() ? k.round() : k.toStringAsFixed(1)}K';
    }
    return '$n';
  }

  Widget _field(
    String label,
    TextEditingController ctrl,
    String hint, {
    bool obscure = false,
    bool mono = false,
    Widget? trailing,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: TextStyle(fontSize: 12.5, color: AppColors.inkSoft),
            ),
          ),
          Expanded(
            child: TextField(
              controller: ctrl,
              obscureText: obscure,
              style: TextStyle(
                fontSize: 13,
                color: AppColors.ink,
                fontFamily: mono ? 'monospace' : null,
                fontFamilyFallback: mono
                    ? const ['Roboto Mono', 'Courier']
                    : null,
              ),
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: TextStyle(fontSize: 12, color: AppColors.inkFaint),
                isDense: true,
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 8),
              ),
              onTapOutside: (_) => FocusScope.of(context).unfocus(),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }

}

/// Z-Library 登录面板（邮箱 + 密码）。
///
/// 只回传 email/password 给调用方去调用 EAPI 登录；本组件不联网、不保存。
class _ZlibLoginSheet extends StatefulWidget {
  const _ZlibLoginSheet();

  @override
  State<_ZlibLoginSheet> createState() => _ZlibLoginSheetState();
}

class _ZlibLoginSheetState extends State<_ZlibLoginSheet> {
  final _email = TextEditingController(text: ZlibAccount.instance.email);
  final _pwd = TextEditingController();
  final _domain = TextEditingController(text: ZlibAccount.instance.domain);
  bool _obscure = true;

  /// 当前选中的镜像；空串 = 自动（按内置表逐个试）。
  String _pick = '';

  /// 是否手填域名。已保存的域名不在内置表里时自动进这个模式，
  /// 否则用户会以为自己之前在别处填的地址丢了。
  bool _custom = false;

  @override
  void initState() {
    super.initState();
    final saved = ZlibAccount.instance.domain.trim();
    if (saved.isNotEmpty && !ZlibEapi.fallbackHosts.contains(saved)) {
      _custom = true;
    } else {
      _pick = saved;
    }
  }

  @override
  void dispose() {
    _email.dispose();
    _pwd.dispose();
    _domain.dispose();
    super.dispose();
  }

  void _submit() {
    final e = _email.text.trim();
    final p = _pwd.text;
    if (e.isEmpty || p.isEmpty) {
      toast('请填写邮箱和密码');
      return;
    }
    final d = _custom ? _domain.text.trim() : _pick;
    // 只做「是不是一个像 URL 的串」的粗校验：域名表天天变，硬编码白名单只会
    // 让用户在域名轮换后再也登不上。
    if (d.isNotEmpty && !RegExp(r'^https?://[^\s/]+').hasMatch(d)) {
      toast('域名请写成 https://z-lib.gd 这样（含 https://）');
      return;
    }
    Navigator.of(context).pop((email: e, password: p, domain: d));
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    // 键盘避让已由 showSheet 统一处理，这里只补系统导航条的安全区。
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        10,
        16,
        MediaQuery.paddingOf(context).bottom + 16,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('登录 Z-Library', style: T.section),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.all(4),
                  constraints: const BoxConstraints(),
                  icon: Icon(
                    IosIcons.close_rounded,
                    size: 17,
                    color: AppColors.inkFaint,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _field(_email, '邮箱', 'you@example.com'),
            const SizedBox(height: 8),
            _field(
              _pwd,
              '密码',
              '密码',
              obscure: _obscure,
              trailing: IconButton(
                onPressed: () => setState(() => _obscure = !_obscure),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.all(4),
                constraints: const BoxConstraints(),
                icon: Icon(
                  _obscure
                      ? IosIcons.visibility_off_outlined
                      : IosIcons.visibility_outlined,
                  size: 16,
                  color: AppColors.inkFaint,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Text(
                  '镜像站',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: AppColors.inkSoft,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 7),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _mirrorChip('自动（推荐）', ''),
                for (final h in ZlibEapi.fallbackHosts)
                  _mirrorChip(_label(h), h),
                _mirrorChip('自定义', '__custom__'),
              ],
            ),
            if (_custom) ...[
              const SizedBox(height: 8),
              _field(_domain, '域名', 'https://z-lib.gd'),
            ],
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _submit,
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.accent,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  minimumSize: const Size(0, 44),
                ),
                child: const Text('登录', style: TextStyle(fontSize: 14)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// `https://zh.z-lib.gs` → `zh.z-lib.gs`：按钮上带着协议头太吵。
  static String _label(String host) {
    final h = host.replaceFirst(RegExp(r'^https?://'), '');
    return h.endsWith('/') ? h.substring(0, h.length - 1) : h;
  }

  Widget _mirrorChip(String label, String value) {
    final sel = value == '__custom__' ? _custom : (!_custom && _pick == value);
    return InkWell(
      onTap: () => setState(() {
        if (value == '__custom__') {
          _custom = true;
        } else {
          _custom = false;
          _pick = value;
        }
      }),
      borderRadius: BorderRadius.circular(Ios27Radii.pill),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: sel
              ? AppColors.accent.withValues(alpha: 0.12)
              : AppColors.surfaceAlt,
          borderRadius: BorderRadius.circular(Ios27Radii.pill),
          border: Border.all(
            color: sel
                ? AppColors.accent.withValues(alpha: 0.45)
                : AppColors.line,
            width: 0.5,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            color: sel ? AppColors.accent : AppColors.inkSoft,
          ),
        ),
      ),
    );
  }

  Widget _field(
    TextEditingController c,
    String hint,
    String placeholder, {
    bool obscure = false,
    Widget? trailing,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(Ios27Radii.md),
        border: Border.all(color: AppColors.line, width: 0.5),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: c,
              obscureText: obscure,
              style: TextStyle(fontSize: 14, color: AppColors.ink),
              decoration: InputDecoration(
                hintText: placeholder,
                hintStyle: TextStyle(fontSize: 13, color: AppColors.inkFaint),
                border: InputBorder.none,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
              ),
              onTapOutside: (_) => FocusScope.of(context).unfocus(),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}
