/// 禁漫（JM）账号与账号相关页面：登录、签到、收藏夹、追更、观看历史、收藏标签。
///
/// 所有接口走 [JmApi] 的移动端签名/AES 通道；登录态保存在应用私有目录的
/// 混淆文件 jm_account.dat，不写日志。任何失败都会明确提示，不静默失败。
library;

import 'package:flutter/material.dart';

import '../../core/ios27.dart';
import '../../core/theme.dart';
import '../../data/jm_api.dart';
import '../../manga/manga_models.dart';
import '../accounts_page.dart';
import '../ios27/icons.dart';
import '../ios27/page_chrome.dart';
import '../ios27/tablet.dart';
import '../manga/manga_detail_page.dart';
import '../widgets.dart';

import 'package:moyue_reader/ui/glass/glass_kit.dart';

String get _kJmReferer => JmApi.instance.base;
final RegExp _kJmTagSepRe = RegExp(r'[,，]');

MangaBrief jmMangaBrief(
  String id,
  String title,
  String cover, {
  String latest = '',
}) => MangaBrief(
  id: id,
  title: title,
  cover: cover,
  sourceId: 'jm',
  url: '$_kJmReferer/album/$id',
  latest: latest,
);

String _errText(Object e) {
  final s = e.toString();
  return s
      .replaceFirst('JmException: ', '')
      .replaceFirst('Exception: ', '')
      .replaceFirst('FormatException: ', '');
}

/// 写操作前的登录闸门：已登录直接返回 true；未登录先跳账号页，登录成功再回来。
Future<bool> ensureJmLogin(
  BuildContext context, {
  String hint = '登录禁漫账号后才能进行此操作',
}) async {
  if (!JmApi.instance.gateEnabled) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('成人模式未开启，请先在设置中开启'),
        duration: Duration(seconds: 2),
      ),
    );
    return false;
  }
  if (JmApi.instance.loggedIn) return true;
  final ok = await Navigator.of(context).push<bool>(
    MaterialPageRoute<bool>(
      builder: (_) => AccountsPage(
        focus: 'jm',
        hint: hint,
        popOnLogin: true,
      ),
    ),
  );
  return ok == true && JmApi.instance.loggedIn;
}

class JmAccountPage extends StatefulWidget {
  const JmAccountPage({super.key, this.hint, this.popOnLogin = false});

  final String? hint;
  final bool popOnLogin;

  @override
  State<JmAccountPage> createState() => _JmAccountPageState();
}

class _JmAccountPageState extends State<JmAccountPage> {
  final _uname = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  String _error = '';
  String _profileNote = '';
  Map<String, dynamic> _profile = <String, dynamic>{};

  @override
  void initState() {
    super.initState();
    if (!JmApi.instance.gateEnabled) return;
    if (JmApi.instance.loggedIn) {
      _refreshProfile(silent: true);
    }
  }

  @override
  void dispose() {
    _uname.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _refreshProfile({bool silent = false}) async {
    if (!JmApi.instance.loggedIn) return;
    try {
      final p = await JmApi.instance.userProfile();
      if (!mounted) return;
      setState(() {
        _profile = p;
        _profileNote = '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _profileNote = '资料刷新失败：${_errText(e)}';
      });
      if (!silent) _toast('资料刷新失败：${_errText(e)}');
    }
  }

  Future<void> _submit() async {
    if (_busy) return;
    final u = _uname.text.trim();
    final p = _pass.text;
    if (u.isEmpty || p.isEmpty) {
      setState(() => _error = '请填写账号和密码');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await JmApi.instance.login(u, p);
      if (!mounted) return;
      if (widget.popOnLogin) {
        Navigator.of(context).pop(true);
        return;
      }
      setState(() => _busy = false);
      await _refreshProfile(silent: true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _errText(e);
      });
    }
  }

  Future<void> _logout() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await JmApi.instance.logout();
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        _toast('退出失败：${_errText(e)}');
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _profile = <String, dynamic>{};
      _profileNote = '';
    });
  }

  Future<void> _checkin() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final r = await JmApi.instance.dailyCheckin();
      if (!mounted) return;
      _toast(r.already ? '今天已经签到过了' : '签到成功：${r.msg}');
      await _refreshProfile(silent: true);
    } catch (e) {
      if (!mounted) return;
      _toast('签到失败：${_errText(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _open(Widget page) async {
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final api = JmApi.instance;
    if (!api.gateEnabled) {
      const headH = 52.0;
      return PageChrome(
        headerHeight: headH,
        background: AppColors.bg,
        header: Padding(
          padding: const EdgeInsets.fromLTRB(6, 4, 20, 4),
          child: Align(alignment: Alignment.centerLeft, child: const NavBack()),
        ),
        content: Padding(
          padding: EdgeInsets.only(top: PageChrome.topInsetOf(context, headH)),
          child: const Center(child: Text('成人模式未开启')),
        ),
      );
    }
    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 16, 4),
        child: Row(
          children: [
            const NavBack(),
            Expanded(child: Text('禁漫账号', style: T.title)),
            if (api.loggedIn)
              Pressable(
                onTap: _busy ? null : () => _refreshProfile(),
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Text(
                    '刷新',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.accent,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
      content: api.loggedIn ? _signedIn(api, topInset) : _form(topInset),
    );
  }

  Widget _row({
    required IconData icon,
    required String title,
    String? value,
    VoidCallback? onTap,
  }) {
    return Pressable(
      onTap: onTap,
      scale: 0.98,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(Ios27Radii.md),
        ),
        child: Row(
          children: [
            IosIcon(icon, size: 19, color: AppColors.accent),
            const SizedBox(width: 11),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
            ),
            if (value != null && value.isNotEmpty) ...[
              Text(value, style: T.caption),
              const SizedBox(width: 4),
            ],
            Icon(
              IosIcons.chevron_right_rounded,
              size: 17,
              color: AppColors.inkFaint,
            ),
          ],
        ),
      ),
    );
  }

  Widget _signedIn(JmApi api, double topInset) {
    final nick = api.nickname.isEmpty ? api.username : api.nickname;
    final initial = nick.isEmpty ? '漫' : nick.characters.first;
    return ListView(
      padding: EdgeInsets.fromLTRB(20, topInset + 12, 20, 28),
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
                width: 54,
                height: 54,
                alignment: Alignment.center,
                decoration: ShapeDecoration(
                  color: AppColors.accentSoft,
                  shape: Ios27Radii.shape(Ios27Radii.pill),
                ),
                child: Text(
                  initial,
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
                      nick.isEmpty ? '已登录的漫友' : nick,
                      style: T.section,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    Text('UID ${api.uid}', style: T.caption),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Text('金币 ${api.coin}', style: T.caption),
                        if (api.levelName.isNotEmpty) ...[
                          const SizedBox(width: 10),
                          Text('等级 ${api.levelName}', style: T.caption),
                        ],
                      ],
                    ),
                    if (api.email.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(api.email, style: T.caption),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (_profileNote.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            _profileNote,
            style: TextStyle(fontSize: 12, color: AppColors.danger),
          ),
        ],
        const SizedBox(height: 16),
        PrimaryButton(
          label: _busy ? '请稍候…' : '每日签到',
          onTap: _busy ? null : _checkin,
        ),
        const SizedBox(height: 14),
        _row(
          icon: IosIcons.favorite_border_rounded,
          title: '我的收藏',
          value: '${_profile['album_favorites'] ?? ''}',
          onTap: () => _open(const JmFavoritesPage()),
        ),
        _row(
          icon: IosIcons.bookmark_border_rounded,
          title: '追更列表',
          onTap: () =>
              _open(const JmAlbumListPage(title: '追更列表', tracking: true)),
        ),
        _row(
          icon: IosIcons.history_rounded,
          title: '观看历史',
          onTap: () =>
              _open(const JmAlbumListPage(title: '观看历史', tracking: false)),
        ),
        _row(
          icon: IosIcons.label_outline_rounded,
          title: '收藏标签',
          onTap: () => _open(const JmFavoriteTagsPage()),
        ),
        const SizedBox(height: 12),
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
        _field(
          controller: _uname,
          hint: '禁漫账号 / 邮箱',
          icon: IosIcons.person_outline_rounded,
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
          label: _busy ? '请稍候…' : '登录',
          onTap: _busy ? null : _submit,
        ),
        const SizedBox(height: 12),
        Text(
          '登录态仅保存在本机应用私有目录（混淆文件），用于点赞、收藏、评论、追更与签到；不登录也能正常搜索和看图。',
          style: T.caption,
        ),
      ],
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    bool obscure = false,
    Widget? suffix,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      style: T.body,
      decoration: InputDecoration(
        hintText: hint,
        prefixIcon: IosIcon(icon, size: 18, color: AppColors.inkSoft),
        suffixIcon: suffix,
        isDense: true,
        filled: true,
        fillColor: AppColors.surface,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 14,
        ),
        border: ShapedInputBorder(
          shape: Ios27Radii.shape(Ios27Radii.md),
          borderSide: BorderSide.none,
        ),
        enabledBorder: ShapedInputBorder(
          shape: Ios27Radii.shape(Ios27Radii.md),
          borderSide: BorderSide(color: AppColors.line),
        ),
        focusedBorder: ShapedInputBorder(
          shape: Ios27Radii.shape(Ios27Radii.md),
          borderSide: BorderSide(color: AppColors.accent, width: 1.4),
        ),
      ),
    );
  }
}

/// 收藏夹列表 + 收藏的漫画 + 收藏夹增删改/移动。
class JmFavoritesPage extends StatefulWidget {
  const JmFavoritesPage({super.key});

  @override
  State<JmFavoritesPage> createState() => _JmFavoritesPageState();
}

class _JmFavoritesPageState extends State<JmFavoritesPage> {
  final List<JmBrief> _items = <JmBrief>[];
  List<JmFavoriteFolder> _folders = <JmFavoriteFolder>[];
  String _folderId = '0';
  int _page = 1;
  int _total = 0;
  int _gen = 0;
  bool _loading = true;
  bool _more = false;
  String _error = '';
  String _busyId = '';
  bool _sheetBusy = false;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  Future<void> _load({bool reset = false}) async {
    if (!reset && (_more || _loading)) return;
    final gen = reset ? ++_gen : _gen;
    final page = reset ? 1 : _page + 1;
    setState(() {
      if (reset) {
        _loading = true;
        _more = false;
        _error = '';
      } else {
        _more = true;
      }
    });
    try {
      final r = await JmApi.instance.favoriteFolder(
        page: page,
        folderId: _folderId,
      );
      if (!mounted || gen != _gen) return;
      setState(() {
        if (reset) _items.clear();
        final seen = _items.map((e) => e.id).toSet();
        for (final b in r.items) {
          if (seen.add(b.id)) _items.add(b);
        }
        if (reset) {
          _folders = r.folders;
          _total = r.total;
        } else if (r.total > 0) {
          _total = r.total;
        }
        _page = page;
        _loading = false;
        _more = false;
        _error = '';
      });
    } catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _loading = false;
        _more = false;
        _error = _errText(e);
      });
    }
  }

  Future<void> _pickFolder(String id) async {
    if (_folderId == id) return;
    setState(() => _folderId = id);
    await _load(reset: true);
  }

  Future<String?> _prompt(String title, {String initial = ''}) async {
    final ctrl = TextEditingController(text: initial);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => GlassAlertDialog(
        backgroundColor: AppColors.surface,
        title: Text(title, style: T.section),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: T.body,
          decoration: const InputDecoration(hintText: '收藏夹名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return res;
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _manageFolders() async {
    String? sheetNote;
    var sheetNoteIsError = false;
    await showSheet<void>(
      context,
      Builder(
        builder: (ctx) {
          return StatefulBuilder(
            builder: (ctx, setSheet) {
              Future<void> run(Future<void> Function() fn, String okMsg) async {
                if (_sheetBusy) return;
                _sheetBusy = true;
                sheetNote = null;
                if (ctx.mounted) setSheet(() {});
                try {
                  await fn();
                  if (!mounted) return;
                  sheetNote = okMsg;
                  sheetNoteIsError = false;
                  await _load(reset: true);
                } catch (e) {
                  if (mounted) {
                    sheetNote = _errText(e);
                    sheetNoteIsError = true;
                  }
                } finally {
                  _sheetBusy = false;
                  if (mounted && ctx.mounted) setSheet(() {});
                }
              }

              return SafeArea(
                child: Padding(
                  // 键盘避让已由 GlassSheetSurface 统一处理；这里再叠加
                  // viewInsets 会让面板高度翻倍、内容被裁掉。
                  padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(child: Text('管理收藏夹', style: T.section)),
                          TextButton(
                            onPressed: _sheetBusy
                                ? null
                                : () async {
                                    final name = await _prompt('新建收藏夹');
                                    if (name == null || name.isEmpty) return;
                                    await run(
                                      () => JmApi.instance.createFavoriteFolder(
                                        name,
                                      ),
                                      '已新建收藏夹',
                                    );
                                  },
                            child: const Text('新建'),
                          ),
                        ],
                      ),
                      if (sheetNote != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          decoration: ShapeDecoration(
                            color: sheetNoteIsError
                                ? AppColors.danger.withValues(alpha: 0.12)
                                : AppColors.accentSoft,
                            shape: Ios27Radii.shape(Ios27Radii.sm),
                          ),
                          child: Text(
                            sheetNote!,
                            style: T.caption.copyWith(
                              color: sheetNoteIsError
                                  ? AppColors.danger
                                  : AppColors.ink,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 6),
                      if (_folders.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 18),
                          child: Text('还没有自定义收藏夹，点右上角「新建」', style: T.caption),
                        )
                      else
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: MediaQuery.sizeOf(ctx).height * 0.5,
                          ),
                          child: ListView(
                            shrinkWrap: true,
                            children: [
                              for (final f in _folders) ...[
                                Row(
                                  children: [
                                    const Icon(
                                      IosIcons.folder_outlined,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        '${f.name}  ·  ${f.id}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: T.body,
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: '重命名',
                                      icon: const Icon(
                                        IosIcons.pencil_outlined,
                                        size: 18,
                                      ),
                                      onPressed: _sheetBusy
                                          ? null
                                          : () async {
                                              final name = await _prompt(
                                                '重命名收藏夹',
                                                initial: f.name,
                                              );
                                              if (name == null || name.isEmpty)
                                                return;
                                              await run(
                                                () => JmApi.instance
                                                    .renameFavoriteFolder(
                                                      f.id,
                                                      name,
                                                    ),
                                                '已重命名',
                                              );
                                            },
                                    ),
                                    IconButton(
                                      tooltip: '删除',
                                      icon: Icon(
                                        IosIcons.delete_outline_rounded,
                                        size: 18,
                                        color: AppColors.danger,
                                      ),
                                      onPressed: _sheetBusy
                                          ? null
                                          : () async {
                                              final deletingCurrent =
                                                  f.id == _folderId;
                                              await run(() async {
                                                await JmApi.instance
                                                    .deleteFavoriteFolder(f.id);
                                                if (deletingCurrent)
                                                  _folderId = '0';
                                              }, '已删除收藏夹');
                                            },
                                    ),
                                  ],
                                ),
                                const Divider(height: 1),
                              ],
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _moveAlbum(JmBrief b) async {
    if (_busyId.isNotEmpty) return;
    setState(() => _busyId = b.id);
    try {
      final page = await JmApi.instance.favoriteFolder(page: 1, folderId: '0');
      if (!mounted) return;
      final folders = page.folders.where((f) => f.id != '0').toList();
      if (folders.isEmpty) {
        _toast('还没有自定义收藏夹，请先在收藏页右上角新建');
        return;
      }
      final picked = await showSheet<JmFavoriteFolder>(
        context,
        Builder(
          builder: (ctx) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
                  child: Text('移动到收藏夹', style: T.section),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final f in folders)
                        ListTile(
                          dense: true,
                          leading: const Icon(
                            IosIcons.folder_outlined,
                            size: 20,
                          ),
                          title: Text(f.name),
                          onTap: () => Navigator.of(ctx).pop(f),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      );
      if (picked == null || !mounted) return;
      await JmApi.instance.moveFavoriteAlbum(b.id, picked.id);
      if (!mounted) return;
      _toast('已移动到「${picked.name}」');
      await _load(reset: true);
    } catch (e) {
      if (mounted) _toast('移动失败：${_errText(e)}');
    } finally {
      if (mounted) {
        setState(() => _busyId = '');
      } else {
        _busyId = '';
      }
    }
  }

  Future<void> _removeFavorite(JmBrief b) async {
    if (_busyId.isNotEmpty) return;
    setState(() => _busyId = b.id);
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => GlassAlertDialog(
          backgroundColor: AppColors.surface,
          title: Text('取消收藏', style: T.section),
          content: Text('将「${b.name}」从收藏夹移除？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('移除'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      await JmApi.instance.toggleFavoriteAlbum(b.id, expectedType: 'remove');
      if (!mounted) return;
      _toast('已取消收藏');
      await _load(reset: true);
    } catch (e) {
      if (mounted) _toast('取消收藏失败：${_errText(e)}');
    } finally {
      if (mounted) {
        setState(() => _busyId = '');
      } else {
        _busyId = '';
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final canMore = _items.length < _total;
    const headH = 94.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
            child: Row(
              children: [
                const NavBack(),
                Expanded(child: Text('我的收藏', style: T.title)),
                TextButton(
                  onPressed: _loading ? null : _manageFolders,
                  child: const Text('管理收藏夹'),
                ),
                Pressable(
                  onTap: _loading ? null : () => _load(reset: true),
                  child: const Padding(
                    padding: EdgeInsets.all(6),
                    child: Icon(IosIcons.refresh_rounded, size: 20),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 42,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                _folderChip('默认收藏', '0'),
                for (final f in _folders)
                  if (f.id != '0') _folderChip(f.name, f.id),
              ],
            ),
          ),
        ],
      ),
      content: _body(canMore, topInset),
    );
  }

  Widget _folderChip(String name, String id) {
    final on = id == _folderId;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Pressable(
        onTap: () => _pickFolder(id),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: ShapeDecoration(
            color: on ? AppColors.accentSoft : AppColors.surfaceAlt,
            shape: Ios27Radii.shape(Ios27Radii.pill),
          ),
          child: Text(
            name,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: on ? FontWeight.w700 : FontWeight.w500,
              color: on ? AppColors.accent : AppColors.inkSoft,
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(bool canMore, double topInset) {
    if (_loading) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: const Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_error.isNotEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: EmptyHint(
          icon: IosIcons.error_outline_rounded,
          title: '加载失败',
          hint: _error,
          action: Pressable(
            onTap: () => _load(reset: true),
            child: Text(
              '重试',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppColors.accent,
              ),
            ),
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: const EmptyHint(
          icon: IosIcons.favorite_border_rounded,
          title: '收藏夹是空的',
          hint: '在漫画详情页点「收藏」后会出现在这里',
        ),
      );
    }
    return ListView(
      padding: EdgeInsets.fromLTRB(16, topInset + 8, 16, 28),
      children: [
        for (final b in _items)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(10),
            decoration: ShapeDecoration(
              color: AppColors.surface,
              shape: Ios27Radii.shape(Ios27Radii.md),
            ),
            child: Row(
              children: [
                Pressable(
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => MangaDetailPage(
                        brief: jmMangaBrief(
                          b.id,
                          b.name,
                          b.cover,
                          latest: b.category,
                        ),
                      ),
                    ),
                  ),
                  child: Cover(
                    url: b.cover,
                    title: b.name,
                    width: 58,
                    height: 78,
                    referer: _kJmReferer,
                    radius: Ios27Radii.inner(Ios27Radii.md, 10),
                  ),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        b.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.ink,
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        b.author.isEmpty ? b.category : b.author,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: T.caption,
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          TextButton(
                            onPressed: _busyId.isNotEmpty
                                ? null
                                : () => _moveAlbum(b),
                            style: TextButton.styleFrom(
                              minimumSize: const Size(0, 28),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text(
                              '移动',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                          TextButton(
                            onPressed: _busyId.isNotEmpty
                                ? null
                                : () => _removeFavorite(b),
                            style: TextButton.styleFrom(
                              minimumSize: const Size(0, 28),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              foregroundColor: AppColors.danger,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text(
                              '取消收藏',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        Center(
          child: _more
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : canMore
              ? TextButton(
                  onPressed: () => _load(reset: false),
                  child: const Text('加载更多'),
                )
              : Text('没有更多了', style: T.caption),
        ),
      ],
    );
  }
}

/// 追更列表 / 观看历史共用页。
class JmAlbumListPage extends StatefulWidget {
  const JmAlbumListPage({
    super.key,
    required this.title,
    required this.tracking,
  });

  final String title;
  final bool tracking;

  @override
  State<JmAlbumListPage> createState() => _JmAlbumListPageState();
}

class _JmAlbumListPageState extends State<JmAlbumListPage> {
  final List<JmBrief> _items = <JmBrief>[];
  int _page = 1;
  int _total = 0;
  int _gen = 0;
  bool _loading = true;
  bool _more = false;
  String _error = '';
  String _busyId = '';

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  Future<void> _load({bool reset = false}) async {
    if (!reset && (_more || _loading)) return;
    final gen = reset ? ++_gen : _gen;
    final page = reset ? 1 : _page + 1;
    setState(() {
      if (reset) {
        _loading = true;
        _more = false;
        _error = '';
      } else {
        _more = true;
      }
    });
    try {
      final r = widget.tracking
          ? await JmApi.instance.albumTracking(page: page)
          : await JmApi.instance.watchList(page: page);
      if (!mounted || gen != _gen) return;
      setState(() {
        if (reset) _items.clear();
        final seen = _items.map((e) => e.id).toSet();
        for (final b in r.items) {
          if (seen.add(b.id)) _items.add(b);
        }
        _total = r.total;
        _page = page;
        _loading = false;
        _more = false;
        _error = '';
      });
    } catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _loading = false;
        _more = false;
        _error = _errText(e);
      });
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _remove(JmBrief b) async {
    if (_busyId.isNotEmpty) return;
    setState(() => _busyId = b.id);
    try {
      if (widget.tracking) {
        await JmApi.instance.toggleAlbumTracking(b.id);
        if (!mounted) return;
        _toast('已取消追更');
      } else {
        await JmApi.instance.deleteWatchItem(b.id);
        if (!mounted) return;
        _toast('已从观看历史移除');
      }
      setState(() {
        _items.removeWhere((e) => e.id == b.id);
        if (_total > 0) _total--;
        _busyId = '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _busyId = '');
      _toast('${widget.tracking ? '取消追更' : '移除'}失败：${_errText(e)}');
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final canMore = _items.length < _total;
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
            Expanded(child: Text(widget.title, style: T.title)),
            Pressable(
              onTap: _loading ? null : () => _load(reset: true),
              child: const Padding(
                padding: EdgeInsets.all(6),
                child: Icon(IosIcons.refresh_rounded, size: 20),
              ),
            ),
          ],
        ),
      ),
      content: _body(canMore, topInset),
    );
  }

  Widget _body(bool canMore, double topInset) {
    if (_loading) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: const Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_error.isNotEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: EmptyHint(
          icon: IosIcons.error_outline_rounded,
          title: '加载失败',
          hint: _error,
          action: Pressable(
            onTap: () => _load(reset: true),
            child: Text(
              '重试',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppColors.accent,
              ),
            ),
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: EmptyHint(
          icon: widget.tracking
              ? IosIcons.bookmark_border_rounded
              : IosIcons.history_rounded,
          title: '暂时没有记录',
          hint: widget.tracking ? '在漫画详情页点「追更」后会出现在这里' : '看过的漫画会出现在这里',
        ),
      );
    }
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(16, topInset + 8, 16, 28),
      itemCount: _items.length + 1,
      itemBuilder: (_, i) {
        if (i == _items.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Center(
              child: _more
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : canMore
                  ? TextButton(
                      onPressed: () => _load(reset: false),
                      child: const Text('加载更多'),
                    )
                  : Text('没有更多了', style: T.caption),
            ),
          );
        }
        final b = _items[i];
        final busy = _busyId == b.id;
        return Container(
          margin: const EdgeInsets.only(bottom: 9),
          padding: const EdgeInsets.all(10),
          decoration: ShapeDecoration(
            color: AppColors.surface,
            shape: Ios27Radii.shape(Ios27Radii.md),
          ),
          child: Row(
            children: [
              Pressable(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => MangaDetailPage(
                      brief: jmMangaBrief(
                        b.id,
                        b.name,
                        b.cover,
                        latest: b.category,
                      ),
                    ),
                  ),
                ),
                child: Cover(
                  url: b.cover,
                  title: b.name,
                  width: 54,
                  height: 72,
                  referer: _kJmReferer,
                  radius: Ios27Radii.inner(Ios27Radii.md, 10),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Text(
                  b.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                    height: 1.3,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              TextButton(
                onPressed: busy ? null : () => _remove(b),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.danger,
                  minimumSize: const Size(0, 30),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  busy ? '...' : (widget.tracking ? '取消追更' : '移除'),
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 收藏标签：查看 / 添加 / 移除。
class JmFavoriteTagsPage extends StatefulWidget {
  const JmFavoriteTagsPage({super.key});

  @override
  State<JmFavoriteTagsPage> createState() => _JmFavoriteTagsPageState();
}

class _JmFavoriteTagsPageState extends State<JmFavoriteTagsPage> {
  final TextEditingController _ctrl = TextEditingController();
  final List<String> _tags = <String>[];
  bool _loading = true;
  bool _busy = false;
  String _error = '';
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final gen = ++_gen;
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final tags = await JmApi.instance.favoriteTags();
      if (!mounted || gen != _gen) return;
      setState(() {
        _tags
          ..clear()
          ..addAll(tags);
        _loading = false;
      });
    } catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _loading = false;
        _error = _errText(e);
      });
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _add() async {
    if (_busy) return;
    final raw = _ctrl.text.trim();
    if (raw.isEmpty) {
      _toast('请输入要收藏的标签');
      return;
    }
    final tags = raw
        .split(_kJmTagSepRe)
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (tags.isEmpty) return;
    setState(() => _busy = true);
    try {
      await JmApi.instance.updateFavoriteTags(tags, 'add');
      if (!mounted) return;
      _ctrl.clear();
      _toast('已添加收藏标签');
      await _load();
    } catch (e) {
      if (mounted) _toast('添加失败：${_errText(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(String tag) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await JmApi.instance.updateFavoriteTags(<String>[tag], 'remove');
      if (!mounted) return;
      _toast('已移除「$tag」');
      await _load();
    } catch (e) {
      if (mounted) _toast('移除失败：${_errText(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 110.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
            child: Row(
              children: [
                const NavBack(),
                Expanded(child: Text('收藏标签', style: T.title)),
                Pressable(
                  onTap: _loading ? null : _load,
                  child: const Padding(
                    padding: EdgeInsets.all(6),
                    child: Icon(IosIcons.refresh_rounded, size: 20),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _ctrl,
                    style: T.body,
                    decoration: InputDecoration(
                      hintText: '输入标签，多个用逗号分隔',
                      isDense: true,
                      filled: true,
                      fillColor: AppColors.surface,
                      border: ShapedInputBorder(
                        shape: Ios27Radii.shape(Ios27Radii.md),
                        borderSide: BorderSide.none,
                      ),
                    ),
                    onSubmitted: (_) => _busy ? null : _add(),
                  ),
                ),
                const SizedBox(width: 8),
                PrimaryButton(
                  label: _busy ? '…' : '添加',
                  onTap: _busy ? null : _add,
                ),
              ],
            ),
          ),
        ],
      ),
      content: _body(topInset),
    );
  }

  Widget _body(double topInset) {
    if (_loading) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: const Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_error.isNotEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: EmptyHint(
          icon: IosIcons.error_outline_rounded,
          title: '加载失败',
          hint: _error,
          action: Pressable(
            onTap: _load,
            child: Text(
              '重试',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppColors.accent,
              ),
            ),
          ),
        ),
      );
    }
    if (_tags.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: const EmptyHint(
          icon: IosIcons.label_outline_rounded,
          title: '还没有收藏标签',
          hint: '在上方输入标签并点「添加」',
        ),
      );
    }
    return ListView(
      padding: EdgeInsets.fromLTRB(16, topInset + 4, 16, 28),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final t in _tags)
              InputChip(
                label: Text(t),
                onDeleted: _busy ? null : () => _remove(t),
                deleteIcon: const Icon(IosIcons.close_rounded, size: 15),
                backgroundColor: AppColors.surface,
                side: BorderSide(color: AppColors.line),
              ),
          ],
        ),
      ],
    );
  }
}

/// 详情页收藏后选择收藏夹：返回是否移动成功。
Future<bool> showJmFolderPicker(BuildContext context, String albumId) async {
  try {
    final page = await JmApi.instance.favoriteFolder(page: 1, folderId: '0');
    if (!context.mounted) return false;
    final folders = page.folders.where((f) => f.id != '0').toList();
    if (folders.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('还没有自定义收藏夹，可在「我的收藏 → 管理收藏夹」新建')),
      );
      return false;
    }
    final picked = await showSheet<JmFavoriteFolder>(
      context,
      Builder(
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
                child: Text('移动到收藏夹', style: T.section),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final f in folders)
                      ListTile(
                        dense: true,
                        leading: const Icon(IosIcons.folder_outlined, size: 20),
                        title: Text(f.name),
                        onTap: () => Navigator.of(ctx).pop(f),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !context.mounted) return false;
    await JmApi.instance.moveFavoriteAlbum(albumId, picked.id);
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已移动到「${picked.name}」')));
    }
    return true;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('移动失败：${_errText(e)}')));
    }
    return false;
  }
}
