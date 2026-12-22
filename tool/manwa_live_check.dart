import 'dart:async';
import 'dart:io';

import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/sources/manwa_comic_source.dart';

Future<void> main() async {
  final src = ManwaComicSource();
  try {
    print('ID=${src.id} NAME=${src.name} BASE=${src.baseUrl}');
    final sw = Stopwatch()..start();
    final list = await src.search('起开,这个魔法少女我来当');
    print('SEARCH count=${list.length} ms=${sw.elapsedMilliseconds}');
    for (final b in list) {
      print('  - ${b.title} | ${b.url} | ${b.cover} | ${b.latest}');
    }
    if (list.isEmpty) return;
    MangaBrief? hit;
    for (final b in list) {
      if (b.title.contains('魔法少女我来当')) {
        hit = b;
        break;
      }
    }
    hit ??= list.first;
    print('PICK ${hit.title}');
    final d = await src.detail(hit);
    print('DETAIL author=${d.author} status=${d.status} intro=${d.intro} chapters=${d.chapters.length} last=${d.lastChapter}');
    for (var i = 0; i < d.chapters.length && i < 3; i++) {
      final c = d.chapters[i];
      print('  CH $i: ${c.name} | ${c.url}');
    }
    final first = d.chapters.first;
    final pages = await src.pages(d, first);
    print('PAGES first=${first.name} count=${pages.length}');
    for (var i = 0; i < pages.length && i < 3; i++) {
      print('  IMG ${pages[i].url}');
    }
    if (pages.isEmpty) return;
    final h = src.imageHeaders(pages.first.url, chapterUrl: '');
    print('IMG_HEADERS=$h');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(Uri.parse(pages.first.url));
      h.forEach((k, v) => req.headers.set(k, v));
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final bytes = await resp.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
      print('IMG_FETCH status=${resp.statusCode} ct=${resp.headers.contentType} bytes=${bytes.length}');
    } catch (e) {
      print('IMG_FETCH_ERR $e');
    } finally {
      client.close(force: true);
    }
  } catch (e, st) {
    print('LIVE_ERR $e');
    print(st);
  }
}
