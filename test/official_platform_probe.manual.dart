import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/fanqie_client.dart';
import 'package:moyue_reader/data/qimao_client.dart';

void main() {
  test('probe platforms', () async {
    try {
      final f = await FanqieRepository(FanqieClient()).search('诡秘之主').timeout(const Duration(seconds: 15));
      // ignore: avoid_print
      print('FQ n=${f.length} first=${f.isEmpty ? '' : f.first.name + '|' + f.first.author + '|' + f.first.rating + '|' + f.first.bookUrl}');
    } catch (e) {
      // ignore: avoid_print
      print('FQ err $e');
    }
    try {
      final q = await QimaoRepository(QimaoClient()).search('诡秘之主').timeout(const Duration(seconds: 15));
      // ignore: avoid_print
      print('QM n=${q.length} first=${q.isEmpty ? '' : q.first.name + '|' + q.first.author + '|' + q.first.rating + '|' + q.first.bookUrl}');
    } catch (e) {
      // ignore: avoid_print
      print('QM err $e');
    }
  }, timeout: const Timeout(Duration(seconds: 45)));
}
