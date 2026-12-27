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

  /// 七猫：首屏优先全量书评池（v2 first，量大且带 5 条热门/标签/评分），
  /// 接口失败时退回讨论池（v1 book-discussion）；后续翻页沿用同一池子。
  bool _qmUseV2 = false;

  /// 番茄接口客户端复用，避免每次翻页新建连接池；页面销毁时释放。
  final FanqieReviewListApi _fqApi = FanqieReviewListApi();

  @override
  void initState() {
    super.initState();
    unawaited(_load(reset: true));
  }

  @override
  void dispose() {
    _fqApi.close();
    super.dispose();
  }

  Future<bool> _load({bool reset = false}) async {
    final gen = ++_gen;
    // 重置时 _feed 会被置空，先留住上一页均分/人数，供翻页继续传递。
    final previous = _feed;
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
          : (previous?.reviews ?? const <UnifiedReview>[]);
      UnifiedReviewFeed feed;
      if (widget.platform == ReviewPlatform.fanqie) {
        final id = int.tryParse(widget.bookId) ?? 0;
        // 首屏并发拉「评论第 1 页 + 评分概览」；评分概览失败时静默降级，
        // 评论列表本身的成败仍走下面的错误态。
        final listFuture = _fqApi.list(
          id,
          next,
          sort: FqReviewSort.hot,
        );
        final scoreFuture = reset
            ? _fqApi
                .getScoreSummary(id)
                .catchError((_) => const FqScoreSummary())
            : Future<FqScoreSummary>.value(const FqScoreSummary());
        final res = await listFuture;
        final summary = await scoreFuture;
        feed = unifiedFromFanqie(
          res,
          bookTitle: widget.bookTitle,
          old: old,
          // 只有首屏带评分概览；翻页沿用已展示的均分/人数，避免被清零。
          score: reset
              ? (summary.hasScore ? summary.averageScore : null)
              : previous?.score,
          scoreCount: reset
              ? (summary.scoreCount > 0 ? summary.scoreCount : null)
              : previous?.scoreCount,
        );
      } else {
        QmReviewPage res;
        if (reset) {
          try {
            res = await QimaoReviewApi.instance.first(widget.bookId);
            _qmUseV2 = true;
          } catch (_) {
            _qmUseV2 = false;
            res = await QimaoReviewApi.instance.fetch(widget.bookId, page: 1);
          }
        } else if (_qmUseV2) {
          res = await QimaoReviewApi.instance.list(widget.bookId, next);
        } else {
          res = await QimaoReviewApi.instance.fetch(
            widget.bookId,
            page: next,
          );
        }
        feed = unifiedFromQimao(
          res,
          bookTitle: widget.bookTitle,
          old: old,
          previous: reset ? null : previous,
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
