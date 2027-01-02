/// 应用内网页浏览页。
///
/// 为什么要有它：AI 的联网搜索结果以前只显示标题、点不动 —— 用户想看一眼原文，
/// 只能自己复制网址再切到浏览器。读一本书时被打断去开浏览器，回来常常就找不到
/// 刚才读到哪了。这里把网页装进 App 内部（`MaterialPageRoute`，不新增命名路由），
/// 返回键直接回到对话/阅读，上下文不丢。
///
/// **不复用** `GoWebChannel` 的那个隐藏 WebView：它是常驻的单例，带 Cookie 与
/// JS 通道，专门伺候 Z-Library / Anna's 的抓取；把用户浏览页面塞进去会污染
/// 那个会话（脚本、跳转、Cookie 都会串），而且两边导航会互相打断。
///
/// 安全边界就一条：只接受 http(s)。`intent://`、`file://`、`javascript:` 之类
/// 一律不加载 —— 页面里的跳转也走同一道闸（见 [_allow]）。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/ios27.dart';
import '../../core/theme.dart';
import '../../ui/ios27/icons.dart';
import '../../ui/ios27/page_chrome.dart';
import '../../ui/ios27/tablet.dart';

class InAppWebPage extends StatefulWidget {
  final String url;
  final String title;

  const InAppWebPage({super.key, required this.url, required this.title});

  @override
  State<InAppWebPage> createState() => _InAppWebPageState();
}

class _InAppWebPageState extends State<InAppWebPage> {
  late final WebViewController _c;
  int _progress = 0;
  String _host = '';
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _host = _hostOf(widget.url);
    _c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(AppColors.surface)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (p) {
            if (mounted) setState(() => _progress = p);
          },
          onPageStarted: (_) {
            if (mounted) {
              setState(() {
                _failed = false;
                _progress = 0;
              });
            }
          },
          onPageFinished: (_) {
            if (mounted) setState(() => _progress = 100);
          },
          onWebResourceError: (e) {
            // 只报主文档的失败：图片/统计脚本挂了不该让整页变成错误页。
            if (!e.isForMainFrame.orFalse) return;
            if (mounted) setState(() => _failed = true);
          },
          // 站内跳转照走，非 http(s) 的（intent://、tel:、market://）一律拦下：
          // 那些会把用户甩到别的 App，甚至借 intent 拉起任意组件。
          onNavigationRequest: (req) => _allow(req.url)
              ? NavigationDecision.navigate
              : NavigationDecision.prevent,
        ),
      )
      ..loadRequest(Uri.parse(widget.url));
  }

  static bool _allow(String url) {
    final u = url.trim().toLowerCase();
    return u.startsWith('http://') || u.startsWith('https://');
  }

  static String _hostOf(String url) {
    final h = Uri.tryParse(url)?.host ?? '';
    return h.startsWith('www.') ? h.substring(4) : h;
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 52.0;
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: _bar(),
      content: Builder(
        builder: (context) => Padding(
          padding: EdgeInsets.only(
            top: PageChrome.topInsetOf(context, headH),
          ),
          child: Column(
            children: [
              if (_progress > 0 && _progress < 100)
                SizedBox(
                  height: 1.5,
                  child: LinearProgressIndicator(
                    value: _progress / 100,
                    backgroundColor: Colors.transparent,
                    valueColor: AlwaysStoppedAnimation(AppColors.accent),
                  ),
                ),
              Expanded(
                child: _failed ? _errorPane() : WebViewWidget(controller: _c),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _bar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
      child: Row(
        children: [
          const NavClose(),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Text(
                  widget.title.trim().isEmpty ? _host : widget.title.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  _host,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
                ),
              ],
            ),
          ),
          _iconBtn(IosIcons.refresh_rounded, '刷新', () => _c.reload()),
        ],
      ),
    );
  }

  Widget _iconBtn(IconData icon, String tip, VoidCallback onTap) {
    return IconButton(
      onPressed: onTap,
      tooltip: tip,
      visualDensity: VisualDensity.compact,
      icon: IosIcon(icon, size: 18, color: AppColors.inkSoft),
    );
  }

  Widget _errorPane() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              IosIcons.cloud_off_rounded,
              size: 30,
              color: AppColors.inkFaint,
            ),
            const SizedBox(height: 10),
            Text(
              '这个页面没打开',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '可能是站点需要代理、已经下线，或者拦了内置浏览器。'
              '可以重试，或把地址复制到系统浏览器里打开。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.5,
                color: AppColors.inkSoft,
              ),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _pill('重试', () {
                  setState(() => _failed = false);
                  _c.reload();
                }),
                const SizedBox(width: 10),
                _pill('复制地址', () async {
                  await _copyToClipboard(widget.url);
                  if (mounted) {
                    ScaffoldMessenger.of(context)
                        .showSnackBar(const SnackBar(content: Text('地址已复制')));
                  }
                }),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _pill(String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(Ios27Radii.sm),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: AppColors.accent,
          ),
        ),
      ),
    );
  }
}

/// `bool?` 的「默认当 false」：`onWebResourceError` 在部分平台上不给这个字段。
extension on bool? {
  bool get orFalse => this ?? false;
}

Future<void> _copyToClipboard(String text) =>
    Clipboard.setData(ClipboardData(text: text));
