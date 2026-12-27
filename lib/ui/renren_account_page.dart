/// 人人书库账号：登录 / 注册 / 退出。
///
/// 阅读链路（搜索、目录、正文、书评读取）都不需要登录；只有写操作
/// （发书评、回复、点赞、求书）要账号。登录态和设备令牌一起存在
/// files/renren_device.json，下次启动自动恢复。
library;

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/renren_api.dart';
import 'accounts_page.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'widgets.dart';

class RenrenAccountPage extends StatefulWidget {
  const RenrenAccountPage({super.key, this.hint});

  /// 从写操作跳过来时的提示语，比如「登录后才能发书评」。
  final String? hint;

  @override
  State<RenrenAccountPage> createState() => _RenrenAccountPageState();
}

class _RenrenAccountPageState extends State<RenrenAccountPage> {
  final TextEditingController _uname = TextEditingController();
  final TextEditingController _pass = TextEditingController();
  bool _register = false;
  bool _busy = false;
  bool _obscure = true;
  String _error = '';

  @override
  void dispose() {
    _uname.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final u = _uname.text.trim();
    final p = _pass.text;
    if (u.isEmpty || p.isEmpty) {
      setState(() => _error = _register ? '请填写手机号和密码' : '请填写账号和密码');
      return;
    }
    if (_register && p.length < 6) {
      setState(() => _error = '密码至少 6 位');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      if (_register) {
        await RenrenApi.instance.authRegister(u, p);
      } else {
        await RenrenApi.instance.authLogin(u, p);
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString().replaceFirst('RenrenException: ', '');
      });
    }
  }

  Future<void> _logout() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await RenrenApi.instance.authLogout();
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('退出失败：$e')));
      return;
    }
    if (!mounted) return;
    setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    final api = RenrenApi.instance;
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 20, 4),
        child: Row(
          children: [
            const NavBack(),
            Expanded(child: Text('人人书库账号', style: T.title)),
          ],
        ),
      ),
      content: api.loggedIn ? _signedIn(api, topInset) : _form(topInset),
    );
  }

  Widget _signedIn(RenrenApi api, double topInset) {
    return ListView(
      padding: EdgeInsets.fromLTRB(20, topInset + 16, 20, 28),
      children: [
        Container(
          padding: const EdgeInsets.all(18),
          decoration: ShapeDecoration(
            color: AppColors.surface,
            shape: Ios27Radii.shape(Ios27Radii.lg),
          ),
          child: Row(
            children: [
              Container(
                width: 52,
                height: 52,
                alignment: Alignment.center,
                decoration: ShapeDecoration(
                  color: AppColors.accentSoft,
                  shape: Ios27Radii.shape(Ios27Radii.pill),
                ),
                child: Text(
                  (api.nickname.isEmpty ? '读' : api.nickname).characters.first,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: AppColors.accent,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      api.nickname.isEmpty ? '已登录的读者' : api.nickname,
                      style: T.section,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    Text('UID ${api.uid}', style: T.caption),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Text('现在可以发书评、给书打分、回复和点赞，也可以在书荒互助里发求书帖。', style: T.caption),
        const SizedBox(height: 20),
        GhostButton(
          label: _busy ? '正在退出…' : '退出登录',
          onTap: _busy ? null : _logout,
        ),
      ],
    );
  }

  Widget _form(double topInset) {
    return ListView(
      padding: EdgeInsets.fromLTRB(
        20,
        topInset + 16,
        20,
        24 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      children: [
        if (widget.hint != null && widget.hint!.isNotEmpty) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: ShapeDecoration(
              color: AppColors.accentSoft,
              shape: Ios27Radii.shape(Ios27Radii.md),
            ),
            child: Text(
              widget.hint!,
              style: TextStyle(fontSize: 12.5, color: AppColors.accent),
            ),
          ),
          const SizedBox(height: 14),
        ],
        Row(
          children: [
            _tab('登录', !_register, () => setState(() => _register = false)),
            const SizedBox(width: 8),
            _tab('注册', _register, () => setState(() => _register = true)),
          ],
        ),
        const SizedBox(height: 16),
        _field(
          controller: _uname,
          hint: '手机号',
          icon: IosIcons.person_rounded,
          keyboard: TextInputType.phone,
        ),
        const SizedBox(height: 12),
        _field(
          controller: _pass,
          hint: '密码',
          icon: IosIcons.lock_outline_rounded,
          obscure: _obscure,
          suffix: Pressable(
            onTap: () => setState(() => _obscure = !_obscure),
            child: Icon(
              _obscure
                  ? IosIcons.visibility_outlined
                  : IosIcons.visibility_off_outlined,
              size: 18,
              color: AppColors.inkSoft,
            ),
          ),
        ),
        if (_error.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            _error,
            style: TextStyle(fontSize: 12.5, color: AppColors.danger),
          ),
        ],
        const SizedBox(height: 18),
        PrimaryButton(
          label: _busy ? '请稍候…' : (_register ? '注册并登录' : '登录'),
          onTap: _busy ? null : _submit,
        ),
        const SizedBox(height: 12),
        Text(
          _register
              ? '用手机号注册后会自动登录；账号只用于书评和求书，不影响看书。'
              : '先注册一个账号再用；登录态只保存在本机。',
          style: T.caption,
        ),
        const SizedBox(height: 8),
        Pressable(
          onTap: () => setState(() {
            _register = !_register;
            _error = '';
          }),
          child: Text(
            _register ? '已有账号？去登录' : '没有账号？去注册',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: AppColors.accent,
            ),
          ),
        ),
      ],
    );
  }

  Widget _tab(String label, bool active, VoidCallback onTap) {
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
        decoration: ShapeDecoration(
          color: active ? AppColors.accentSoft : AppColors.surfaceAlt,
          shape: Ios27Radii.shape(Ios27Radii.pill),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active ? AppColors.accent : AppColors.inkSoft,
          ),
        ),
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    bool obscure = false,
    TextInputType? keyboard,
    Widget? suffix,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      keyboardType: keyboard,
      style: T.body,
      decoration: InputDecoration(
        hintText: hint,
        prefixIcon: Icon(icon, size: 18, color: AppColors.inkSoft),
        suffixIcon: suffix,
        isDense: true,
        filled: true,
        fillColor: AppColors.surface,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 14,
        ),
        border: OutlineInputBorder(
          borderRadius: Ios27Radii.radius(Ios27Radii.md),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: Ios27Radii.radius(Ios27Radii.md),
          borderSide: BorderSide(color: AppColors.line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: Ios27Radii.radius(Ios27Radii.md),
          borderSide: BorderSide(color: AppColors.accent, width: 1.4),
        ),
      ),
    );
  }
}

/// 写操作前的登录闸门：已登录直接返回 true；未登录先跳账号页，登录成功再回来。
Future<bool> ensureRenrenLogin(
  BuildContext context, {
  String hint = '登录后才能发书评、回复和点赞',
}) async {
  if (RenrenApi.instance.loggedIn) return true;
  final ok = await Navigator.of(context).push<bool>(
    MaterialPageRoute<bool>(
      builder: (_) => AccountsPage(
        focus: 'renren',
        hint: hint,
        popOnLogin: true,
      ),
    ),
  );
  return ok == true && RenrenApi.instance.loggedIn;
}
