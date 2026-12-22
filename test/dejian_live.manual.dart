import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/dejian_client.dart';

void main() {
  test('dejian live', () async {
    final c = DejianClient();
    final list = await c.search('剑来');
    // ignore: avoid_print
    print('SEARCH n=${list.length} first=${list.isEmpty ? '' : list.first.name + '|' + list.first.author + '|' + list.first.rating}');
    final d = await c.detail('13256174');
    // ignore: avoid_print
    print('DETAIL ${d.name} ${d.author} ${d.attribute} vote=${d.voteNum} mark=${d.scoreMark} comments=${d.comments.length} first=${d.comments.isEmpty ? '' : d.comments.first.nick + ':' + d.comments.first.content.substring(0, d.comments.first.content.length > 20 ? 20 : d.comments.first.content.length)}');
  }, timeout: const Timeout(Duration(seconds: 40)));
}
