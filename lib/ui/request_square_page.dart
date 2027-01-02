/// 书荒互助：读者发帖求书，书友在楼下回帖。
///
/// 数据来自人人书库公开的 /v1/request/{list,detail}，不用登录。
/// 列表只带站方的一句话 reply，回帖数组 replies 只有详情接口才有，
/// 所以列表卡点进去要再拉一次 detail。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/renren_request.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'renren_account_page.dart';
import 'request_compose_page.dart';
import 'my_requests_page.dart';
import 'review_images.dart';
import 'widgets.dart';

class RequestSquarePage extends StatefulWidget {
  const RequestSquarePage({super.key});

  @override
  State<RequestSquarePage> createState() => _RequestSquarePageState();
}

class _RequestSquarePageState extends State<RequestSquarePage> {
  static const _tabs = <String, String>{
    'new': '最新',
    'hot': '热门',
    'all': '全部',
  };

  String _tab = 'new';
  final _scroll = ScrollController();
  final _items = <RequestPost>[];
  int _total = 0;
  int _page = 1;
  bool _loading = false;
  bool _more = true;
  String? _error;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    unawaited(_first());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 260) {
      unawaited(_load());
    }
  }

  void _switchTab(String key) {
    if (_tab == key) return;
    setState(() {
      _tab = key;
      _items.clear();
      _total = 0;
      _page = 1;
      _more = true;
      _loading = false;
      _error = null;
    });
    unawaited(_load(first: true));
  }

  Future<void> _first() async {
    setState(() {
      _items.clear();
      _total = 0;
      _page = 1;
      _more = true;
      _loading = false;
      _error = null;
    });
    await _load(first: true);
  }

  void _retryMore() {
    if (_loading) return;
    setState(() {
      _more = true;
      _error = null;
    });
    unawaited(_load());
  }

  Future<void> _load({bool first = false}) async {
    if (_loading) return;
    if (!first && !_more) return;
    setState(() => _loading = true);
    final gen = ++_gen;
    final tab = _tab;
    try {
      final p = await RenrenRequestApi.instance.list(tab: tab, page: _page);
      if (!mounted || gen != _gen || tab != _tab) return;
      setState(() {
        _items.addAll(p.list);
        _total = p.total;
        _page += 1;
        _more = p.list.isNotEmpty && _items.length < p.total;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || gen != _gen || tab != _tab) return;
      setState(() {
        _loading = false;
        _more = false;
        _error = e.toString().replaceFirst('RenrenException: ', '');
      });
    }
  }

  Future<void> _compose() async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => const RequestComposePage()),
    );
    if (ok != true || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('求书帖已发布'), behavior: SnackBarBehavior.floating),
      );
    if (_tab == 'new') {
      await _first();
    } else {
      _switchTab('new');
    }
  }


  void _open(RequestPost p) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => RequestDetailPage(post: p)),
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 94.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Column(
        mainAxisSize: MainAxisSize.min,
        children: [_navBar(context), _tabBar()],
      ),
      content: _body(topInset),
    );
  }

  Widget _navBar(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 20, 4),
      child: Row(
        children: [
          const NavBack(),
          const SizedBox(width: 4),
          Text('书荒互助', style: T.title),
          const Spacer(),
          Pressable(
            scale: 0.95,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const MyRequestsPage()),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Text('我的', style: T.caption.copyWith(color: AppColors.inkSoft)),
            ),
          ),
          const SizedBox(width: 4),
          Pressable(
            scale: 0.95,
            onTap: () => unawaited(_compose()),
            child: Row(
              children: [
                Icon(IosIcons.add_rounded, size: 16, color: AppColors.accent),
                const SizedBox(width: 2),
                Text(
                  '求书',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.accent),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tabBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
      child: Row(
        children: [
          for (final e in _tabs.entries) ...[
            Pressable(
              scale: 0.96,
              onTap: () => _switchTab(e.key),
              child: Container(
                margin: const EdgeInsets.only(right: 8),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                decoration: ShapeDecoration(
                  color: _tab == e.key
                      ? AppColors.accentSoft
                      : AppColors.surfaceAlt,
                  shape: Ios27Radii.shape(Ios27Radii.pill),
                ),
                child: Text(
                  e.value,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: _tab == e.key ? AppColors.accent : AppColors.inkSoft,
                  ),
                ),
              ),
            ),
          ],
          const Spacer(),
          if (_total > 0) Text('$_total 条', style: T.caption),
        ],
      ),
    );
  }

  Widget _body(double topInset) {
    if (_items.isEmpty) {
      if (_loading) {
        return RefreshIndicator(
          onRefresh: _first,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              SizedBox(height: topInset + 160),
              const Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ],
          ),
        );
      }
      return RefreshIndicator(
        onRefresh: _first,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(height: topInset + 110),
            EmptyHint(
              icon: _error != null
                  ? IosIcons.wifi_off_rounded
                  : IosIcons.travel_explore_rounded,
              title: _error != null ? '没拿到书荒互助' : '暂时没人求书',
              hint: _error ?? '过会儿再刷新，或者去探索页翻翻',
              action: GhostButton(
                label: '重试',
                dense: true,
                onTap: () => unawaited(_first()),
              ),
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _first,
      child: ListView.separated(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(16, topInset + 4, 16, 24),
        itemCount: _items.length + 1,
        separatorBuilder: (_, _) => const SizedBox(height: 10),
        itemBuilder: (context, i) {
          if (i == _items.length) return _footer();
          final p = _items[i];
          return _PostCard(post: p, onTap: () => _open(p));
        },
      ),
    );
  }

  Widget _footer() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: Pressable(
            scale: 0.96,
            onTap: _retryMore,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Text('${_error!} · 点此重试', style: T.caption),
            ),
          ),
        ),
      );
    }
    if (_more) return const SizedBox(height: 18);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Center(child: Text('一共 $_total 条求书', style: T.caption)),
    );
  }
}

class RequestDetailPage extends StatefulWidget {
  const RequestDetailPage({super.key, required this.post});

  final RequestPost post;

  @override
  State<RequestDetailPage> createState() => _RequestDetailPageState();
}

class _RequestDetailPageState extends State<RequestDetailPage> {
  final TextEditingController _ctrl = TextEditingController();
  bool _sending = false;
  bool _liking = false;
  RequestPost? _post;
  bool _loading = true;
  String? _error;
  int _loadGen = 0;

  @override
  void initState() {
    super.initState();
    _post = widget.post;
    unawaited(_load());
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
      );
  }

  Future<void> _toggleLike() async {
    if (_liking) return;
    final p = _post ?? widget.post;
    final want = !p.liked;
    setState(() => _liking = true);
    try {
      final ok = await ensureRenrenLogin(context, hint: '登录后才能点赞和回帖');
      if (!ok || !mounted) {
        if (mounted && !ok) setState(() => _liking = false);
        return;
      }
      // 点赞提交期间作废在途详情刷新，避免刷新晚回来把点赞态改回旧值。
      ++_loadGen;
      await RenrenRequestApi.instance.like(p.id);
      if (!mounted) return;
      setState(() {
        _liking = false;
        // 用当前 _post 合并，不能拿请求开始前捕获的旧 post 整体覆盖，
        // 否则等待网络期间刷新出来的回复列表会被丢掉。
        final cur = _post ?? p;
        _post = cur.copyWith(
          liked: want,
          likes: (cur.likes + (want ? 1 : -1)).clamp(0, 1 << 30),
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _liking = false);
      _toast(e.toString().replaceFirst('RenrenException: ', ''));
    }
  }

  Future<void> _sendReply() async {
    final text = _ctrl.text.trim();
    if (text.isEmpty || _sending) return;
    final p = _post ?? widget.post;
    setState(() => _sending = true);
    try {
      final ok = await ensureRenrenLogin(context, hint: '登录后才能回帖');
      if (!ok || !mounted) {
        if (mounted && !ok) setState(() => _sending = false);
        return;
      }
      await RenrenRequestApi.instance.reply(p.id, text);
      if (!mounted) return;
      _ctrl.clear();
      setState(() => _sending = false);
      FocusScope.of(context).unfocus();
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      _toast(e.toString().replaceFirst('RenrenException: ', ''));
    }
  }


  Future<void> _load() async {
    final gen = ++_loadGen;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final p = await RenrenRequestApi.instance.detail(widget.post.id);
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _post = p ?? _post;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('RenrenException: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    final p = _post ?? widget.post;
    final replies = p.replies;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: PageChrome(
        headerHeight: headH,
        background: AppColors.bg,
        header: _navBar(context),
        content: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(16, topInset + 4, 16, 28),
            children: [
              _PostCard(post: p, onTap: null, onLike: () => unawaited(_toggleLike())),
              const SizedBox(height: 14),
              Row(
                children: [
                  Text('回复', style: T.section),
                  const SizedBox(width: 8),
                  Text(
                    replies.isEmpty ? '还没有人回' : '${replies.length} 条',
                    style: T.caption,
                  ),
                  const Spacer(),
                  if (_loading)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text(_error!, style: T.caption),
                ),
              if (replies.isEmpty && !_loading && _error == null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 22),
                  child: Center(
                    child: Text('还没有人回复，来坐第一个沙发', style: T.caption),
                  ),
                ),
              for (var i = 0; i < replies.length; i++)
                _ReplyRow(index: i + 1, reply: replies[i]),
            ],
          ),
        ),
      ),
      bottomNavigationBar: _replyBar(),
    );
  }

  Widget _replyBar() {
    return Padding(
      padding: EdgeInsets.fromLTRB(12, 8, 12, 8 + MediaQuery.viewInsetsOf(context).bottom),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _ctrl,
              minLines: 1,
              maxLines: 3,
              maxLength: 300,
              style: T.body,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => unawaited(_sendReply()),
              decoration: InputDecoration(
                hintText: '回帖帮楼主找书…',
                counterText: '',
                isDense: true,
                filled: true,
                fillColor: AppColors.surface,
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                border: ShapedInputBorder(
                  shape: Ios27Radii.shape(Ios27Radii.pill),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Pressable(
            onTap: _sending ? null : () => unawaited(_sendReply()),
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: _sending ? AppColors.surfaceAlt : AppColors.accent,
                shape: Ios27Radii.shape(Ios27Radii.pill),
              ),
              child: Text(
                _sending ? '发送中' : '发送',
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white),
              ),
            ),
          ),
        ],
      ),
    );
  }


  Widget _navBar(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 20, 4),
      child: Row(
        children: [
          const NavBack(),
          const SizedBox(width: 4),
          Text('求书详情', style: T.title),
        ],
      ),
    );
  }
}

class _PostCard extends StatelessWidget {
  const _PostCard({required this.post, required this.onTap, this.onLike});

  final VoidCallback? onLike;

  final RequestPost post;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final who = post.nickname.trim().isEmpty ? '书友' : post.nickname;
    final body = Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _Avatar(url: post.avatar, name: who, size: 30),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  who,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
              ),
              if (post.isVip) ...[
                const SizedBox(width: 4),
                const _VipBadge(),
              ],
              const Spacer(),
              Text(post.addtime, style: T.caption),
            ],
          ),
          const SizedBox(height: 9),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  post.author.isEmpty
                      ? '求《${post.bookName}》'
                      : '求《${post.bookName}》 · ${post.author}',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                    color: AppColors.ink,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _StatusChip(post: post),
            ],
          ),
          if (post.content.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              post.content.trim(),
              maxLines: 6,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                height: 1.55,
                color: AppColors.inkSoft,
              ),
            ),
          ],
          if (post.images.isNotEmpty) ...[
            const SizedBox(height: 8),
            SizedBox(
              height: 86,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: post.images.length > 6 ? 6 : post.images.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (_, i) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => openReviewImageViewer(
                    context,
                    urls: post.images,
                    initialIndex: i,
                    referer: 'https://www.renrenshuku.com/',
                  ),
                  child: Cover(
                    url: post.images[i],
                    title: post.bookName,
                    width: 86,
                    height: 86,
                    radius: Ios27Radii.inner(Ios27Radii.md, 14),
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 9),
          Row(
            children: [
              Pressable(
                scale: 0.94,
                onTap: onLike,
                child: Row(
                  children: [
                    Icon(
                      post.liked
                          ? IosIcons.favorite_rounded
                          : IosIcons.favorite_border_rounded,
                      size: 13,
                      color: post.liked ? AppColors.danger : AppColors.inkFaint,
                    ),
                    const SizedBox(width: 4),
                    Text('${post.likes}', style: T.caption),
                  ],
                ),
              ),
              if (post.replies.isNotEmpty) ...[
                const SizedBox(width: 12),
                Icon(
                  IosIcons.chevron_right_rounded,
                  size: 12,
                  color: AppColors.inkFaint,
                ),
                const SizedBox(width: 2),
                Text('${post.replies.length} 条回复', style: T.caption),
              ],
            ],
          ),
          if (post.reply.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
              decoration: ShapeDecoration(
                color: AppColors.surfaceAlt,
                shape: Ios27Radii.shape(Ios27Radii.inner(Ios27Radii.md, 14)),
              ),
              child: Text(
                post.replyTime.isEmpty
                    ? '回复：${post.reply}'
                    : '回复：${post.reply} · ${post.replyTime}',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.45,
                  color: AppColors.inkSoft,
                ),
              ),
            ),
          ],
        ],
      ),
    );
    if (onTap == null) return body;
    return Pressable(scale: 0.99, onTap: onTap, child: body);
  }
}

class _ReplyRow extends StatelessWidget {
  const _ReplyRow({required this.index, required this.reply});

  final int index;
  final RequestReply reply;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final who = reply.nickname.trim().isEmpty ? '书友' : reply.nickname;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Avatar(url: reply.avatar, name: who, size: 26),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        who,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.ink,
                        ),
                      ),
                    ),
                    if (reply.isVip) ...[
                      const SizedBox(width: 4),
                      const _VipBadge(),
                    ],
                    const Spacer(),
                    Text(reply.addtime, style: T.caption),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  reply.content,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: AppColors.ink,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.url, required this.name, this.size = 30});

  final String url;
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    // 【批 81】_letter() 读 AppColors（动态色板），这里必须订阅主题信号。
    ThemeScope.watch(context);
    return ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: url.isEmpty
            ? _letter()
            : Cover(
                url: url,
                title: name,
                width: size,
                height: size,
                radius: size / 2,
              ),
      ),
    );
  }

  Widget _letter() {
    final ch = name.trim().isEmpty ? '?' : name.trim().characters.first;
    return Container(
      alignment: Alignment.center,
      color: AppColors.accentSoft,
      child: Text(
        ch,
        style: TextStyle(
          fontSize: size * 0.42,
          fontWeight: FontWeight.w700,
          color: AppColors.accent,
        ),
      ),
    );
  }
}

class _VipBadge extends StatelessWidget {
  const _VipBadge();

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: ShapeDecoration(
        color: AppColors.accentSoft,
        shape: Ios27Radii.shape(Ios27Radii.pill),
      ),
      child: Text(
        'VIP',
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w700,
          height: 1.3,
          color: AppColors.accent,
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.post});

  final RequestPost post;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final solved = post.solved;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: ShapeDecoration(
        color: solved ? AppColors.surfaceAlt : AppColors.accentSoft,
        shape: Ios27Radii.shape(Ios27Radii.pill),
      ),
      child: Text(
        post.statusLabel,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: solved ? AppColors.inkSoft : AppColors.accent,
        ),
      ),
    );
  }
}
