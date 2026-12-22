/// 测试用假图源：搜索停在闸门上，由测试决定每个源什么时候回来。
///
/// 性能卡 A1 的三组测试（仓库层、漫画书城页、综合找书页）共用。
library;

import 'dart:async';

import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/manga_source.dart';

MangaBrief mangaBriefOf(String source, String id, String title) => MangaBrief(
  id: id,
  title: title,
  cover: '',
  sourceId: source,
  url: 'https://example.com/$source/$id',
);

class GateSource extends MangaSource {
  GateSource(this.id, {this.hits = const []});

  @override
  final String id;
  final List<MangaBrief> hits;
  final gate = Completer<void>();

  @override
  String get name => '源$id';

  @override
  String get baseUrl => 'https://example.com';

  @override
  Future<List<MangaBrief>> search(String keyword) async {
    await gate.future;
    return hits;
  }

  /// 详情页会来要详情；给一个明确的失败，页面走自己的错误态。
  @override
  Future<MangaDetail> detail(MangaBrief brief) async =>
      throw const MangaException(MangaErrorKind.notFound, '测试源没有详情');

  @override
  Future<List<MangaPage>> pages(MangaDetail detail, MangaChapter chapter) =>
      throw UnimplementedError();
}
