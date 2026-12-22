import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:moyue_reader/data/net.dart';
import 'package:moyue_reader/manga/manga_source.dart';

const base = 'https://www.manwamh5.com';
const kw = '起开,这个魔法少女我来当';
final encoded = 'q=${Uri.encodeQueryComponent(kw)}';

Map<String, String> headers({required bool plain}) => {
  'User-Agent': kMangaUserAgent,
  'Accept': '*/*',
  'Accept-Language': 'zh-CN,zh;q=0.9',
  'Referer': '$base/',
  'Origin': base,
  'X-Requested-With': 'XMLHttpRequest',
  'Content-Type': plain ? 'application/x-www-form-urlencoded' : 'application/x-www-form-urlencoded; charset=UTF-8',
};

Future<void> wait(String tag) async {
  await Future<void>.delayed(const Duration(milliseconds: 2800));
  final sw = Stopwatch()..start();
  try {
    final r = await http.post(Uri.parse('$base/search'), headers: headers(plain: true), body: encoded).timeout(const Duration(seconds: 15));
    print('$tag fresh-plain ${r.statusCode} ${r.body.length} ${sw.elapsedMilliseconds}ms ${r.body.length < 160 ? r.body : r.body.substring(0, 120)}');
  } catch (e) { print('$tag fresh-plain ERR $e'); }
  await Future<void>.delayed(const Duration(milliseconds: 2800));
  try {
    final c = http.Client();
    await c.get(Uri.parse('$base/')).timeout(const Duration(seconds: 15));
    final r = await c.post(Uri.parse('$base/search'), headers: headers(plain: true), body: encoded).timeout(const Duration(seconds: 15));
    print('$tag same-client-get-then-post ${r.statusCode} ${r.body.length}');
    c.close();
  } catch (e) { print('$tag same-client ERR $e'); }
  await Future<void>.delayed(const Duration(milliseconds: 2800));
  try {
    final r = await Net.get('$base/search', method: 'POST', body: encoded, cookies: true, timeout: const Duration(seconds: 15), headers: headers(plain: true));
    print('$tag Net.get ${r.status} ${r.body.length}');
  } catch (e) { print('$tag Net.get ERR $e'); }
  await Future<void>.delayed(const Duration(milliseconds: 2800));
  try {
    final r = await http.post(Uri.parse('$base/search'), headers: headers(plain: false), body: encoded).timeout(const Duration(seconds: 15));
    print('$tag fresh-charset ${r.statusCode} ${r.body.length}');
  } catch (e) { print('$tag fresh-charset ERR $e'); }
}
Future<void> main() async { await wait('T1'); }
