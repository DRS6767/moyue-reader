import 'dart:io';
import 'package:moyue_reader/data/qimao_client.dart';
Future<void> main() async {
  final c = QimaoClient();
  try {
    final d = await c.search('十日终焉');
    print('url=' + c.lastUrl);
    print('status=' + c.lastStatus.toString());
    print('keys=' + d.keys.join(','));
  } catch (e) { print('err=' + e.toString()); print('url=' + c.lastUrl); }
}
