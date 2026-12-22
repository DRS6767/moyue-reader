/// AI 助手 · Mermaid 图表渲染
///
/// mermaid 的布局引擎（dagre / elk）没有 Dart 等价物，只能跑它自己的 JS。
/// 做法：把官方 `mermaid.min.js`（v11.4.1，2.5MB）打进 assets，第一次用到时
/// 连同一段薄壳 HTML 一起复制到应用缓存目录，然后用**只读 WebView** `file://`
/// 加载它 —— 不联网、不走 CDN、每个图表一个独立 WebView，渲染完把高度回传，
/// 外层按真实高度占位，滚动列表里不会留白也不会截断。
///
/// 兜底：没有 WebView（比如桌面单测）或渲染失败时，退化成可复制的代码块，
/// 内容不丢。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:webview_flutter/webview_flutter.dart';

import '../../../core/atomic_io.dart';
import '../../../core/ios27.dart';
import '../../../core/theme.dart';
import '../../../ui/ios27/icons.dart';
import '../../../ui/ios27/tablet.dart';

class MermaidBlock extends StatefulWidget {
  final String code;
  const MermaidBlock({super.key, required this.code});

  @override
  State<MermaidBlock> createState() => _MermaidBlockState();
}

class _MermaidBlockState extends State<MermaidBlock> {
  WebViewController? _ctrl;
  double? _height;
  bool _failed = false;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    try {
      final dir = await MermaidAssets.ensure();
      if (!mounted) return;
      final dark = AppColors.isDark;
      final html = await MermaidAssets.htmlPath(dark: dark);
      final c = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(Colors.transparent)
        ..addJavaScriptChannel(
          'mermaidBridge',
          onMessageReceived: (m) => _onBridge(m.message),
        )
        ..setNavigationDelegate(
          NavigationDelegate(
            onPageFinished: (_) {
              if (mounted) setState(() => _ready = true);
            },
            onWebResourceError: (_) {
              if (mounted && !_ready) setState(() => _failed = true);
            },
          ),
        );
      // 把图代码通过 query 传给薄壳页面（比 evaluateJavascript 拼字符串安全）
      final uri = Uri.file(html).replace(
        queryParameters: {'code': base64Encode(utf8.encode(widget.code))},
      );
      await c.loadRequest(uri);
      if (!mounted) return;
      setState(() => _ctrl = c);
      // 兜底超时：8 秒还没回传高度，就当渲染失败
      Timer(const Duration(seconds: 8), () {
        if (mounted && _height == null && !_failed) {
          setState(() => _failed = true);
        }
      });
      dir.toString();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _onBridge(String msg) {
    try {
      final j = jsonDecode(msg);
      if (j is Map && j['type'] == 'size') {
        final h = (j['height'] as num?)?.toDouble();
        if (h != null && h > 0) {
          setState(() => _height = h.clamp(60.0, 2000.0));
        }
      } else if (j is Map && j['type'] == 'error') {
        setState(() => _failed = true);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    if (_failed) return _Fallback(code: widget.code);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.surfaceAlt,
          borderRadius: BorderRadius.circular(Ios27Radii.sm),
          border: Border.all(color: AppColors.line, width: 0.6),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(10, 5, 6, 5),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: AppColors.line, width: 0.5),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    IosIcons.hub_outlined,
                    size: 12,
                    color: AppColors.inkFaint,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    'mermaid 图表',
                    style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
                  ),
                  const Spacer(),
                  InkWell(
                    onTap: () => _openFullscreen(context),
                    borderRadius: BorderRadius.circular(4),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            IosIcons.visibility_outlined,
                            size: 12,
                            color: AppColors.inkFaint,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            '大图',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: AppColors.inkFaint,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: _height ?? 120,
              child: _ctrl == null
                  ? Center(
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.4,
                          valueColor: AlwaysStoppedAnimation(
                            AppColors.inkFaint,
                          ),
                        ),
                      ),
                    )
                  : IgnorePointer(child: WebViewWidget(controller: _ctrl!)),
            ),
          ],
        ),
      ),
    );
  }

  void _openFullscreen(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => _MermaidFullscreen(code: widget.code)),
    );
  }
}

/// 全屏查看：可缩放拖动，长图/宽图都能看全。
class _MermaidFullscreen extends StatefulWidget {
  final String code;
  const _MermaidFullscreen({required this.code});

  @override
  State<_MermaidFullscreen> createState() => _MermaidFullscreenState();
}

class _MermaidFullscreenState extends State<_MermaidFullscreen> {
  WebViewController? _ctrl;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    try {
      await MermaidAssets.ensure();
      final dark = AppColors.isDark;
      final html = await MermaidAssets.htmlPath(dark: dark);
      final c = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(Colors.transparent)
        ..setNavigationDelegate(
          NavigationDelegate(
            // 全屏里不量高，让 svg 占满视口
            onPageFinished: (_) {},
          ),
        );
      final uri = Uri.file(html).replace(
        queryParameters: {
          'code': base64Encode(utf8.encode(widget.code)),
          'fit': '1',
        },
      );
      await c.loadRequest(uri);
      if (mounted) setState(() => _ctrl = c);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: Column(
          children: [
            Row(
              children: [
                const NavClose(),
                const Spacer(),
                Text(
                  '双指缩放 / 拖动查看',
                  style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
                ),
                const SizedBox(width: 16),
              ],
            ),
            Expanded(
              child: _ctrl == null
                  ? const Center(child: CircularProgressIndicator())
                  : WebViewWidget(controller: _ctrl!),
            ),
          ],
        ),
      ),
    );
  }
}

/// 渲染失败时的兜底：把源码原样给出来，能复制。
class _Fallback extends StatelessWidget {
  final String code;
  const _Fallback({required this.code});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 2),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(Ios27Radii.sm),
        border: Border.all(color: AppColors.line, width: 0.6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                IosIcons.info_outline_rounded,
                size: 12,
                color: AppColors.inkFaint,
              ),
              const SizedBox(width: 5),
              Text(
                '图表无法渲染，以下是源码',
                style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SelectableText(
            code,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 12,
              height: 1.5,
              color: AppColors.ink,
            ),
          ),
        ],
      ),
    );
  }
}

/// mermaid 的静态资源管理：把 assets 里的 js 与薄壳 HTML 释放到缓存目录。
class MermaidAssets {
  MermaidAssets._();

  static Directory? _dir;
  static Future<Directory>? _ensuring;

  static const _jsAsset = 'assets/mermaid/mermaid.min.js';

  /// 保证缓存目录里有 mermaid.min.js 与 index_light.html / index_dark.html。
  static Future<Directory> ensure() {
    final cached = _dir;
    if (cached != null) return Future.value(cached);
    final pending = _ensuring;
    if (pending != null) return pending;
    // 失败后必须把 _ensuring 清掉：否则一次临时错误会把失败的 Future 永久
    // 缓存下来，之后所有 mermaid 图都直接失败直到重启 App。
    late final Future<Directory> f;
    f = _doEnsure().whenComplete(() {
      if (identical(_ensuring, f)) _ensuring = null;
    });
    _ensuring = f;
    return f;
  }

  static Future<Directory> _doEnsure() async {
    final base = await _cacheRoot();
    final dir = Directory('${base.path}/mermaid');
    if (!await dir.exists()) await dir.create(recursive: true);
    final js = File('${dir.path}/mermaid.min.js');
    if (!await js.exists() || await js.length() < 1000) {
      final bytes = await rootBundle.load(_jsAsset);
      // ByteData 可能带 offset/长度偏移，不能直接拿整个 buffer。
      await atomicWriteBytes(
        js,
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    }
    for (final dark in [false, true]) {
      final f = File('${dir.path}/${dark ? 'dark' : 'light'}.html');
      await atomicWriteString(f, _html(dark: dark));
    }
    _dir = dir;
    return dir;
  }

  /// 给某个主题的薄壳 HTML 路径。
  static Future<String> htmlPath({required bool dark}) async {
    final dir = await ensure();
    return '${dir.path}/${dark ? 'dark' : 'light'}.html';
  }

  static Future<Directory> _cacheRoot() async {
    try {
      final tmp = Directory.systemTemp;
      // Android 上 systemTemp 就是应用 cacheDir，够用且会被系统清理
      if (tmp.path.isNotEmpty) return tmp;
    } catch (_) {}
    final d = Directory('${Directory.current.path}/.mermaid_cache');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static String _html({required bool dark}) {
    final bg = dark ? '#1C1C1E' : '#F5F6F8';
    final fg = dark ? '#EDEDF0' : '#1A1A1A';
    final line = dark ? '#3A3A3E' : '#D8DAE0';
    return '''
<!DOCTYPE html>
<html><head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width, initial-scale=1.0"/>
<style>
  html,body{margin:0;padding:8px;background:transparent;color:$fg;
    font-family:-apple-system,"HarmonyOS Sans SC",sans-serif;}
  #box{width:100%;}
  svg{max-width:100%!important;height:auto!important;display:block;margin:0 auto;}
  .err{color:#E5484D;font-size:12px;font-family:monospace;white-space:pre-wrap;}
</style>
</head><body>
<div id="box"></div>
<script src="mermaid.min.js"></script>
<script>
(function(){
  function post(o){ try{ mermaidBridge.postMessage(JSON.stringify(o)); }catch(e){} }
  function b64utf8(s){
    var bin = atob(s); var bytes = new Uint8Array(bin.length);
    for (var i=0;i<bin.length;i++) bytes[i]=bin.charCodeAt(i);
    return new TextDecoder('utf-8').decode(bytes);
  }
  function param(name){
    var m = new RegExp('[?&]'+name+'=([^&]*)').exec(location.search);
    return m ? m[1] : '';
  }
  var code = '';
  try { code = b64utf8(decodeURIComponent(param('code'))); } catch(e) { code = ''; }
  var fit = param('fit') === '1';
  if (!window.mermaid) {
    document.getElementById('box').innerHTML =
      '<div class="err">mermaid 未加载</div>';
    post({type:'error'});
    return;
  }
  mermaid.initialize({
    startOnLoad: false,
    securityLevel: 'strict',
    theme: '${dark ? 'dark' : 'base'}',
    themeVariables: {
      background: '$bg',
      primaryColor: '${dark ? '#2C2C30' : '#FFFFFF'}',
      primaryTextColor: '$fg',
      primaryBorderColor: '$line',
      lineColor: '${dark ? '#6B6B72' : '#9AA0AE'}',
      fontFamily: '-apple-system, "HarmonyOS Sans SC", sans-serif',
      fontSize: '13px'
    },
    flowchart: { curve: 'basis', htmlLabels: true },
    sequence: { useMaxWidth: true },
    gantt: { useMaxWidth: true }
  });
  function measure(){
    var svg = document.querySelector('#box svg');
    var h = svg ? Math.ceil(svg.getBoundingClientRect().height) : 0;
    if (!h) h = Math.ceil(document.body.scrollHeight);
    post({type:'size', height: h + 16});
  }
  if (!code.trim()) {
    post({type:'error'}); return;
  }
  mermaid.render('g_' + Date.now(), code).then(function(res){
    document.getElementById('box').innerHTML = res.svg;
    if (fit) { document.documentElement.style.height='100%'; }
    setTimeout(measure, 60);
    setTimeout(measure, 400);
  }).catch(function(err){
    post({type:'error', message: String(err && err.message || err)});
  });
})();
</script>
</body></html>
''';
  }
}
