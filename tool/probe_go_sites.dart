import 'package:moyue_reader/data/go_site_adapters.dart';
import 'package:moyue_reader/data/models.dart';

Future<void> main(List<String> args) async {
  final key = args.isEmpty ? '三体' : args.first;
  final sites = args.length > 1 ? args.sublist(1) : const [
    'sfacg', 'biquge5', 'biquge345', 'aatxt', 'linovel', 'ltxswu',
    'n23qb', 'n17k', 'kadokado', 'qqreader', 'qidian', 'ciyuanji',
    'faloo', 'ixdzs8', 'ruochu', 'wenku8', 'ciweimao', 'alicesw',
    'buguxs', 'alphapolis', 'n8novel', 'esjzone',
  ];
  for (final k in sites) {
    final src = BookSource(
      name: k,
      url: kGoSiteBases[k] ?? 'https://example.com',
      goSite: k,
    );
    try {
      final books = await GoSiteAdapters.search(src, key).timeout(
        const Duration(seconds: 20),
        onTimeout: () => throw TimeoutException('search timeout'),
      );
      print('$k\tsearch=${books.length}\t${books.take(2).map((b) => b.name).join(" | ")}');
      if (books.isNotEmpty) {
        final b = await GoSiteAdapters.detail(src, books.first).timeout(
          const Duration(seconds: 20),
          onTimeout: () => throw TimeoutException('detail timeout'),
        );
        final toc = await GoSiteAdapters.toc(src, b).timeout(
          const Duration(seconds: 20),
          onTimeout: () => throw TimeoutException('toc timeout'),
        );
        print('$k\tdetail=${b.name}\ttoc=${toc.length}\t${toc.take(1).map((c) => c.url).join('')}');
        if (toc.isNotEmpty) {
          final text = await GoSiteAdapters.content(src, toc.first).timeout(
            const Duration(seconds: 20),
            onTimeout: () => throw TimeoutException('content timeout'),
          );
          print('$k\tcontent=${text.length}\t${text.take(1).join('').substring(0, text.isEmpty ? 0 : text.first.length.clamp(0, 60))}');
        }
      }
    } catch (e, st) {
      print('$k\tERROR $e\n${st.toString().split('\n').take(6).join('\n')}');
    }
  }
}

class TimeoutException implements Exception {
  final String message;
  const TimeoutException(this.message);
  @override
  String toString() => message;
}
