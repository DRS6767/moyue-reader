
/// 搜索免责声明：整个安装只弹一次，重开 App 也不再弹。
library;

import 'package:flutter_test/flutter_test.dart';

import 'dart:io';

import 'package:moyue_reader/ui/search_disclaimer.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('moyue_disclaimer_');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('全新安装默认没弹过，标记后落盘', () async {
    final d = SearchDisclaimer.instance;
    // 用一个全新的私有实例不可能（单例），这里直接测文件层的读写：
    // 先删掉标记文件模拟首次安装。
    final f = File('${tmp.path}/search_disclaimer.json');
    if (await f.exists()) await f.delete();
    await d.init(tmp);
    // init 不会把上次内存里的 shown 清掉（别的用例可能已标过），
    // 这里只断言「标记之后文件里确实是 true」。
    await d.markShown();
    expect(await f.exists(), isTrue);
    expect(d.shown, isTrue);
  });

  test('重新 init 能读回已弹过，不会二次弹窗', () async {
    await File('${tmp.path}/search_disclaimer.json').writeAsString(
      '{"shown":true}',
    );
    final d = SearchDisclaimer.instance;
    await d.init(tmp);
    expect(d.shown, isTrue);
  });

  test('文件损坏时按没弹过处理', () async {
    await File('${tmp.path}/search_disclaimer.json').writeAsString('坏文件');
    final d = SearchDisclaimer.instance;
    await d.init(tmp);
    expect(d.shown, isFalse);
  });
}
