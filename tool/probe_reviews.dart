import 'package:moyue_reader/data/qimao_review.dart';
import 'package:moyue_reader/data/fanqie_review.dart';
Future<void> main() async {
  final q = await QimaoReviewApi.instance.fetch('219542');
  print('Q keys=${q.list.isNotEmpty ? q.list.first : null}');
  final q2 = await QimaoReviewApi.instance.list('219542', 1);
  for (var i=0;i<q2.list.length && i<2;i++) print('L ${q2.list[i].content}');
}
