/// 刺猬猫（HBooker）账号登录页。
///
/// 【两套票据，互不通用，缺一不可】
/// 1. **网页票据**（`ci_session` + `login_token` Cookie）：付费 VIP 章的正文
///    在网页端只以「整页 PNG」形式提供，取图三步全在 `www.ciweimao.com`
///    这条链路上，只认网页 Cookie。App 票据在这里一文不值。
/// 2. **App 票据**（`login_token` + `account` + `device_token`）：打的是
///    `app.hbooker.com`，已购 VIP 章给的是密文文本，能直接缓存/导出/朗读。
///
/// 两个入口必须都留着。只登 App 时：免费章正常、已购 VIP 章走 App 接口也能
/// 拿到文本，但一旦 App 接口那条被服务端拒（票据类型不对、版本被拦），
/// 退到网页就只剩图片链路，而图片链路没有网页票据 → 付费章报「需要登录」。
/// 只登网页时：图片链路能出图，但拿不到可导出的纯文本。
///
/// 密码走明文通道（服务端不哈希），允许任意字符（含符号）。
library;

import 'package:flutter/material.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import '../data/chapter_error.dart';
import '../data/ciweimao_api.dart';
import '../data/cwm_image.dart';
import '../data/go_web_channel.dart';
import '../data/models.dart';
import '../main.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'login_fields.dart';
import 'motion/stagger.dart';
import 'source_login_page.dart';
import 'widgets.dart';

class CwmLoginPage extends StatefulWidget {
  const CwmLoginPage({super.key});

  @override
  State<CwmLoginPage> createState() => _CwmLoginPageState();
}

class _CwmLoginPageState extends State<CwmLoginPage> {
  final _account = TextEditingController();
  final _password = TextEditingController();
  final _tokenAccount = TextEditingController();
  final _tokenValue = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  String? _error;
  String? _status;

  /// 网页登录态：null = 还没查；true/false = 已确认。
  bool? _webLoggedIn;
  String _webStatus = '';

  @override
  void initState() {
    super.initState();
    final s = CwmApi.instance.session;
    if (s != null && s.name.isNotEmpty) _account.text = s.name;
    // 进页面就顺手探一次网页登录态：用户往往只登了 App，
    // 却在付费章上撞「需要登录」，先把结论摆在页面上。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _probeWebLogin();
    });
  }

  @override
  void dispose() {
    _account.dispose();
    _password.dispose();
    _tokenAccount.dispose();
    _tokenValue.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    final account = _account.text.trim();
    final password = _password.text;
    if (account.isEmpty || password.isEmpty) {
      setState(() => _error = '账号和密码都要填');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _status = '正在登录…';
    });
    try {
      final s = await CwmApi.instance.login(account, password);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '已登录：${s.name}';
      });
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

  /// 手动填 account + login_token 导入（抓包得到的票据）。
  Future<void> _importFromToken() async {
    final account = _tokenAccount.text.trim();
    final token = _tokenValue.text.trim();
    if (account.isEmpty || token.isEmpty) {
      setState(() => _error = 'account 和 login_token 都要填');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _status = '正在导入…';
    });
    try {
      final s = await CwmApi.instance.importSession(
        manualAccount: account,
        manualToken: token,
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '已导入：${s.name}';
      });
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
        _error = '导入失败：$e';
      });
    }
  }

  /// 打开站点自己的网页登录页（`www.ciweimao.com`）。
  ///
  /// 这是**图片化付费章唯一能走通的路**：取图三步全在网页域下，只认
  /// `ci_session` 这条 HttpOnly Cookie。用户在网页里登录后，会话直接落在
  /// WebView 的 Cookie 罐里，`GoWebChannel` 与它同源共享（Android 的
  /// WebView Cookie 存储是进程级的），不需要再把 Cookie 搬一次。
  ///
  /// 同时也把 Cookie 抄一份进 `SourceCookies`：手动粘贴那套仍然可用，
  /// 而且 Dart 通道在有 Cookie 时能少走一次 WebView。
  Future<void> _webLogin(BookSource src) async {
    await Navigator.of(
      context,
    ).push<bool>(MaterialPageRoute(builder: (_) => SourceLoginPage(src: src)));
    if (!mounted) return;
    GoWebChannel.instance.invalidate();
    await _probeWebLogin();
  }

  /// 查网页登录态。
  ///
  /// 【只认浏览器通道给出的结论，不看 `SourceCookies`】
  /// 站点在**匿名**访问首页时就会下发 `ci_session`（HttpOnly，2 小时），
  /// 所以「有 Cookie」跟「登录了」完全不是一回事。之前用
  /// `hasCookie || viaBrowser == true` 判，只要打开过一次网页就永远显示
  /// 「已登录」，而实际取图只拿到 79px 的「请登录」条 —— 用户看到的状态
  /// 和真实权限对不上，比不显示更糟。
  ///
  /// 浏览器通道读的是首页页头 `login-info` 区块的真实内容，唯一可信。
  /// 真拿不到结论（通道未就绪）就老实说「无法确认」。
  Future<void> _probeWebLogin() async {
    setState(() => _webStatus = '正在确认网页登录态…');
    final viaBrowser = await cwmWebLoggedIn(GoWebChannel.instance);
    if (!mounted) return;
    setState(() {
      _webLoggedIn = viaBrowser;
      _webStatus = switch (viaBrowser) {
        true => '网页登录态有效：图片化付费章可以取图了',
        false => '网页里还没登录：点下面「打开网页登录」用浏览器登录一次',
        null => '浏览器通道未就绪，无法确认登录态（可先随便打开一次网页）',
      };
    });
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final s = CwmApi.instance.session;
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
            Text('刺猬猫登录', style: T.display),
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
          // 网页登录放在最前：绝大多数「登录了还是看不到付费章」都是
          // 只登了 App（或只登了网页）中的一边，而这一节恰好是
          // 图片化付费章的唯一出口，位置必须比账号密码更显眼。
          // 【v1.32.0 错峰入场】几块说明卡依次落位。
          StaggerItem(
            index: 0,
            group: 'cwm-login',
            track: false,
            child: _webLoginCard(),
          ),
          const SizedBox(height: 22),
          Divider(color: AppColors.line, height: 1),
          const SizedBox(height: 22),
          Text(
            'App 账号登录（拿纯文本）',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '登录后已购买的 VIP 章以密文文本返回，可直接下载、导出、朗读。',
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: AppColors.inkSoft,
            ),
          ),
          const SizedBox(height: 16),
          if (s != null) ...[
            StaggerItem(
              index: 1,
              group: 'cwm-login',
              track: false,
              child: loginNotice(
                icon: IosIcons.check_circle_rounded,
                title: '当前已登录：${s.name.isEmpty ? s.account : s.name}',
                body: '登录状态保存在应用私有目录。换号直接重新登录即可。',
              ),
            ),
            const SizedBox(height: 20),
          ],
          Text('手机号或邮箱', style: T.caption),
          const SizedBox(height: 6),
          TextField(
            controller: _account,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            enabled: !_busy,
            decoration: loginInputDecoration('注册用的手机号或邮箱'),
            style: const TextStyle(fontSize: 15),
          ),
          const SizedBox(height: 14),
          ...passwordLoginFields(
            password: _password,
            passwordHint: '密码（可含符号）',
            obscure: _obscure,
            toggleVisibility: () => setState(() => _obscure = !_obscure),
            busy: _busy,
            onSubmit: () {
              if (!_busy) _login();
            },
            error: _error,
            status: _status,
          ),
          const SizedBox(height: 26),
          Divider(color: AppColors.line, height: 1),
          const SizedBox(height: 22),
          StaggerItem(
            index: 2,
            group: 'cwm-login',
            track: false,
            child: loginNotice(
              icon: IosIcons.vpn_key_rounded,
              title: '用票据登录（密码登不上时用这个）',
              body:
                  '抓包得到 login_token（32 位十六进制）与 account（形如 书客123456789），'
                  '填在下面即可。票据只存在应用私有目录。',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _tokenAccount,
            autocorrect: false,
            enabled: !_busy,
            decoration: loginInputDecoration('account，形如 书客123456789'),
            style: const TextStyle(fontSize: 15),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _tokenValue,
            autocorrect: false,
            enableSuggestions: false,
            enabled: !_busy,
            decoration: loginInputDecoration('login_token，32 位十六进制'),
            style: const TextStyle(fontSize: 15),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 44,
            width: double.infinity,
            child: OutlinedButton(
              onPressed: _busy ? null : _importFromToken,
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.accent,
                side: BorderSide(color: AppColors.line),
                shape: Ios27Radii.shape(Ios27Radii.pill),
              ),
              child: const Text('用票据登录'),
            ),
          ),
          const SizedBox(height: 22),
          StaggerItem(
            index: 3,
            group: 'cwm-login',
            track: false,
            child: loginNotice(
              icon: IosIcons.info_outline_rounded,
              title: '登录后能多下到什么',
              body:
                  '刺猬猫的 VIP 章在网页端是服务端拼好的加密图片，网页文本接口直接回'
                  '「此章节需图片化」，所以不登录只能读免费章；'
                  '用 App 接口登录后，已购买的 VIP 章是纯文本，可以直接下载导出。',
            ),
          ),
          if (s != null) ...[
            const SizedBox(height: 18),
            Pressable(
              onTap: _busy
                  ? null
                  : () async {
                      await CwmApi.instance.logout();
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

  /// 网页登录区块：图标化付费章的唯一出口。
  Widget _webLoginCard() {
    final logged = _webLoggedIn;
    final accent = logged == true
        ? AppColors.accent
        : (logged == false ? AppColors.danger : AppColors.inkSoft);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: Ios27Radii.radius(Ios27Radii.sm),
        border: Border.all(
          color: logged == true
              ? AppColors.accent.withValues(alpha: 0.35)
              : AppColors.line,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                logged == true
                    ? IosIcons.check_circle_rounded
                    : IosIcons.public_rounded,
                size: 18,
                color: accent,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  logged == true ? '网页登录：已登录' : '网页登录（付费章要靠它）',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '刺猬猫的付费 VIP 章在网页端只给一张整页图片，取图那三步只认网页'
            'Cookie，App 账号登录不带这个。只登 App 时免费章正常、付费章会报'
            '「需要登录」，就是这个原因。',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.55,
              color: AppColors.inkSoft,
            ),
          ),
          if (_webStatus.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              _webStatus,
              style: TextStyle(fontSize: 12, height: 1.5, color: accent),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 42,
                  child: FilledButton(
                    onPressed: _busy
                        ? null
                        : () async {
                            final src = sources.all
                                .where((e) => e.goSite == 'ciweimao')
                                .firstOrNull;
                            if (src == null) {
                              setState(() => _webStatus = '书源列表里找不到刺猬猫源');
                              return;
                            }
                            await _webLogin(src);
                          },
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.accent,
                      shape: Ios27Radii.shape(Ios27Radii.pill),
                    ),
                    child: Text(
                      logged == true ? '重新网页登录' : '打开网页登录',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                height: 42,
                child: OutlinedButton(
                  onPressed: _busy ? null : _probeWebLogin,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.accent,
                    side: BorderSide(color: AppColors.line),
                    shape: Ios27Radii.shape(Ios27Radii.pill),
                  ),
                  child: const Text('刷新状态'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
