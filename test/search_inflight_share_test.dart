// D3：搜索在途请求共享 / 去重回归。
//
// 接到生产入口 `SourceRepo.searchOne`（以及经 `search()` 流的路径）：
//   · 同词同源同身份并发只发一次真实请求，两个消费者拿到同一份结果；
//   · 请求结算后登记移除，下一次重新发起；
//   · 关键词 / 来源 / 登录代次 / 规则版本任一不同都不共享；
//   · 成功 / 失败健康统计只记一次，失败共享给所有消费者；
//   · 消费者独立持有 Future：一方不等待不打断另一方；
//   · 经 `search()` 流的联想轮 / 提交轮撞到同词同源也只发一次。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_cookies.dart';
import 'package:moyue_reader/data/source_repo.dart';

BookSource _src({String url = 'https://example.com', Map<String, String> ruleSearch = const {'bookList': 'ul li'}}) =>
    BookSource(
      name: '测试源',
      url: url,
      searchUrl: '$url/search?q=%s',
      ruleSearch: ruleSearch,
    );

class _FakeRepo extends SourceRepo {
  _FakeRepo(this.src);

  final BookSource src;
  final Map<String, Completer<List<Book>>> gates = {};
  final Map<String, int> calls = {};
  int total = 0;

  @override
  List<BookSource> get enabled => [src];

  @override
  Future<List<Book>> performSearch(BookSource s, String keyword) async {
    total++;
    final key = '${s.url}|$keyword';
    calls[key] = (calls[key] ?? 0) + 1;
    final gate = gates[key];
    if (gate != null) return gate.future;
    return [
      Book(
        name: '$keyword 的书',
        bookUrl: 'https://example.com/book/1',
        sourceUrl: s.url,
        sourceName: s.name,
      ),
    ];
  }
}

String _bookKey(BookSource s, String kw) => '${s.url}|$kw';

void main() {
  test('同词同源并发：只发一次真实请求，两个消费者拿到同一份结果', () async {
    final repo = _FakeRepo(_src());
    final s = repo.src;
    final gate = Completer<List<Book>>();
    repo.gates[_bookKey(s, '剑来')] = gate;

    final a = repo.searchOne(s, '剑来');
    final b = repo.searchOne(s, '剑来');
    await Future<void>.delayed(Duration.zero);

    expect(repo.total, 1, reason: '同词同源并发只应发一次请求');
    gate.complete([
      Book(name: '剑来', bookUrl: 'https://example.com/b/1', sourceUrl: s.url, sourceName: s.name),
    ]);
    final ra = await a;
    final rb = await b;
    expect(ra.length, 1);
    expect(rb, ra);
  });

  test('请求结算后登记移除：下一次同词同源重新发起', () async {
    final repo = _FakeRepo(_src());
    final s = repo.src;

    await repo.searchOne(s, '剑来');
    expect(repo.total, 1);
    await repo.searchOne(s, '剑来');
    expect(repo.total, 2, reason: '上一笔已结算，不是在途共享，应再发一次');
  });

  test('关键词不同不共享在途请求', () async {
    final repo = _FakeRepo(_src());
    final s = repo.src;
    repo.gates[_bookKey(s, '剑来')] = Completer<List<Book>>();
    repo.gates[_bookKey(s, '雪中')] = Completer<List<Book>>();

    final a = repo.searchOne(s, '剑来');
    final b = repo.searchOne(s, '雪中');
    await Future<void>.delayed(Duration.zero);
    expect(repo.total, 2, reason: '不同关键词是两笔请求');

    repo.gates[_bookKey(s, '剑来')]!.complete([]);
    repo.gates[_bookKey(s, '雪中')]!.complete([]);
    await Future.wait([a, b]);
  });

  test('来源不同不共享在途请求', () async {
    final repo = _FakeRepo(_src());
    final a = _src(url: 'https://a.com');
    final b = _src(url: 'https://b.com');
    repo.gates[_bookKey(a, '剑来')] = Completer();
    repo.gates[_bookKey(b, '剑来')] = Completer();

    final fa = repo.searchOne(a, '剑来');
    final fb = repo.searchOne(b, '剑来');
    await Future<void>.delayed(Duration.zero);
    expect(repo.total, 2, reason: '不同来源是两笔请求');

    repo.gates[_bookKey(a, '剑来')]!.complete([]);
    repo.gates[_bookKey(b, '剑来')]!.complete([]);
    await Future.wait([fa, fb]);
  });

  test('登录会话代次变化不共享旧会话的在途请求', () async {
    final repo = _FakeRepo(_src());
    final s = repo.src;
    repo.gates[_bookKey(s, '剑来')] = Completer<List<Book>>();

    final before = repo.searchOne(s, '剑来');
    await Future<void>.delayed(Duration.zero);
    expect(repo.total, 1);

    await SourceCookies.importHeader(s.url, 'sid=new-account', confirm: true);
    addTearDown(() => SourceCookies.clear(s.url));

    final after = repo.searchOne(s, '剑来');
    await Future<void>.delayed(Duration.zero);
    expect(repo.total, 2, reason: '登录代次变了不能复用旧会话在途请求');

    repo.gates[_bookKey(s, '剑来')]!.complete([]);
    await Future.wait([before, after]);
  });

  test('规则版本变化不共享在途请求', () async {
    final repo = _FakeRepo(_src());
    final old = repo.src;
    final oldGate = Completer<List<Book>>();
    repo.gates[_bookKey(old, '剑来')] = oldGate;
    final before = repo.searchOne(old, '剑来');
    await Future<void>.delayed(Duration.zero);
    expect(repo.total, 1);

    final fresh = _src(ruleSearch: const {'bookList': 'div.item', 'name': 'h3'});
    final freshGate = Completer<List<Book>>();
    repo.gates[_bookKey(fresh, '剑来')] = freshGate;
    final after = repo.searchOne(fresh, '剑来');
    await Future<void>.delayed(Duration.zero);
    expect(repo.total, 2, reason: '规则变了不能复用旧规则在途请求');

    oldGate.complete([]);
    freshGate.complete([]);
    await Future.wait([before, after]);
  });

  test('成功健康统计只记一次，两个消费者都拿到结果', () async {
    final repo = _FakeRepo(_src());
    final s = repo.src;

    final a = repo.searchOne(s, '剑来');
    final b = repo.searchOne(s, '剑来');
    await Future.wait([a, b]);

    final row = repo.healthSnapshot().firstWhere((r) => r['url'] == s.url);
    expect(row['ok'], 1, reason: '一笔真实成功只记一次健康统计');
    expect(row['fail'], 0);
  });

  test('失败共享给所有消费者，失败计数只记一次', () async {
    final repo = _FakeRepo(_src());
    final s = repo.src;
    repo.gates[_bookKey(s, '断网')] = Completer<List<Book>>();

    final a = repo.searchOne(s, '断网');
    final b = repo.searchOne(s, '断网');
    await Future<void>.delayed(Duration.zero);
    expect(repo.total, 1);

    final ea = expectLater(a, throwsA(isA<StateError>()));
    final eb = expectLater(b, throwsA(isA<StateError>()));
    repo.gates[_bookKey(s, '断网')]!.completeError(StateError('网络断了'));
    await Future.wait([ea, eb]);

    final row = repo.healthSnapshot().firstWhere((r) => r['url'] == s.url);
    expect(row['fail'], 1, reason: '一笔真实失败只记一次失败计数');
  });

  test('消费者独立取消：一方不等待不打断另一方，底层请求仍结算一次', () async {
    final repo = _FakeRepo(_src());
    final s = repo.src;
    final gate = Completer<List<Book>>();
    repo.gates[_bookKey(s, '剑来')] = gate;

    final ignored = repo.searchOne(s, '剑来');
    final awaited = repo.searchOne(s, '剑来');
    await Future<void>.delayed(Duration.zero);
    expect(repo.total, 1);

    // 模拟第一个消费者取消订阅：不 await 它，底层共享请求继续跑完。
    ignored.ignore();
    gate.complete([
      Book(name: '剑来', bookUrl: 'https://example.com/b/1', sourceUrl: s.url, sourceName: s.name),
    ]);
    final result = await awaited;
    expect(result.length, 1);
    expect(repo.total, 1);
  });

  test('经 search() 流：两轮并发同词同源只发一次真实请求', () async {
    final repo = _FakeRepo(_src());
    final s = repo.src;
    repo.gates[_bookKey(s, '剑来')] = Completer<List<Book>>();

    final round1 = <List<Book>>[];
    final round2 = <List<Book>>[];
    final sub1 = repo.search('剑来', concurrency: 4).listen(
      (r) => round1.add(r.books),
      onDone: () {},
    );
    final sub2 = repo.search('剑来', concurrency: 4).listen(
      (r) => round2.add(r.books),
      onDone: () {},
    );
    await Future<void>.delayed(Duration.zero);
    expect(repo.total, 1, reason: '两轮流共享同一笔在途搜索');

    repo.gates[_bookKey(s, '剑来')]!.complete([
      Book(name: '剑来', bookUrl: 'https://example.com/b/1', sourceUrl: s.url, sourceName: s.name),
    ]);
    await Future<void>.delayed(Duration.zero);
    await sub1.cancel();
    await sub2.cancel();

    expect(round1.length, 1);
    expect(round2.length, 1);
    expect(round1.first, round2.first);
  });
}
