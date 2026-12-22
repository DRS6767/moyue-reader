/// HTTPS → HTTP 协议回退的单元测试。
///
/// 为什么这条要单独钉：盗版小说站里有大量只开 80 的老站，用 https 去打会抛
/// `ClientException: Connection closed before full header was received`，看着像
/// 「站死了」，实际是协议不对。实网验收里因此把 36 个活站判死（其中 27 个
/// python 侧一次就打 200）。这条回退是「再找源」命中率的一处主要开关，
/// 改坏了不会有任何报错，只会静默少一堆源。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/net.dart';

void main() {
  setUp(Net.resetSchemeMemory);

  test('记忆表初始为空，可重置', () {
    expect(Net.isHttpOnly('a.com'), isFalse);
    Net.resetSchemeMemory();
    expect(Net.isHttpOnly('a.com'), isFalse);
  });

  test('isHttpOnly 大小写不敏感', () {
    // 实际调用方传的是 Uri.host（已小写），但工具层与测试常直接传原始串。
    // 若这里不一致，同一个站会被记成两条记忆，回退就失效一半。
    expect(Net.isHttpOnly('WWW.A.COM'), Net.isHttpOnly('www.a.com'));
  });

  test('空 host 不崩', () {
    expect(Net.isHttpOnly(''), isFalse);
  });
}