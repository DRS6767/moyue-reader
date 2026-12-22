import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:moyue_reader/data/net.dart';
import 'package:moyue_reader/manga/manga_source.dart';

Future<void> show(String tag, Future<FetchResult> Function() f) async {
  try {
    final r = await f();
    print('$tag status=${r.status} len=${r.body.length} ct=${r.headers['content-type']}');
    print('HEADERS=${r.headers}');
    print('BODY=${r.body.length > 300 ? r.body.substring(0, 300) : r.body}');
  } catch (e) {
    print('$tag ERR $e');
  }
}

Future<void> main() async {
  const base = 'https://www.manwamh5.com';
  await show('NET_GET', () => Net.get('$base/', headers: {
    'User-Agent': kMangaUserAgent,
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
    'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.6',
    'Referer': '$base/',
  }, timeout: const Duration(seconds: 18)));
  await show('NET_POST', () => Net.postForm('$base/search', {'q': '起开,这个魔法少女我来当'},
    referer: '$base/', ua: kMangaUserAgent, cookies: true, timeout: const Duration(seconds: 18),
    headers: const {
      'Origin': base,
      'X-Requested-With': 'XMLHttpRequest',
      'Accept': '*/*',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.6',
    }));
  final body = 'q=${Uri.encodeQueryComponent('起开,这个魔法少女我来当')}';
  try {
    final r = await http.post(Uri.parse('$base/search'), headers: {
      'User-Agent': kMangaUserAgent,
      'Accept-Language': 'zh-CN,zh;q=0.9',
      'Referer': '$base/',
      'Origin': base,
      'X-Requested-With': 'XMLHttpRequest',
      'Accept': '*/*',
      'Content-Type': 'application/x-www-form-urlencoded',
    }, body: body).timeout(const Duration(seconds: 18));
    print('HTTP_POST status=${r.statusCode} len=${r.body.length} ct=${r.headers['content-type']}');
    print('HTTP_POST_BODY=${r.body.length > 400 ? r.body.substring(0, 400) : r.body}');
  } catch (e) { print('HTTP_POST ERR $e'); }
}
