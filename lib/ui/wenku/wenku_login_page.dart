/// 文库账号登录。
///
/// 只提交一次表单，不保存密码（站点用 Cookie 维持会话，密码落盘没有意义且有风险）。
/// 登录成功后 Cookie 由 cookie_jar 落进 files/wenku，App 重启仍然有效。
library;

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../main.dart';
import '../../wenku/wenku_exception.dart';
import '../motion/stagger.dart';
import '../ios27/page_chrome.dart';
import '../ios27/tablet.dart';
import '../widgets.dart';
import 'wenku_web_login_page.dart';

class WenkuLoginPage extends StatefulWidget {
  const WenkuLoginPage({super.key});

  @override
  State<WenkuLoginPage> createState() => _WenkuLoginPageState();
}

class _WenkuLoginPageState extends State<WenkuLoginPage> {
  final _user = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  String? _error;
  bool _loggedIn = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    final ok = await wenku.session.checkLoggedIn();
    if (!mounted) return;
    setState(() => _loggedIn = ok);
  }

  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    if (_busy) return;
    final u = _user.text.trim();
    final p = _pass.text;
    if (u.isEmpty || p.isEmpty) {
      setState(() => _error = '账号和密码都要填');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await wenku.session.login(u, p);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _loggedIn = true;
      });
      wenku.clearCache();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('登录成功'), duration: Duration(seconds: 2)),
      );
    } on WenkuException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '登录失败：$e';
      });
    }
  }

  Future<void> _logout() async {
    await wenku.session.logout();
    wenku.clearCache();
    if (!mounted) return;
    setState(() => _loggedIn = false);
  }

  /// 应用内打开真实网页完成登录/注册，再把 Cookie 同步回来。
  /// 网页自己处理 GBK 编码、隐藏字段、验证码和跳转，比表单登录稳得多。
  Future<void> _openWeb(WenkuWebMode mode) async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => WenkuWebLoginPage(mode: mode)),
    );
    await _check();
    if (!mounted) return;
    setState(() {}); // 网页里可能换过站点地址
    if (_loggedIn) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('网页登录已同步'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 50.0;
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 6, 16, 0),
        child: Row(
          children: [
            const NavBack(),
            const SizedBox(width: 4),
            Text('文库账号', style: T.title),
          ],
        ),
      ),
      content: Builder(
        builder: (context) => SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            20,
            PageChrome.topInsetOf(context, headH) + 20,
            20,
            30 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: _loggedIn ? _loggedInView() : _formView(),
        ),
      ),
    );
  }

  Widget _loggedInView() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: ShapeDecoration(
            color: AppColors.accentSoft,
            shape: Ios27Radii.shape(Ios27Radii.md),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    IosIcons.check_circle_rounded,
                    size: 17,
                    color: AppColors.accent,
                  ),
                  const SizedBox(width: 7),
                  Text(
                    '已登录',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.accent,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 9),
              Text(
                '搜索、在线书架、正文都可以正常访问了。',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.6,
                  color: AppColors.inkSoft,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        GhostButton(label: '退出登录', onTap: _logout),
        const SizedBox(height: 26),
        StaggerItem(
          index: 2,
          group: 'wenku-login',
          track: false,
          child: _note(),
        ),
      ],
    );
  }

  /// 网页登录入口。站点首页的「关闭公告」容易让人误以为不能注册，
  /// 但 `/register.php` 与 `/login.php` 都还活着，网页里可以直接注册。
  Widget _webEntry() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: AppColors.accentSoft,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(IosIcons.public_rounded, size: 16, color: AppColors.accent),
              const SizedBox(width: 7),
              Text(
                '推荐：应用内网页登录 / 注册',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.accent,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '首页的「本站正式关闭」只是公告，登录与注册端点仍然可用。'
            '在网页里可以直接注册新账号；登录成功后应用会自动接管会话 Cookie，'
            '验证码、编码和跳转都由站点自己处理。',
            style: TextStyle(
              fontSize: 12,
              height: 1.65,
              color: AppColors.inkSoft,
            ),
          ),
          const SizedBox(height: 11),
          Row(
            children: [
              Expanded(
                child: PrimaryButton(
                  label: '网页登录',
                  icon: IosIcons.login_rounded,
                  dense: true,
                  onTap: () => _openWeb(WenkuWebMode.login),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: GhostButton(
                  label: '注册新账号',
                  icon: IosIcons.person_add_alt_rounded,
                  dense: true,
                  onTap: () => _openWeb(WenkuWebMode.register),
                ),
              ),
            ],
          ),
          const SizedBox(height: 9),
          Text(
            '当前站点：${wenku.session.baseUrl}（网页里可切换线路）',
            style: TextStyle(fontSize: 11.3, color: AppColors.inkSoft),
          ),
        ],
      ),
    );
  }

  Widget _formView() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '文库的大部分功能（尤其是搜索）要求登录。'
          '账号就是你在 wenku8 网站上的账号，密码只用于这一次提交，不会被保存。',
          style: TextStyle(
            fontSize: 12.8,
            height: 1.7,
            color: AppColors.inkSoft,
          ),
        ),
        const SizedBox(height: 16),
        // 【v1.32.0 错峰入场】网页登录入口 → 输入框 → 兜底说明，依次落位。
        StaggerItem(
          index: 0,
          group: 'wenku-login',
          track: false,
          child: _webEntry(),
        ),
        const SizedBox(height: 24),
        _field(
          controller: _user,
          label: '账号',
          hint: '文库用户名',
          icon: IosIcons.person_outline_rounded,
        ),
        const SizedBox(height: 12),
        _field(
          controller: _pass,
          label: '密码',
          hint: '文库密码',
          icon: IosIcons.lock_outline_rounded,
          obscure: _obscure,
          trailing: IconButton(
            onPressed: () => setState(() => _obscure = !_obscure),
            icon: Icon(
              _obscure
                  ? IosIcons.visibility_off_outlined
                  : IosIcons.visibility_outlined,
              size: 18,
              color: AppColors.inkSoft,
            ),
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: ShapeDecoration(
              color: AppColors.surface,
              shape: Ios27Radii.shape(Ios27Radii.sm),
            ),
            child: Text(
              _error!,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.6,
                color: AppColors.inkSoft,
              ),
            ),
          ),
        ],
        const SizedBox(height: 20),
        _busy
            ? const Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            : PrimaryButton(label: '登录', onTap: _login),
        const SizedBox(height: 28),
        StaggerItem(
          index: 2,
          group: 'wenku-login',
          track: false,
          child: _note(),
        ),
      ],
    );
  }

  Widget _note() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '如果登录一直失败',
            style: TextStyle(
              fontSize: 12.8,
              fontWeight: FontWeight.w600,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 7),
          Text(
            '1. 站点开启验证码、或换了表单字段时，表单登录会被拦下；'
            '改用上面的「网页登录」最稳。\n'
            '2. 部分网络访问不了文库站点，会先卡在连接超时；'
            '网页里点右上角 DNS 图标可切换 / 自定义站点地址。\n'
            '3. 文库限制登录频率，连续输错会被临时封禁，等几分钟再试。',
            style: TextStyle(
              fontSize: 12,
              height: 1.75,
              color: AppColors.inkSoft,
            ),
          ),
        ],
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    bool obscure = false,
    Widget? trailing,
  }) {
    return Container(
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Row(
        children: [
          const SizedBox(width: 13),
          IosIcon(icon, size: 18, color: AppColors.inkSoft),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: controller,
              obscureText: obscure,
              style: const TextStyle(fontSize: 14.5),
              decoration: InputDecoration(
                isDense: true,
                filled: false,
                border: InputBorder.none,
                focusedBorder: InputBorder.none,
                enabledBorder: InputBorder.none,
                labelText: label,
                labelStyle: TextStyle(color: AppColors.inkSoft, fontSize: 13),
                hintText: hint,
                hintStyle: TextStyle(
                  color: AppColors.inkSoft.withValues(alpha: 0.6),
                  fontSize: 13.5,
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 15),
              ),
            ),
          ),
          if (trailing != null) trailing,
          const SizedBox(width: 6),
        ],
      ),
    );
  }
}
