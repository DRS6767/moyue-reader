// JS 规则引擎测试：宿主重放是核心，必须能在宿主环境真跑
//
// Windows 宿主：test/quickjs_c_bridge.dll 由 quickjs_preload 在 setUpAll
// 预载（flutter_js 裸名加载按 basename 命中已载模块，不依赖 PATH）。
// 拿不到库时用例会静默跳过（真机/模拟器不受影响）。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/js_engine.dart';
import 'package:moyue_reader/data/rule_eval.dart';

import 'quickjs_preload.dart';

void main() {
  setUpAll(() async {
    preloadQuickJs();
    await JsEngine.instance.warmUp();
  });

  group('纯计算（不产生重放）', () {
    test('md5 / base64 / hex 与标准值一致', () async {
      if (!JsEngine.instance.available) return;
      final r = await JsEngine.instance.run(
        "[java.md5Encode('abc'), java.base64Encode('中文abc'),"
        " java.hexEncodeToString('abc'), java.base64Decode('5Lit5paHYWJj')].join('|')",
        host: (n, a) async => '',
      );
      expect(r.ok, isTrue);
      expect(
        r.value,
        '900150983cd24fb0d6963f7d28e17f72|5Lit5paHYWJj|616263|中文abc',
      );
    });

    test('result 绑定与多语句', () async {
      if (!JsEngine.instance.available) return;
      final r = await JsEngine.instance.run(
        "a = result.replace(/~/g, ''); a + '!'",
        vars: {'result': 'a~b'},
        host: (n, a) async => '',
      );
      expect(r.value, 'ab!');
    });

    test('脚本没有返回值时回落到 result 变量', () async {
      if (!JsEngine.instance.available) return;
      final r = await JsEngine.instance.run(
        "result = 'x' + 'y';",
        vars: {'result': ''},
        host: (n, a) async => '',
      );
      expect(r.value, 'xy');
    });

    test('异常会带回错误信息而不是崩掉', () async {
      if (!JsEngine.instance.available) return;
      final r = await JsEngine.instance.run(
        "throw new Error('boom')",
        host: (n, a) async => '',
      );
      expect(r.ok, isFalse);
      expect(r.error, contains('boom'));
    });
  });

  group('宿主重放', () {
    test('ajax 未命中缓存 → 请求 → 第二轮拿到结果', () async {
      if (!JsEngine.instance.available) return;
      final asked = <String>[];
      final r = await JsEngine.instance.run(
        "java.ajax('https://api.test/list')",
        host: (name, args) async {
          asked.add('$name:${args.first}');
          return '{"ok":1}';
        },
      );
      expect(r.value, '{"ok":1}');
      expect(asked, ['ajax:https://api.test/list']);
      expect(r.rounds, 2);
    });

    test('两次不同请求需要三轮', () async {
      if (!JsEngine.instance.available) return;
      final r = await JsEngine.instance.run(
        "java.ajax('https://a.test/1') + '&' + java.ajax('https://a.test/2')",
        host: (name, args) async => 'v${args.first.toString().split('/').last}',
      );
      expect(r.value, 'v1&v2');
      expect(r.rounds, 3);
    });

    test('同一 URL 只请求一次（缓存命中）', () async {
      if (!JsEngine.instance.available) return;
      var calls = 0;
      final r = await JsEngine.instance.run(
        "java.ajax('https://a.test/x') + java.ajax('https://a.test/x')",
        host: (name, args) async {
          calls++;
          return 'X';
        },
      );
      expect(r.value, 'XX');
      expect(calls, 1);
    });

    test('宿主抛异常时给空串，脚本继续', () async {
      if (!JsEngine.instance.available) return;
      final r = await JsEngine.instance.run(
        "'[' + java.ajax('https://bad.test/') + ']'",
        host: (name, args) async => throw StateError('net down'),
      );
      expect(r.value, '[]');
    });

    test('不支持的宿主能力只尝试一次，之后直接给空', () async {
      if (!JsEngine.instance.available) return;
      var calls = 0;
      final r = await JsEngine.instance.run(
        "var a = java.startBrowserAwait('u'); a + '|' + java.startBrowserAwait('u')",
        host: (name, args) async {
          calls++;
          return JsEngine.unsupportedHost;
        },
      );
      expect(r.value, '|');
      expect(calls, 1);
    });

    test('java.put / get 跨脚本保留', () async {
      if (!JsEngine.instance.available) return;
      final r1 = await JsEngine.instance.run(
        "java.put('k1', 'v1')",
        host: (n, a) async => '',
      );
      expect(r1.value, 'v1');
      final r2 = await JsEngine.instance.run(
        "java.get('k1')",
        host: (n, a) async => '',
      );
      expect(r2.value, 'v1');
    });
  });

  group('规则链路里的 JS', () {
    test('@js: 作用于前段选择器的结果', () async {
      if (!JsEngine.instance.available) return;
      final doc = RuleDoc(
        raw: '<div id="c"><p>一二三</p></div>',
        baseUrl: 'https://a.com',
      );
      final v = await RuleEval.strOfDoc(
        "id.c@tag.p@text@js:result.replace('二','2')",
        doc,
      );
      expect(v, '一2三');
    });

    test('<js> 脚本能用 baseUrl 拼地址', () async {
      if (!JsEngine.instance.available) return;
      final doc = RuleDoc(raw: '<html></html>', baseUrl: 'https://a.com/123/');
      final v = await RuleEval.strOfDoc(
        r'''<js>var m = baseUrl.match(/\/(\d+)\/$/)[1]; "https://api.a.com/c?id=" + m</js>''',
        doc,
      );
      expect(v, 'https://api.a.com/c?id=123');
    });

    test('java.getString 回调 CSS 引擎', () async {
      if (!JsEngine.instance.available) return;
      final doc = RuleDoc(
        raw: '<div class="t">书名</div>',
        baseUrl: 'https://a.com',
      );
      final v = await RuleEval.strOfDoc(
        r'''<js>java.getString('class.t@text') + '!'</js>''',
        doc,
      );
      expect(v, '书名!');
    });

    test('脚本返回 JSON 数组时按列表处理', () async {
      if (!JsEngine.instance.available) return;
      final doc = RuleDoc(raw: '<html></html>', baseUrl: 'https://a.com');
      final items = await RuleEval.list(
        '<js>JSON.stringify([{"n":"A"},{"n":"B"}])</js>',
        doc,
      );
      expect(items.length, 2);
      expect(await RuleEval.str(r'$.n', items[1]), 'B');
    });

    test('脚本里出现 || 不会被当成规则分隔符', () async {
      if (!JsEngine.instance.available) return;
      final doc = RuleDoc(raw: '<html></html>', baseUrl: 'https://a.com');
      final v = await RuleEval.strOfDoc(
        "<js>var x = ''; x || 'fallback'</js>",
        doc,
      );
      expect(v, 'fallback');
    });

    test('死循环会被超时杀掉，不会卡住进程', () async {
      if (!JsEngine.instance.available) return;
      final r = await JsEngine.instance.run(
        'while(true){}',
        host: (n, a) async => '',
      );
      expect(r.ok, isFalse);
      final ok = await JsEngine.instance.run(
        "'alive'",
        host: (n, a) async => '',
      );
      expect(ok.value, 'alive');
    }, timeout: const Timeout(Duration(seconds: 40)));
  });

  group('工具函数', () {
    test('encodeURI 与 JSON.parse', () async {
      if (!JsEngine.instance.available) return;
      final r = await JsEngine.instance.run(
        "var o = JSON.parse('{\"a\":[1,2]}'); java.encodeURI('中 文') + '/' + o.a.length",
        host: (n, a) async => '',
      );
      expect(r.value, '%E4%B8%AD%20%E6%96%87/2');
    });

    test('timeFormat 输出 yyyy/MM/dd', () async {
      if (!JsEngine.instance.available) return;
      final r = await JsEngine.instance.run(
        "java.timeFormat('yyyy/MM/dd', 1700000000000)",
        host: (n, a) async => '',
      );
      expect(RegExp(r'^\d{4}/\d{2}/\d{2}$').hasMatch(r.value), isTrue,
          reason: r.value);
    });

    test('对象返回值会被 JSON 化', () async {
      if (!JsEngine.instance.available) return;
      final r = await JsEngine.instance.run(
        "({a:1,b:'x'})",
        host: (n, a) async => '',
      );
      expect(jsonDecode(r.value), {'a': 1, 'b': 'x'});
    });
  });
}
