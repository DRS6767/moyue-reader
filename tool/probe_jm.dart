import 'package:moyue_reader/data/jm_api.dart';

Future<void> main() async {
  final api = JmApi.instance;
  await api.ensureSetting();
  print('base=${api.base} imgHost=${api.imgHost}');
  final list = await api.search('海贼王');
  print('search=${list.length} first=${list.first.name} id=${list.first.id}');
  final al = await api.album(list.first.id);
  print('album=${al.name} series=${al.series.length} photos=${al.totalPhotos} tags=${al.tags.take(3).toList()}');
  final chId = al.series.isNotEmpty ? al.series.first.id : al.id;
  final ch = await api.chapter(chId);
  final sc = await api.scrambleId(chId);
  print('chapter=${ch.id} images=${ch.images.length} first=${ch.images.first} scramble=$sc num=${jmScrambleNum(sc, int.parse(chId), ch.images.first)}');
  print('cover=${api.albumCover(list.first.id)}');
  final ps = await api.promote();
  print('promote=${ps.length} titles=${ps.map((e) => e.title).take(4).toList()} firstItems=${ps.isEmpty ? 0 : ps.first.items.length}');
  final lat = await api.latest();
  print('latest=${lat.length} first=${lat.isEmpty ? '' : lat.first.name}');
  final hot = await api.categoriesFilter(order: 'mv_w');
  print('hot=${hot.items.length} total=${hot.total} first=${hot.items.isEmpty ? '' : hot.items.first.name}');
  final cats = await api.categories();
  print('cats=${cats.length} names=${cats.take(4).map((e) => e.name).toList()}');
}
