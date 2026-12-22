/// 搜索匹配范围：只对人人书库生效。
///
/// 人人书库 /v1/search 原生支持 type=all/title/author：搜书名时只按标题
/// 匹配、搜作者时只按作者名匹配，比全局模糊搜更准。其它书源忽略此筛选。
library;

import 'package:flutter/foundation.dart';

enum SearchFilter { all, title, author }

const Map<SearchFilter, String> kSearchFilterLabels = <SearchFilter, String>{
  SearchFilter.all: '全部',
  SearchFilter.title: '书名',
  SearchFilter.author: '作者',
};

/// 全局筛选状态。搜索页切换后立刻对已有结果重搜。
final ValueNotifier<SearchFilter> renrenSearchFilter =
    ValueNotifier<SearchFilter>(SearchFilter.all);

/// 转成人人书库接口的 type 参数。
String renrenSearchType(SearchFilter f) => switch (f) {
  SearchFilter.title => 'title',
  SearchFilter.author => 'author',
  _ => 'all',
};
