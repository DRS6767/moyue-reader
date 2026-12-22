import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_repo.dart';

Book _b(String name, String url, String src) => Book(
      name: name,
      author: '某作者',
      bookUrl: 'https://example.com/${name.hashCode}',
      sourceUrl: url,
      sourceName: src,
    );

void main() {
  test('聚合小说搜索：关键词相关性优先于书源优先级（精确/前缀 > 番茄 > 七猫 > 人人）', () {
    final other = _b('十日终焉', 'https://other.example', '其它源');
    final renren = _b('十日终焉 完整版', SourceRepo.renrenSourceUrl, '人人书库');
    final qimao = _b('十日终焉（七猫）', SourceRepo.qimaoSourceUrl, '七猫免费小说');
    final fanqie = _b('十日终焉', SourceRepo.fanqieSourceUrl, '番茄免费小说');

    final sorted = SourceRepo.sortBySourcePriority<Book>(
      <Book>[other, renren, qimao, fanqie],
      keyword: '十日终焉',
      title: (b) => b.name,
      author: (b) => b.author,
      weight: SourceRepo.weightOfBook,
    );

    expect(
      sorted.map((b) => b.name).toList(),
      <String>['十日终焉', '十日终焉', '十日终焉（七猫）', '十日终焉 完整版'],
    );
  });

  test('同一优先级内仍按相关性排序，再保持到达顺序', () {
    Book o(String name, String id) => Book(
          name: name,
          author: '',
          bookUrl: 'https://example.com/$id',
          sourceUrl: 'https://other.example',
          sourceName: id,
        );
    final sorted = SourceRepo.sortBySourcePriority<Book>(
      <Book>[o('别的东西', 'a'), o('十日终焉', 'b'), o('别的东西', 'c')],
      keyword: '十日终焉',
      title: (b) => b.name,
      author: (b) => b.author,
      weight: SourceRepo.weightOfBook,
    );
    expect(sorted.map((b) => b.sourceName).toList(), <String>['b', 'a', 'c']);
  });
}
