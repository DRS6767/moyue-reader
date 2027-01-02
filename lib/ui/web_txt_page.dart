/// 「网页下载 TXT」—— 把浏览器里看到的书页地址粘进来，自动找下载按钮、
/// 下下来、切好章节、放进书架。
///
/// 【为什么要一个可见的页面】
/// 用户原话：「添加自动识别网页按钮，比如网页有个 TXT下载 的按钮他不会按，
/// 下载和导入到本软件」。
/// 这条链早就有 AI 工具版（`fetch_txt_book`），但那个入口要先开 AI 对话、
/// 再把链接发给它 —— 对「我就是想下这本书」的人来说绕远了。这里给它一个
/// 输入框 + 一个按钮，两下点完。
///
/// 【和 AI 工具同一条链】
/// 探测走 [probeTxtPage]、下载入库走 [TxtFetchTools.fetchFromPage]，
/// 都是 `txt_fetch_tool.dart` 里的同一份实现，不存在「界面版降级」。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard;

import '../assistant/tools/tool.dart';
import '../assistant/tools/txt_fetch_tool.dart';
import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import 'ios27/icons.dart';
import 'ios27/task_progress.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'motion/stagger.dart';
import 'widgets.dart';

String _formatWebTxtChars(int chars) {
  if (chars < 10000) return '$chars 字';
  final wan = chars / 10000;
  final fixed = wan >= 100 ? wan.toStringAsFixed(0) : wan.toStringAsFixed(1);
  return '${fixed.replaceFirst(RegExp(r'\.0$'), '')} 万字';
}

String _cleanWebTxtResultMessage(String raw) {
  final cleaned = raw
      .replaceAll('用 `scrape_book` 逐章扒', '用 AI 助手的「扒书」功能逐章抓取')
      .replaceAll('`scrape_book`', 'AI 逐章抓取')
      .replaceAll('`audit_book_chapters`', '章节检查')
      .replaceAll('`fetch_txt_book`', '网页下载功能')
      .replaceAll('`probe_downloads`', '下载入口检测')
      .replaceAll('**', '')
      .replaceAll('`', '');
  return cleaned.replaceAll(RegExp(r'[ \t]+\n'), '\n').trim();
}

/// 页面直接面向用户展示结果，不沿用 AI 工具里的 Markdown 和下一步指令。
@visibleForTesting
String webTxtResultSummary(OpResult result) {
  if (!result.ok) return _cleanWebTxtResultMessage(result.message);

  final data = result.data ?? const <String, dynamic>{};
  final title = (data['title'] as Object?)?.toString().trim() ?? '';
  final chapterValue = data['chapters'];
  final charValue = data['chars'];
  final chapters = chapterValue is num ? chapterValue.toInt() : null;
  final chars = charValue is num ? charValue.toInt() : null;

  final lines = <String>[
    if (title.isNotEmpty) '《$title》已经放进书架。' else '这本书已经放进书架。',
    if (chapters != null && chars != null)
      '共 $chapters 章，约 ${_formatWebTxtChars(chars)}。'
    else if (chapters != null)
      '共 $chapters 章。'
    else if (chars != null)
      '约 ${_formatWebTxtChars(chars)}。',
    '去书架点开翻几章，确认正文能正常阅读即可。',
  ];
  return lines.join('\n');
}

class WebTxtPage extends StatefulWidget {
  /// 带进来的初始地址（例如从详情页「换个源」跳过来）。
  final String? initialUrl;

  const WebTxtPage({super.key, this.initialUrl});

  @override
  State<WebTxtPage> createState() => _WebTxtPageState();
}

class _WebTxtPageState extends State<WebTxtPage> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.initialUrl ?? '',
  );

  /// 探测结果。null = 还没探；`probe.failed` = 打不开。
  TxtFetchProbe? _probe;
  bool _probing = false;

  /// 下载中：给按钮换文案、禁重复点。
  bool _downloading = false;

  /// 成功/失败的结果正文，显示在下方卡片。
  OpResult? _result;

  /// 粘贴空剪贴板、输入为空等轻量反馈，留在页面内，不打断用户。
  String? _notice;

  /// 探测请求代次：地址改写后，旧地址的探测结果晚到也必须丢弃。
  final _task = TaskGate();
  int _pasteGeneration = 0;

  @override
  void dispose() {
    _task.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  String get _url => _ctrl.text.trim();

  Future<void> _paste() async {
    if (_probing || _downloading) return;
    try {
      final gen = ++_pasteGeneration;
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted || gen != _pasteGeneration || _task.busy) return;
      if (!mounted) return;
      final t = data?.text?.trim();
      if (t == null || t.isEmpty) {
        setState(() => _notice = '剪贴板里没有可粘贴的地址，请先复制网页链接');
        return;
      }
      setState(() => _notice = null);
      _ctrl.text = t;
      await _probeNow();
    } catch (_) {
      if (!mounted) return;
      setState(() => _notice = '无法读取剪贴板，请长按地址栏手动粘贴');
    }
  }

  Future<void> _probeNow() async {
    if (_probing || _downloading) return;
    if (_url.isEmpty) {
      setState(() => _notice = '先粘贴网页地址，再点「识别页面」');
      return;
    }
    final url = _url;
    final ticket = _task.begin();
    if (ticket == null) return;
    ++_pasteGeneration;
    setState(() {
      _probing = true;
      _result = null;
      _probe = null;
      _notice = null;
    });
    TxtFetchProbe r;
    try {
      r = await probeTxtPage(url);
    } catch (e) {
      r = TxtFetchProbe(
        url: url,
        pageTitle: '',
        targets: const [],
        error: _cleanWebTxtResultMessage('$e'),
      );
    }
    if (!mounted || !_task.finish(ticket)) return;
    setState(() {
      _probe = r;
      _probing = false;
    });
  }

  Future<void> _download() async {
    if (_url.isEmpty || _downloading || _probing) return;
    final url = _url;
    // 下载期间地址栏禁用且已有探测已结束，这里仍递增代次兜底，
    // 保证任何还在途的旧探测结果不会回填到本次下载之后。
    final ticket = _task.begin();
    if (ticket == null) return;
    ++_pasteGeneration;
    setState(() {
      _downloading = true;
      _result = null;
      _notice = null;
    });
    OpResult r;
    try {
      r = await TxtFetchTools.fetchFromPage(url);
    } catch (e) {
      r = OpResult.fail('下载时发生意外：${_cleanWebTxtResultMessage('$e')}');
    }
    if (!mounted || !_task.finish(ticket)) return;
    setState(() {
      _result = r;
      _downloading = false;
      if (r.ok) {
        // 入库成功：把地址栏和旧探测卡片一起清掉，避免再点一次下重复的书。
        _probe = null;
        _ctrl.clear();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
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
            Expanded(child: Text('网页下载 TXT', style: T.title)),
          ],
        ),
      ),
      content: TabletFrame(
        maxWidth: Layout.listMaxWidth,
        child: ListView(
          padding: EdgeInsets.fromLTRB(16, topInset + 12, 16, 40),
          children: [
            // 【v1.32.0 错峰入场】说明 → 输入框 → 操作键 → 结果卡，依次落位。
            StaggerItem(
              index: 0,
              group: 'web-txt',
              track: false,
              child: _intro(),
            ),
            const SizedBox(height: 14),
            StaggerItem(
              index: 1,
              group: 'web-txt',
              track: false,
              child: _urlBox(),
            ),
            if (_notice != null) ...[
              const SizedBox(height: 8),
              _noticeCard(_notice!),
              const SizedBox(height: 12),
            ] else
              const SizedBox(height: 12),
            StaggerItem(
              index: 2,
              group: 'web-txt',
              track: false,
              child: _actions(),
            ),
            if (_downloading || _result?.ok == true)
              TaskProgress(key: ValueKey(_pasteGeneration), label: '下载并整理章节',
                budget: const Duration(seconds: 12), success: _result?.ok == true),
            if (_probe != null) ...[
              const SizedBox(height: 18),
              StaggerItem(
                index: 3,
                group: 'web-txt',
                track: false,
                child: _probeCard(_probe!),
              ),
            ],
            if (_result != null) ...[
              const SizedBox(height: 18),
              StaggerItem(
                index: 4,
                group: 'web-txt',
                track: false,
                child: _resultCard(_result!),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _intro() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                IosIcons.info_outline_rounded,
                size: 17,
                color: AppColors.inkSoft,
              ),
              const SizedBox(width: 7),
              Text('怎么用', style: T.label),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '在浏览器里打开一本书的详情页（带「TXT下载 / 全本下载」按钮那种），'
            '把地址复制过来粘在下面。应用会自己找到那个下载按钮、把整本下下来、'
            '切好章节放进书架。\n'
            '只认 TXT。如果按钮是靠页面脚本生成的，会如实告诉你——那种只能你在浏览器里点一下，'
            '再用「导入本地文件」传进来。',
            style: T.caption.copyWith(height: 1.55),
          ),
        ],
      ),
    );
  }

  Widget _urlBox() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: TextField(
        controller: _ctrl,
        enabled: !_downloading,
        keyboardType: TextInputType.url,
        autocorrect: false,
        style: const TextStyle(fontSize: 13.5, height: 1.4),
        decoration: InputDecoration(
          filled: false,
          border: InputBorder.none,
          focusedBorder: InputBorder.none,
          enabledBorder: InputBorder.none,
          hintText: 'https://… 书籍详情页或 TXT 直链',
          hintStyle: TextStyle(fontSize: 13.5, color: AppColors.inkFaint),
        ),
        onSubmitted: (_) => _probeNow(),
        onChanged: (_) {
          // 地址一改，旧的探测/结果就作废，在途探测也作废并解除探测中状态，
          // 免得旧地址的结果晚到后贴在新地址下面。
          _task.cancel();
          ++_pasteGeneration;
          if (_probe != null ||
              _result != null ||
              _probing ||
              _notice != null) {
            setState(() {
              _probe = null;
              _result = null;
              _probing = false;
              _notice = null;
            });
          }
        },
      ),
    );
  }

  Widget _actions() {
    // 【v1.34.155 修大字号横向溢出】默认字号下两行布局更紧凑。系统字体放大
    // 或窗口更窄时，半行按钮放不下图标和四个汉字，改为三个全宽按钮，保证
    // 文字完整可读且触控区域不被压缩。
    return LayoutBuilder(
      builder: (context, constraints) {
        final largeText =
            MediaQuery.textScalerOf(context).scale(14).compareTo(18) > 0;
        final stacked = largeText || constraints.maxWidth < 330;
        final probe = GhostButton(
          label: '识别页面',
          dense: true,
          icon: IosIcons.search_rounded,
          onTap: (_probing || _downloading || _url.isEmpty) ? null : _probeNow,
        );
        final paste = GhostButton(
          label: '粘贴地址',
          dense: true,
          icon: IosIcons.content_paste_rounded,
          onTap: (_downloading || _probing) ? null : _paste,
        );
        final download = PrimaryButton(
          label: _downloading ? '下载并解析中…' : '下载并入库',
          dense: true,
          icon: _downloading ? null : IosIcons.download_outlined,
          onTap: (_downloading || _probing || _url.isEmpty) ? null : _download,
        );
        if (stacked) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(width: double.infinity, child: probe),
              const SizedBox(height: 10),
              SizedBox(width: double.infinity, child: paste),
              const SizedBox(height: 10),
              SizedBox(width: double.infinity, child: download),
            ],
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(child: probe),
                const SizedBox(width: 10),
                Expanded(child: paste),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(width: double.infinity, child: download),
          ],
        );
      },
    );
  }

  /// 探测预览：告诉用户「这页到底能不能直接下」，再决定要不要点下载。
  Widget _probeCard(TxtFetchProbe p) {
    final rows = <Widget>[];

    if (p.failed) {
      rows.add(_kv('状态', '打不开这个地址'));
      rows.add(_kv('原因', _cleanWebTxtResultMessage(p.error)));
      rows.add(_kv('建议', '确认地址能在浏览器打开；需要登录的站先在浏览器登录，或换备用站点'));
      return _panel(
        icon: IosIcons.error_outline_rounded,
        color: AppColors.danger,
        title: '探测失败',
        children: rows,
      );
    }

    rows.add(_kv('页面标题', p.pageTitle.isEmpty ? '（无）' : p.pageTitle));
    if (p.hasTxt) {
      rows.add(_kv('TXT 直链', p.txtUrl!));
      rows.add(_kv('可以下载', '点下方「下载并入库」即可'));
      return _panel(
        icon: IosIcons.check_circle_rounded,
        color: AppColors.accent,
        title: '找到 TXT 下载入口',
        children: rows,
      );
    }

    // 没直链：把页面上认到的下载入口列出来，说清楚为什么不能自动下。
    if (p.targets.isEmpty) {
      rows.add(_kv('结论', '这页没认出任何下载入口'));
      rows.add(_kv('建议', '若这是目录页，可用 AI 助手「扒书」逐章抓；否则请在浏览器里手动下载后导入'));
    } else {
      for (final t in p.targets.take(8)) {
        final why = switch (t.kind) {
          'epub' => 'EPUB（本页只入库 TXT，请用「导入本地文件」）',
          'page' => '中间页/网页，不是直文件',
          'js' => '脚本生成，拿不到直链',
          _ => t.kind,
        };
        rows.add(_kv('「${t.label}」', why));
      }
      rows.add(_kv('结论', p.blocked ? '有下载按钮，但拿不到 TXT 直链' : '没有可用的 TXT 下载入口'));
      rows.add(_kv('建议', '在浏览器里点那个按钮，把下到的 .txt 用「导入本地文件」传进来'));
    }
    return _panel(
      icon: IosIcons.info_outline_rounded,
      color: AppColors.inkSoft,
      title: '没找到可直接下载的 TXT',
      children: rows,
    );
  }

  Widget _resultCard(OpResult r) {
    return _panel(
      icon: r.ok
          ? IosIcons.check_circle_rounded
          : IosIcons.error_outline_rounded,
      color: r.ok ? AppColors.accent : AppColors.danger,
      title: r.ok ? '已下载并入库' : '没能完成',
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: SelectableText(
            webTxtResultSummary(r),
            style: T.caption.copyWith(height: 1.6),
          ),
        ),
      ],
    );
  }

  Widget _noticeCard(String message) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            IosIcons.info_outline_rounded,
            size: 17,
            color: AppColors.inkSoft,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: T.caption.copyWith(height: 1.45, color: AppColors.ink),
            ),
          ),
        ],
      ),
    );
  }

  Widget _panel({
    required IconData icon,
    required Color color,
    required String title,
    required List<Widget> children,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosIcon(icon, size: 17, color: color),
              const SizedBox(width: 7),
              Expanded(child: Text(title, style: T.label)),
            ],
          ),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }

  Widget _kv(String k, String v) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 78,
            child: Text(
              k,
              style: T.caption.copyWith(color: AppColors.inkFaint),
            ),
          ),
          Expanded(
            child: SelectableText(v, style: T.caption.copyWith(height: 1.5)),
          ),
        ],
      ),
    );
  }
}
