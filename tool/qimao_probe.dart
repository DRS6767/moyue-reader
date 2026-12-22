import 'package:moyue_reader/data/qimao_client.dart';

Future<void> main() async {
  final client = QimaoClient();
  final repo = QimaoRepository(client);
  final books = await repo.search('十日终焉');
  print('search ${books.length}');
  for (final b in books.take(3)) {
    print('${b.name} | ${b.author} | ${b.rating} | ${b.wordCount} | ${b.bookUrl} | tags=${b.tags}');
  }
  if (books.isEmpty) return;
  final b = books.first;
  final info = await repo.bookInfo(b);
  print('detail ${info.name} | ${info.status} | ${info.updateTime} | ${info.lastChapter} | tags=${info.tags} | rating=${info.rating} | words=${info.wordCount}');
  final toc = await repo.toc(info);
  print('toc ${toc.length} first=${toc.first.name} ${toc.first.url}');
  if (toc.isEmpty) return;
  final lines = await repo.content(toc.first);
  print('content lines=${lines.length}');
  print(lines.take(5).join('\n'));
}
