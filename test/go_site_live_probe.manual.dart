/// go 源实网体检：走应用真实分派路径（搜索 → 详情 → 目录 → 正文），
/// 记录每个站点能不能真的返回数据、在哪一步断掉、是不是被登录/付费拦住。
///
/// 运行：
///   flutter test test/go_site_live_probe_test.dart --reporter expanded
///
/// 结果写到 tool/go_site_live_probe.json。不进默认测试集合（需要联网、耗时数分钟）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/go_site_adapters.dart';
import '../lib/data/models.dart';
import '../lib/data/sf_app_api.dart';

class _Case {
  final String key;
  final String base;
  final List<String> keywords;
  final String knownBookUrl;

  const _Case(this.key, this.base, this.keywords, [this.knownBookUrl = '']);
}

const List<_Case> kCases = [
  _Case('sfacg', 'https://s.sfacg.com', ['重生']),
  _Case('biquge5', 'https://www.biquge5.com', ['重生']),
  _Case('biquge345', 'https://www.xbiquge345.com', ['重生']),
  _Case('aaatxt', 'https://www.aaatxt.com', ['重生']),
  _Case('alicesw', 'https://www.alicesw1.homes', ['重生', 'transmigration']),
  _Case(
    'alphapolis',
    'https://www.alphapolis.co.jp',
    ['転生', '異世界'],
    'https://www.alphapolis.co.jp/novel/547686423/112003230',
  ),
  _Case('buguxs', 'https://www.buguxs.com', ['重生']),
  _Case('ciweimao', 'https://www.ciweimao.com', ['重生']),
  _Case('ciyuanji', 'https://m.ciyuanji.com', ['重生']),
  _Case('esjzone', 'https://www.esjzone.one', ['重生']),
  _Case('faloo', 'https://b.faloo.com', ['重生']),
  _Case('ixdzs8', 'https://www.ixdzs8.com', ['重生']),
  _Case('kadokado', 'https://www.kadokado.com.tw', ['重生', '轉生']),
  _Case('linovel', 'https://www.linovel.net', ['重生']),
  _Case('lnovel', 'https://lnovel.org', [], 'https://lnovel.org/books-3638'),
  _Case('ltxswu', 'https://m.ltxswu.net', ['重生']),
  _Case('n17k', 'https://search.17k.com', ['重生']),
  _Case('n23qb', 'https://www.23qb.com', ['重生']),
  _Case('n8novel', 'https://www.8novel.com', ['重生']),
  _Case('qidian', 'https://m.qidian.com', ['重生']),
  _Case('qqreader', 'https://book.qq.com', ['重生']),
  _Case('ruochu', 'https://www.ruochu.com', ['重生']),
  _Case('wenku8', 'https://www.wenku8.net', ['魔法', '重生']),
];

const Duration kStepTimeout = Duration(seconds: 42);

const List<String> kLockMarkers = [
  '请登录',
  '請登入',
  '登录后',
  '登入後',
  '需要登录',
  '需要登入',
  'VIP章节',
  'VIP 章节',
  '订阅后',
  '訂閱後',
  '订阅本章',
  '購買本章',
  '购买本章',
  '有料',
  '購入',
  '解锁',
  '解鎖',
  '章节付费',
  '本章需付费',
];

Future<Map<String, dynamic>> _timed(Future<dynamic> Function() run) async {
  final sw = Stopwatch()..start();
  try {
    final value = await run().timeout(kStepTimeout);
    sw.stop();
    return {'ok': true, 'ms': sw.elapsedMilliseconds, 'value': value};
  } catch (e) {
    sw.stop();
    return {
      'ok': false,
      'ms': sw.elapsedMilliseconds,
      'error': e.toString().replaceFirst('Exception: ', ''),
    };
  }
}

Future<Map<String, dynamic>> _probe(_Case c) async {
  final result = <String, dynamic>{
    'key': c.key,
    'base': c.base,
    'keywords': c.keywords,
    'knownBookUrl': c.knownBookUrl,
    'search': {},
    'detail': {},
    'toc': {},
    'content': {},
    'verdict': '',
  };
  final src = BookSource.fromJson({
    'bookSourceName': c.key,
    'bookSourceUrl': c.base,
    'goSite': c.key,
  });

  Book? book;
  var searchUsedKeyword = '';
  if (c.keywords.isNotEmpty) {
    for (final kw in c.keywords) {
      final s = await _timed(() => GoSiteAdapters.search(src, kw));
      result['search'] = s;
      searchUsedKeyword = kw;
      final books = s['value'];
      if (s['ok'] == true && books is List) {
        s['count'] = books.length;
        if (books.isNotEmpty) {
          book = books.first as Book;
          break;
        }
      }
      if (s['ok'] == true) break;
    }
    result['searchKeyword'] = searchUsedKeyword;
  }

  if (book == null && c.knownBookUrl.isNotEmpty) {
    book = Book(
      name: '已知书',
      bookUrl: c.knownBookUrl,
      sourceUrl: c.base,
      sourceName: c.key,
    );
    result['search'] = {'ok': true, 'skipped': true, 'reason': '站点无搜索，用已知书地址'};
  }
  if (book == null) {
    result['verdict'] = 'SEARCH_FAIL';
    return result;
  }
  result['firstBook'] = {
    'name': book.name,
    'url': book.bookUrl,
  };

  final d = await _timed(() => GoSiteAdapters.detail(src, book!));
  result['detail'] = d;
  if (d['ok'] == true && d['value'] is Book) {
    book = d['value'] as Book;
    result['firstBook'] = {'name': book.name, 'url': book.bookUrl};
  }

  final t = await _timed(() => GoSiteAdapters.toc(src, book!));
  result['toc'] = t;
  final chapters = (t['ok'] == true && t['value'] is List)
      ? (t['value'] as List).cast<Chapter>()
      : <Chapter>[];
  if (chapters.isEmpty) {
    result['verdict'] = (t['ok'] == true) ? 'TOC_EMPTY' : 'TOC_ERROR';
    return result;
  }
  result['tocCount'] = chapters.length;
  result['chapterSample'] = {
    'name': chapters.first.name,
    'url': chapters.first.url,
  };

  // 取目录里第 2 章（第 1 章常是免费序章，看不出付费/登录墙）。
  final pick = chapters.length > 1 ? chapters[1] : chapters.first;
  final ct = await _timed(() => GoSiteAdapters.content(src, pick));
  result['content'] = ct;
  if (ct['ok'] == true && ct['value'] is List<String>) {
    final lines = ct['value'] as List<String>;
    final text = lines.join('\n');
    final hits = kLockMarkers.where(text.contains).toList();
    result['content']['paras'] = lines.length;
    result['content']['chars'] = text.length;
    result['content']['sample'] = text.substring(0, text.length.clamp(0, 160));
    result['content']['lockMarkers'] = hits;
    if (lines.isEmpty) {
      result['verdict'] = 'CONTENT_EMPTY';
    } else if (hits.isNotEmpty && text.length < 400) {
      result['verdict'] = 'LOCKED';
    } else {
      result['verdict'] = 'OK';
    }
  } else {
    // 权限类错误（未登录 / 未购买 / 设备登记失效）不是「站点坏了」，
    // 而是这一类站点的正常门槛，判 LOCKED，避免把它误算成失效源。
    final err = (ct['error'] as String? ?? '');
    const authMarkers = [
      '401', '507', '登录', '登入', '购买', '订阅', 'VIP', 'vip',
      '未授权', '权限', '设备登记', 'authStatus', '付费',
    ];
    result['verdict'] = authMarkers.any(err.contains) ? 'LOCKED' : 'CONTENT_ERROR';
  }
  return result;
}

dynamic _jsonable(dynamic v) {
  if (v == null || v is String || v is num || v is bool) return v;
  if (v is Map) {
    return {for (final e in v.entries) e.key.toString(): _jsonable(e.value)};
  }
  if (v is Iterable) return v.map(_jsonable).toList();
  try {
    return _jsonable((v as dynamic).toJson());
  } catch (_) {
    return v.toString();
  }
}

void main() {
  test('go 源逐站实网体检', () async {
    // 应用启动时 main() 会做这一步；探针不初始化会让 SF 的正文请求
    // 因「设备未登记」失败，那不是站点的锅。
    await SfApi.instance.init(Directory.systemTemp);
    final results = <Map<String, dynamic>>[];
    for (final c in kCases) {
      final sw = Stopwatch()..start();
      final r = await _probe(c).timeout(const Duration(minutes: 4));
      sw.stop();
      r['totalMs'] = sw.elapsedMilliseconds;
      results.add(r);
      // ignore: avoid_print
      print('[${c.key}] ${r['verdict']} '
          'search=${r['search']['count'] ?? (r['search']['skipped'] == true ? 'skip' : (r['search']['error'] ?? '-'))} '
          'toc=${r['tocCount'] ?? '-'} '
          'paras=${r['content']['paras'] ?? '-'} '
          'chars=${r['content']['chars'] ?? '-'} '
          '${sw.elapsedMilliseconds}ms');
    }

    final file = File('tool/go_site_live_probe.json');
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(_jsonable({
        'at': DateTime.now().toIso8601String(),
        'results': results,
      })),
      encoding: utf8,
    );
    // ignore: avoid_print
    print('WROTE ${file.path}');
    expect(results.length, kCases.length);
  }, timeout: const Timeout(Duration(minutes: 90)));
}
