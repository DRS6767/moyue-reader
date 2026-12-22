/// 菠萝包（SF）账号登录页：用官方 App 接口换会话。
///
/// 【为什么不再走网页 WebView】
/// 网页登录要过腾讯滑块验证码，在内嵌 WebView 里拖滑块很难用；
/// 而且网页登录换到的是 `session_PC`，付费章节网页端只返回一张
/// 「请订阅」的提示图，正文根本不在 HTML 里。
///
/// 官方 App 接口 `POST /sessions` 用手机号 + 密码直接换
/// `.SFCommunity` + `session_APP`，响应体里明文可见（不是 HttpOnly），
/// 拿到后 Dart 的 HttpClient 就能自己带，不需要任何 WebView。
///
/// 代价是要完整复现官方客户端的请求指纹（Basic 认证 + SFSecurity 签名 +
/// 设备登记），这些都封装在 [SfApi] 里。
library;

import 'package:moyue_reader/ui/ios27/icons.dart';

import 'package:flutter/material.dart';

import '../core/layout.dart';
import '../core/theme.dart';
import '../data/chapter_error.dart';
import '../data/sf_app_api.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'login_fields.dart';
import 'motion/stagger.dart';
import 'widgets.dart';

class SfLoginPage extends StatefulWidget {
  const SfLoginPage({super.key});

  @override
  State<SfLoginPage> createState() => _SfLoginPageState();
}

class _SfLoginPageState extends State<SfLoginPage> {
  final _account = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  String? _error;
  String? _status;

  @override
  void initState() {
    super.initState();
    // 已登录就把手机号回填（密码不回填，不在内存里多留一份）
    final s = SfApi.instance.session;
    if (s != null && s.accountName.isNotEmpty) _account.text = s.accountName;
  }

  @override
  void dispose() {
    _account.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    final account = _account.text.trim();
    final password = _password.text;
    if (account.isEmpty || password.isEmpty) {
      setState(() => _error = '手机号和密码都要填');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _status = '正在登录…';
    });
    try {
      final s = await SfApi.instance.login(account, password);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '已登录${s.accountName.isEmpty ? '' : '：${s.accountName}'}';
      });
      // 稍等一下，让用户看清「已登录」再退
      await Future<void>.delayed(const Duration(milliseconds: 550));
      if (mounted) Navigator.of(context).pop(true);
    } on ChapterAccessException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = null;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = null;
        _error = '登录失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final s = SfApi.instance.session;
    const headH = 60.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      // 【v1.26.38】平板上收到 720 居中：登录表单拉到 1200 宽之后，一栏
      // 只有两三个输入框，中间却隔着一整屏空白。
      contentMaxWidth: Layout.listMaxWidth,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(NavBack.leading, 4, 20, 8),
        child: Row(
          children: [
            const NavBack(),
            Text('菠萝包登录', style: T.display),
          ],
        ),
      ),
      content: ListView(
        padding: EdgeInsets.fromLTRB(
          20,
          topInset + 8,
          20,
          PageChrome.bottomInsetOf(context) + 24,
        ),
        children: [
          if (s != null) ...[
            // 【v1.32.0 错峰入场】已登录卡与底部说明卡依次落位。
            StaggerItem(
              index: 0,
              group: 'sf-login',
              track: false,
              child: loginNotice(
                icon: IosIcons.check_circle_rounded,
                title:
                    '当前已登录${s.accountName.isEmpty ? '' : '：${s.accountName}'}',
                body: '直接点下面的「登录」可以换一个账号；换号不用先退出。',
              ),
            ),
            const SizedBox(height: 20),
          ],
          Text('手机号', style: T.caption),
          const SizedBox(height: 6),
          TextField(
            controller: _account,
            keyboardType: TextInputType.phone,
            autocorrect: false,
            enabled: !_busy,
            decoration: loginInputDecoration('登录菠萝包用的手机号'),
            style: const TextStyle(fontSize: 15),
          ),
          const SizedBox(height: 14),
          ...passwordLoginFields(
            password: _password,
            passwordHint: '密码',
            obscure: _obscure,
            toggleVisibility: () => setState(() => _obscure = !_obscure),
            busy: _busy,
            onSubmit: () {
              if (!_busy) _login();
            },
            error: _error,
            status: _status,
          ),
          const SizedBox(height: 18),
          StaggerItem(
            index: 1,
            group: 'sf-login',
            track: false,
            child: loginNotice(
              icon: IosIcons.info_outline_rounded,
              title: '这里为什么不要网页登录',
              body:
                  '菠萝包网页版登录要过滑块验证码，付费章节在网页上只返回一张'
                  '「请订阅」的图片，正文根本不在网页里。应用改用官方 App 的接口，'
                  '手机号 + 密码直接换会话，付费章节的正文也在这条接口上。\n\n'
                  '密码只用于这一次换会话，换到的两个 Cookie 存在应用私有目录；'
                  '不会上传到任何别的地方。',
            ),
          ),
          if (s != null) ...[
            const SizedBox(height: 18),
            Pressable(
              onTap: _busy
                  ? null
                  : () async {
                      await SfApi.instance.logout();
                      if (!mounted) return;
                      setState(() {});
                    },
              child: Center(
                child: Text(
                  '退出登录',
                  style: TextStyle(fontSize: 13.5, color: AppColors.inkSoft),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
