import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/dejian_client.dart';
import 'package:moyue_reader/data/official_book.dart';
import 'package:moyue_reader/data/models.dart';

void main() {
  test('dejian finalize', () async {
    final list = await DejianClient().search('剑来');
    for (final b in list) {
      // ignore: avoid_print
      print('CAND ${b.name}|${b.author}|${b.rating}');
    }
    final target = list.last;
    final m = await OfficialBookService.instance.lookup(
      Book(name: target.name, author: target.author, bookUrl: 'https://example.com/1', sourceUrl: 'https://example.com', sourceName: 'x'),
    );
    // ignore: avoid_print
    print('LOOKUP ${m?.platform} ${m?.book.name} rating=${m?.book.rating} score=${m?.reviewScore} reviews=${m?.reviews.length}');
  }, timeout: const Timeout(Duration(seconds: 50)));
}
