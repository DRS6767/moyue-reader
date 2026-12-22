/// 番茄 / 七猫 原生书评页：拉真实接口，转成 UnifiedReviewFeed 交给 NativeReviewPage 渲染。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../data/fanqie_review_list.dart';
import '../data/qimao_review.dart';
import '../data/review_mappers.dart';
import '../data/review_models.dart';
import 'native_review_page.dart';

class PlatformReviewPage extends StatefulWidget {
  const PlatformReviewPage({
    super.key,
    required this.bookTitle,
    required this.platform,
    required this.bookId,
    this.fallbackScore = 0,
  });

  final String bookTitle;
  final ReviewPlatform platform;
  final String bookId;

  /// 接口没给均分时用详情页已有评分兜底（10 分制）。
  final double fallbackScore;

  @override
  State<PlatformReviewPage> createState() => _PlatformReviewPageState();
}

class _PlatformReviewPageState extends State<PlatformReviewPage> {
  UnifiedReviewFeed? _feed;
  bool _loading = true;
  String? _error;
  int _page = 0;
  bool _hasMore = false;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load(reset: true));
  }

  Future<bool> _load({bool reset = false}) async {
    final gen = ++_gen;
    if (reset) {
      _page = 0;
      _hasMore = false;
      _feed = null;
      _error = null;
      _loading = true;
      if (mounted) setState(() {});
    }
    final next = _page + 1;
    try {
      final old = reset
          ? const <UnifiedReview>[]
          : (_feed?.reviews ?? const <UnifiedReview>[]);
      UnifiedReviewFeed feed;
      if (widget.platform == ReviewPlatform.fanqie) {
        final id = int.tryParse(widget.bookId) ?? 0;
        final res = await FanqieReviewListApi().list(
          id,
          next,
          sort: FqReviewSort.hot,
        );
        feed = unifiedFromFanqie(
          res,
          bookTitle: widget.bookTitle,
          old: old,
        );
      } else {
        final res = await QimaoReviewApi.instance.fetch(
          widget.bookId,
          page: next,
        );
        feed = unifiedFromQimao(
          res,
          bookTitle: widget.bookTitle,
          old: old,
        );
      }
      if (!feed.hasScore && widget.fallbackScore > 0) {
        feed = feed.copyWith(score: widget.fallbackScore);
      }
      if (!mounted || gen != _gen) return true;
      setState(() {
        _feed = feed;
        _page = next;
        _hasMore = feed.hasMore;
        _loading = false;
        _error = null;
      });
      return true;
    } catch (e) {
      if (!mounted || gen != _gen) return true;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return NativeReviewPage(
      bookTitle: widget.bookTitle,
      feed: _feed,
      loading: _loading && _feed == null,
      error: _error,
      onRetry: () => unawaited(_load(reset: true)),
      onLoadMore: _hasMore
          ? () async {
              if (_loading) return;
              setState(() => _loading = true);
              final ok = await _load();
              if (!ok) throw StateError('加载失败');
            }
          : null,
    );
  }
}
