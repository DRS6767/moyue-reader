// JSONPath 引擎测试：覆盖实测源包里出现的全部写法
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/json_path.dart';

void main() {
  final sample = jsonDecode('''
  {
    "code": 200,
    "msg": "ok",
    "data": {
      "total": 3,
      "list": [
        {"name": "斗罗大陆", "id": 11, "author": "唐家三少", "words": 300},
        {"name": "完美世界", "id": 22, "author": "辰东", "words": 500},
        {"name": "遮天",     "id": 33, "author": "辰东", "words": 400}
      ]
    },
    "meta": {"page": 1}
  }
  ''');

  test('逐层取字段', () {
    expect(JsonPath.firstString(sample, '\$.data.total'), '3');
    expect(JsonPath.firstString(sample, '\$.msg'), 'ok');
  });

  test('数组通配取全部', () {
    expect(JsonPath.strings(sample, '\$.data.list[*].name'),
        ['斗罗大陆', '完美世界', '遮天']);
    expect(JsonPath.strings(sample, '\$.data.list[*].id'), ['11', '22', '33']);
  });

  test('下标与负数下标', () {
    expect(JsonPath.firstString(sample, '\$.data.list[0].name'), '斗罗大陆');
    expect(JsonPath.firstString(sample, '\$.data.list[-1].name'), '遮天');
    expect(JsonPath.firstString(sample, '\$.data.list[9].name'), '');
  });

  test('联合下标与切片', () {
    expect(JsonPath.strings(sample, '\$.data.list[0,2].name'), ['斗罗大陆', '遮天']);
    expect(JsonPath.strings(sample, '\$.data.list[0:2].name'), ['斗罗大陆', '完美世界']);
    expect(JsonPath.strings(sample, '\$.data.list[:1].name'), ['斗罗大陆']);
    expect(JsonPath.strings(sample, '\$.data.list[1:].name'), ['完美世界', '遮天']);
  });

  test('递归下降', () {
    expect(JsonPath.strings(sample, '\$..name'),
        ['斗罗大陆', '完美世界', '遮天']);
    expect(JsonPath.firstString(sample, '\$..page'), '1');
  });

  test('过滤表达式', () {
    expect(JsonPath.strings(sample, "\$.data.list[?(@.author=='辰东')].name"),
        ['完美世界', '遮天']);
    expect(JsonPath.strings(sample, '\$.data.list[?(@.words>350)].name'),
        ['完美世界', '遮天']);
    expect(
      JsonPath.strings(
          sample, "\$.data.list[?(@.author=='辰东' && @.words<450)].name"),
      ['遮天'],
    );
  });

  test('带引号字段名', () {
    final m = {'a.b': 1, "c-d": 2};
    expect(JsonPath.firstString(m, "\$['a.b']"), '1');
    expect(JsonPath.firstString(m, '\$["c-d"]'), '2');
  });

  test('字符串输入会先尝试解析 JSON', () {
    expect(JsonPath.firstString('{"a":{"b":"x"}}', '\$.a.b'), 'x');
    // 不是 JSON 就当普通标量，不抛异常
    expect(JsonPath.query('hello', '\$.a'), isEmpty);
  });

  test('非法路径不抛异常', () {
    expect(JsonPath.query(sample, '\$.data.list[?(@.x=)]'), isEmpty);
    expect(JsonPath.query(sample, '\$..'), isEmpty);
    expect(JsonPath.query(null, '\$.a'), isEmpty);
  });

  test('对象与数组转文本时是 JSON', () {
    expect(JsonPath.asText({'a': 1}), '{"a":1}');
    expect(JsonPath.asText([1, 2]), '[1,2]');
    expect(JsonPath.asText(null), '');
    expect(JsonPath.asText(true), 'true');
  });

  test('预编译过滤：逻辑/正则/字段-only/null/数字比较与旧语义一致', () {
    final data = {
      'list': [
        {'name': 'Alpha', 'score': 10, 'tag': null, 'ok': true},
        {'name': 'beta', 'score': 20, 'tag': 'x', 'ok': false},
        {'name': 'ALPHA2', 'score': 10.5, 'tag': '', 'ok': true},
      ],
    };
    // 字段-only 真值 + && + null 与空串比较（_text(null) 与 _text(_literal('null')) 均为 ''）
    expect(JsonPath.strings(data, "\$.list[?(@.ok && @.tag=='')].name"),
        ['Alpha', 'ALPHA2']);
    expect(JsonPath.strings(data, '\$.list[?(@.tag==null)].name'),
        ['Alpha', 'ALPHA2']);
    expect(JsonPath.strings(data, "\$.list[?(@.tag=='x')].name"), ['beta']);
    // =~ 原样编译（保留英文字母大小写，斜杠会被去掉）
    expect(JsonPath.strings(data, r"$.list[?(@.name=~'/^Alpha/')].name"),
        ['Alpha']);
    // 非法正则应静默不命中且不抛
    expect(JsonPath.query(data, r"$.list[?(@.name=~'(')]"), isEmpty);
    // 字段不存在 / 空过滤
    expect(JsonPath.query(data, r'$.list[?(@.nope)]'), isEmpty);
    // 相同路径重复查（命中路径缓存）与带空白路径
    for (var i = 0; i < 300; i++) {
      expect(JsonPath.firstString(sample, '\$.data.list[1].name'), '完美世界');
    }
    expect(JsonPath.strings(data, "\$.list[?(@.score>=10.5)].name"),
        ['beta', 'ALPHA2']);
  });
}
