/// 我的求书：登录后查看自己发过的求书帖。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/renren_request.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'request_square_page.dart';
import 'widgets.dart';

class MyRequestsPage extends StatefulWidget {
  const MyRequestsPage({super.key});

  @override
  State<MyRequestsPage> createState() => _MyRequestsPageState();
}

class _MyRequestsPageState extends State<MyRequestsPage> {
  final List<RequestPost> _items = <RequestPost>[];
  bool _loading = true;
  String? _error;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final gen = ++_gen;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final p = await RenrenRequestApi.instance.mine();
      if (!mounted || gen != _gen) return;
      setState(() {
        _items
          ..clear()
          ..addAll(p.list);
        _loading = false;
      });
    } catch (e) {
      if (!mounted || gen != _gen) return;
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
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 20, 4),
        child: Row(
          children: [
            const NavBack(),
            const SizedBox(width: 4),
            Text('我的求书', style: T.title),
          ],
        ),
      ),
      content: _body(topInset),
    );
  }

  Widget _body(double topInset) {
    if (_loading) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    if (_error != null) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: Center(child: Text(_error!, style: T.caption)),
      );
    }
    if (_items.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: const EmptyHint(
          icon: IosIcons.travel_explore_rounded,
          title: '还没有发过求书帖',
          hint: '在书荒互助里点「求书」，书友会来楼下回帖。',
        ),
      );
    }
    return ListView.separated(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: topInset + 8,
        bottom: PageChrome.bottomInsetOf(context),
      ),
      itemCount: _items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, i) {
        final p = _items[i];
        return Pressable(
          onTap: () async {
            await Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => RequestDetailPage(post: p),
              ),
            );
            if (mounted) unawaited(_load());
          },
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: ShapeDecoration(
              color: AppColors.surface,
              shape: Ios27Radii.shape(Ios27Radii.md),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '求《${p.bookName}》',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: T.body.copyWith(
                          color: AppColors.ink,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      p.statusLabel,
                      style: T.caption.copyWith(
                        color: p.solved ? AppColors.accent : AppColors.inkSoft,
                      ),
                    ),
                  ],
                ),
                if (p.content.trim().isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    p.content.trim(),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: T.caption,
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  '${p.addtime} · ${p.likes} 赞 · ${p.replies.length} 条回复',
                  style: T.caption,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
