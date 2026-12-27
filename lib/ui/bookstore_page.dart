/// 统一书城：把原先分散在探索页的「番茄书城」「七猫书城」收拢成一个入口，
/// 在页内切换书源（番茄 / 七猫 / 人人），每个源展示自己的榜单、分类与站内搜索。
///
/// 书城内**不聚合**：切到番茄就只显示番茄的内容与搜索结果，七猫、人人同理。
/// 外层「找书」Tab（[SearchPage]）保持原来的多源聚合搜索不变。
library;

import 'package:flutter/material.dart';

import '../core/layout.dart';
import '../core/theme.dart';
import 'fanqie_store_page.dart';
import 'ios27/components.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'qimao_store_page.dart';
import 'renren_store_page.dart';

class BookstorePage extends StatefulWidget {
  const BookstorePage({super.key, this.initialSource = 0});

  /// 初始书源：0 番茄 / 1 七猫 / 2 人人。
  final int initialSource;

  @override
  State<BookstorePage> createState() => _BookstorePageState();
}

class _BookstorePageState extends State<BookstorePage> {
  late int _source;
  final Set<int> _visited = <int>{};

  static const List<String> _labels = <String>['番茄', '七猫', '人人'];

  @override
  void initState() {
    super.initState();
    _source = widget.initialSource.clamp(0, _labels.length - 1);
    _visited.add(_source);
  }

  void _selectSource(int index) {
    if (index == _source) return;
    setState(() {
      _source = index;
      _visited.add(index);
    });
  }

  Widget _sourceChild(int index) {
    if (!_visited.contains(index)) return const SizedBox.shrink();
    switch (index) {
      case 0:
        return const FanqieStorePage(key: ValueKey<String>('store:fanqie'), embedded: true);
      case 1:
        return const QimaoStorePage(key: ValueKey<String>('store:qimao'), embedded: true);
      default:
        return const RenrenStorePage(key: ValueKey<String>('store:renren'), embedded: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final side = tabletSideInset(context);
    const headerHeight = 52.0 + 8 + 38 + 10;
    final topInset = PageChrome.topInsetOf(context, headerHeight);

    return PageChrome(
      headerHeight: headerHeight,
      background: AppColors.bg,
      contentMaxWidth: Layout.contentMaxWidthForSize(
        MediaQuery.sizeOf(context),
        dense: true,
      ),
      header: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SizedBox(
            height: 52,
            child: Row(
              children: <Widget>[
                const NavBack(),
                const SizedBox(width: 4),
                Expanded(child: Text('书城', style: T.title)),
                Padding(
                  padding: EdgeInsets.only(right: 16 + side),
                  child: Text('单源 · 不聚合', style: T.caption),
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(16 + side, 0, 16 + side, 10),
            child: IosSegmented<int>(
              values: const <int>[0, 1, 2],
              groupValue: _source,
              label: (i) => _labels[i],
              onChanged: _selectSource,
            ),
          ),
        ],
      ),
      content: Padding(
        padding: EdgeInsets.only(top: topInset),
        child: Column(
          children: <Widget>[
            Padding(
              padding: EdgeInsets.fromLTRB(16 + side, 6, 16 + side, 2),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '当前只搜索「${_labels[_source]}」自己的内容；多源聚合搜索请用「找书」。',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption.copyWith(fontSize: 11.5),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: IndexedStack(
                index: _source,
                children: <Widget>[
                  for (var i = 0; i < _labels.length; i++) _sourceChild(i),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}