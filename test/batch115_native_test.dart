// 批 115：轻小说文库书架/详情页与漫蛙章节参数原生化（二进制解码、注入回落）。
library;

import 'dart:convert' show utf8;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/sources/manwa_native.dart';
import 'package:moyue_reader/manga/sources/manwa_params.dart';
import 'package:moyue_reader/wenku/wenku_native.dart';
import 'package:moyue_reader/wenku/wenku_parser.dart';

class _Bin {
  final BytesBuilder _b = BytesBuilder();

  void u8(int v) => _b.addByte(v & 0xff);

  void u32(int v) => _b.add([
    v & 0xff,
    (v >> 8) & 0xff,
    (v >> 16) & 0xff,
    (v >> 24) & 0xff,
  ]);

  void i64(int v) {
    final d = ByteData(8)..setInt64(0, v, Endian.little);
    _b.add(d.buffer.asUint8List());
  }

  void str(String s) {
    final u = utf8.encode(s);
    u32(u.length);
    _b.add(u);
  }

  Uint8List bytes() => _b.toBytes();
}

Uint8List _shelfBin() {
  final b = _Bin()..u32(2);
  b
    ..i64(11)
    ..i64(22)
    ..str('书 & 名')
    ..u8(1)
    ..str('第9话')
    ..u8(1)
    ..str('99');
  b
    ..i64(-3)
    ..i64(0)
    ..str('')
    ..u8(0)
    ..u8(0);
  return b.bytes();
}

Uint8List _infoBin({
  bool cover = true,
  bool group = true,
  List<String> tags = const ['穿越', '😀'],
}) {
  final b = _Bin();
  b
    ..str('书名')
    ..str('作者甲')
    ..str('电击文库')
    ..str('连载中')
    ..str('2024-05-01')
    ..str('12 万字')
    ..str('第一段\n第二段');
  if (cover) {
    b
      ..u8(1)
      ..str('https://img.example/1s.jpg');
  } else {
    b.u8(0);
  }
  if (group) {
    b
      ..u8(1)
      ..i64(123456789012);
  } else {
    b.u8(0);
  }
  b.u32(tags.length);
  for (final t in tags) {
    b.str(t);
  }
  return b.bytes();
}

const String _shelfHtml = '''
<a href="readbookcase.php?aid=1&amp;bid=2">书名 &amp; 甲</a>
<a href="readbookcase.php?aid=1&amp;bid=2&amp;cid=30">第3话</a>
<a href="readbookcase.php?aid=9&amp;bid=4&amp;cid=5">最新话</a>
''';

const String _detailHtml = '''
<html><head><title>测试书 &amp; 名 - 轻小说文库</title></head><body>
<table>
<tr><td class="hottext">文库分类：</td><td>电击文库</td>
<td class="hottext">小说作者：甲</td><td></td></tr>
<tr><td>小说作者：乙</td><td>文章状态： 连载中 </td></tr>
<tr><td>最后更新：</td><td>2024-05-01</td><td>全文长度：12 万字</td></tr>
</table>
<img alt="x" src="/image/1/7/7s.jpg">
<span class="hottext">内容简介：</span><br /><span id="content">第一段&amp;甲<br />第二段</span>
<b>作品Tags：</b><a>标签1</a> 标签2 <b>标签3</b><br>
<a href="/novel/99/1234/index.htm">读</a>
</body></html>
''';

void main() {
  tearDown(() {
    WenkuNative.debugShelfOverride = null;
    WenkuNative.debugBookInfoOverride = null;
    ManwaNative.debugParamsOverride = null;
  });

  group('WenkuParser 书架原生化与回落', () {
    test('非 Android 无原生库时回落 Dart 解析', () {
      final list = WenkuParser.parseShelf(_shelfHtml);
      expect(list.length, 2);
      expect(list[0].aid, 1);
      expect(list[0].bid, 2);
      expect(list[0].name, '书名 & 甲');
      expect(list[0].latestChapter, '第3话');
      expect(list[0].latestChapterId, '30');
      expect(list[1].bid, 4);
      expect(list[1].name, '最新话');
      expect(list[1].latestChapter, '最新话');
      expect(list[1].latestChapterId, '5');
    });

    test('debugShelfOverride 直接采用原生结果（空列表也不回落）', () {
      WenkuNative.debugShelfOverride = (html) {
        expect(html, 'RAW_SHELF');
        return const [
          (
            aid: 7,
            bid: 8,
            name: '原生书名',
            latestChapter: '原生最新',
            latestChapterId: '99',
          ),
        ];
      };
      final one = WenkuParser.parseShelf('RAW_SHELF');
      expect(one.length, 1);
      expect(one.single.bid, 8);
      expect(one.single.name, '原生书名');
      expect(one.single.latestChapter, '原生最新');

      WenkuNative.debugShelfOverride = (_) => const [];
      expect(WenkuParser.parseShelf(_shelfHtml), isEmpty);
    });

    test('debugShelfOverride 返回 null 或抛异常时回落 Dart', () {
      WenkuNative.debugShelfOverride = (_) => null;
      expect(WenkuParser.parseShelf(_shelfHtml).length, 2);

      WenkuNative.debugShelfOverride = (_) => throw StateError('boom');
      final list = WenkuParser.parseShelf(_shelfHtml);
      expect(list.length, 2);
      expect(list.first.name, '书名 & 甲');
    });
  });

  group('WenkuParser 详情页原生化与回落', () {
    test('非 Android 回落 Dart 解析（含重复作者首值 wins）', () {
      final b = WenkuParser.parseBookInfo(_detailHtml, 1234);
      expect(b.id, 1234);
      expect(b.name, '测试书 & 名');
      expect(b.author, '甲');
      expect(b.category, '电击文库');
      expect(b.status, '连载中');
      expect(b.lastUpdate, '2024-05-01');
      expect(b.wordCount, '12 万字');
      expect(b.intro, '第一段&甲\n第二段');
      expect(b.cover, endsWith('/image/1/7/7s.jpg'));
      expect(b.cover!.startsWith('https://'), isTrue);
      expect(b.groupId, 99);
      expect(b.tags, ['标签1', '标签2', '标签3']);
    });

    test('debugBookInfoOverride 直接采用原生结果并映射 groupId/cover', () {
      WenkuNative.debugBookInfoOverride = (html, id) {
        expect(html, 'RAW_INFO');
        expect(id, 1234);
        return (
          name: '原生',
          author: 'A',
          category: 'C',
          status: 'S',
          lastUpdate: 'U',
          wordCount: 'W',
          intro: 'I',
          cover: null,
          groupId: 55,
          tags: const ['t1'],
        );
      };
      final b = WenkuParser.parseBookInfo('RAW_INFO', 1234);
      expect(b.name, '原生');
      expect(b.author, 'A');
      expect(b.cover, isNull);
      expect(b.groupId, 55);
      expect(b.tags, ['t1']);
    });

    test('debugBookInfoOverride 返回 null 或抛异常时回落 Dart', () {
      WenkuNative.debugBookInfoOverride = (_, _) => null;
      final a = WenkuParser.parseBookInfo(_detailHtml, 1234);
      expect(a.author, '甲');
      expect(a.tags.length, 3);

      WenkuNative.debugBookInfoOverride = (_, _) => throw StateError('boom');
      final b = WenkuParser.parseBookInfo(_detailHtml, 1234);
      expect(b.name, '测试书 & 名');
      expect(b.groupId, 99);
    });
  });

  group('WenkuNative 书架二进制解码', () {
    test('正常解码空字段/负 id/中文与 emoji', () {
      final got = WenkuNative.debugParseShelfBytes(_shelfBin())!;
      expect(got.length, 2);
      expect(got[0].aid, 11);
      expect(got[0].bid, 22);
      expect(got[0].name, '书 & 名');
      expect(got[0].latestChapter, '第9话');
      expect(got[0].latestChapterId, '99');
      expect(got[1].aid, -3);
      expect(got[1].bid, 0);
      expect(got[1].name, '');
      expect(got[1].latestChapter, isNull);
      expect(got[1].latestChapterId, isNull);
    });

    test('count=0 合法；畸形/截断/非法 flag/尾字节/非法 UTF-8 返回 null', () {
      expect(
        WenkuNative.debugParseShelfBytes(Uint8List.fromList([0, 0, 0, 0])),
        isEmpty,
      );
      expect(WenkuNative.debugParseShelfBytes(Uint8List(0)), isNull);
      expect(WenkuNative.debugParseShelfBytes(Uint8List(3)), isNull);
      // count 超过最小条目长度上限
      final tooMany = _Bin()..u32(2);
      tooMany
        ..i64(1)
        ..i64(2)
        ..str('')
        ..u8(0)
        ..u8(0);
      expect(WenkuNative.debugParseShelfBytes(tooMany.bytes()), isNull);

      // 非法 flag
      final badFlag = _Bin()..u32(1);
      badFlag
        ..i64(1)
        ..i64(2)
        ..str('x')
        ..u8(2)
        ..u8(0);
      expect(WenkuNative.debugParseShelfBytes(badFlag.bytes()), isNull);

      // 尾随字节
      final trailing = BytesBuilder()
        ..add(_shelfBin())
        ..addByte(0);
      expect(WenkuNative.debugParseShelfBytes(trailing.toBytes()), isNull);

      // 字符串长度越界
      final over = _shelfBin();
      over[4 + 8 + 8] = 255;
      expect(WenkuNative.debugParseShelfBytes(over), isNull);

      // 非法 UTF-8
      final badUtf = _Bin()..u32(1);
      badUtf
        ..i64(1)
        ..i64(2)
        ..u32(1)
        ..u8(0xff)
        ..u8(0)
        ..u8(0);
      expect(WenkuNative.debugParseShelfBytes(badUtf.bytes()), isNull);
    });
  });

  group('WenkuNative 详情页二进制解码', () {
    test('正常解码全部字段与标签列表', () {
      final got = WenkuNative.debugParseBookInfoBytes(_infoBin())!;
      expect(got.name, '书名');
      expect(got.author, '作者甲');
      expect(got.category, '电击文库');
      expect(got.status, '连载中');
      expect(got.lastUpdate, '2024-05-01');
      expect(got.wordCount, '12 万字');
      expect(got.intro, '第一段\n第二段');
      expect(got.cover, 'https://img.example/1s.jpg');
      expect(got.groupId, 123456789012);
      expect(got.tags, ['穿越', '😀']);
    });

    test('无封面/无分组/空标签合法', () {
      final got = WenkuNative.debugParseBookInfoBytes(
        _infoBin(cover: false, group: false, tags: const []),
      )!;
      expect(got.cover, isNull);
      expect(got.groupId, isNull);
      expect(got.tags, isEmpty);
    });

    test('畸形缓冲/非法 flag/尾字节/非法 UTF-8 返回 null', () {
      expect(WenkuNative.debugParseBookInfoBytes(Uint8List(0)), isNull);
      expect(
        WenkuNative.debugParseBookInfoBytes(Uint8List.fromList([0, 0, 0])),
        isNull,
      );

      final badCoverFlag = _Bin();
      for (final s in ['a', 'b', 'c', 'd', 'e', 'f', 'g']) {
        badCoverFlag.str(s);
      }
      badCoverFlag
        ..u8(2)
        ..u8(0)
        ..u32(0);
      expect(
        WenkuNative.debugParseBookInfoBytes(badCoverFlag.bytes()),
        isNull,
      );

      final badGroupFlag = _Bin();
      for (final s in ['a', 'b', 'c', 'd', 'e', 'f', 'g']) {
        badGroupFlag.str(s);
      }
      badGroupFlag
        ..u8(0)
        ..u8(3)
        ..u32(0);
      expect(
        WenkuNative.debugParseBookInfoBytes(badGroupFlag.bytes()),
        isNull,
      );

      final trailing = BytesBuilder()
        ..add(_infoBin())
        ..addByte(0);
      expect(
        WenkuNative.debugParseBookInfoBytes(trailing.toBytes()),
        isNull,
      );

      final badUtf = _Bin();
      for (final s in ['a', 'b', 'c', 'd', 'e', 'f', 'g']) {
        badUtf.str(s);
      }
      badUtf
        ..u8(0)
        ..u8(0)
        ..u32(1)
        ..u32(1)
        ..u8(0xff);
      expect(WenkuNative.debugParseBookInfoBytes(badUtf.bytes()), isNull);

      // tag_count 超过剩余长度下限
      final tooManyTags = _Bin();
      for (final s in ['a', 'b', 'c', 'd', 'e', 'f', 'g']) {
        tooManyTags.str(s);
      }
      tooManyTags
        ..u8(0)
        ..u8(0)
        ..u32(5);
      expect(
        WenkuNative.debugParseBookInfoBytes(tooManyTags.bytes()),
        isNull,
      );
    });
  });

  group('ManwaNative 参数清理与回落', () {
    const b64 =
        'ABEiM0RVZneImaq7zN3u/4asr5jGDnXouQqeWV8oVuFX+CNq3UOKdFs1JeQ/xLO3P'
        'tz+ZcYzk+SPkdQQ+i1K4E/tXpPkRxmJb7oIoBoDhmMzo1HnPFq1Aj/8n8UMJOsrgO'
        '9xA6QQiD3Qs/TUdUwQyZZyASC6aZvkiRsLnk96gL7NY2s8S6TU1+IzAcSHjN9pHj2'
        '8Vg45JktWwhntrFqSlc+JmMuzdSus32C3hiVQI8JVG1XaXIcNUNxBb8/2DO9K600t5'
        'FtXcFAlM36+LsXeOH9/5WLFBxpBszAo2yVYJq/xU7hps1wuSkECbWeofVel';
    final escapedB64 = b64.replaceAll('/', r'\/');

    test('非 Android 无原生库时 cleanParams 返回 null，解密回落 Dart 正常', () {
      expect(ManwaNative.cleanParams('<script>var params = "$escapedB64";</script>'), isNull);
      final data = decryptManwaChapterHtml(
        '<script>var params = "$escapedB64";</script>',
      );
      expect(data.title, '第1话 测试');
      expect(data.images.first, 'https://six.mhpic.net/a.webp');
      expect(data.noReferrer, isTrue);
    });

    test('debugParamsOverride 非空时直接采用原生清理结果', () {
      ManwaNative.debugParamsOverride = (html) {
        expect(html, 'RAW_MANWA');
        return b64;
      };
      final data = decryptManwaChapterHtml('RAW_MANWA');
      expect(data.title, '第1话 测试');
      expect(data.images.length, 4);

      ManwaNative.debugParamsOverride = (_) => '!!!!';
      expect(
        () => decryptManwaChapterHtml('<html><body>无参数</body></html>'),
        throwsA(
          isA<MangaException>().having(
            (e) => e.message,
            'message',
            '漫蛙章节参数不是合法 Base64',
          ),
        ),
      );
    });

    test('debugParamsOverride 返回 null 或抛异常时回落 Dart 原实现', () {
      ManwaNative.debugParamsOverride = (_) => null;
      final a = decryptManwaChapterHtml(
        '<script>var params = "$escapedB64";</script>',
      );
      expect(a.title, '第1话 测试');

      ManwaNative.debugParamsOverride = (_) => throw StateError('boom');
      final b = decryptManwaChapterHtml(
        '<script>var params = "$escapedB64";</script>',
      );
      expect(b.images, contains('https://six.mhpic.net/a.webp'));

      // 页面确实没有参数时保留 Dart 原文案。
      expect(
        () => decryptManwaChapterHtml('<html><body>nginx</body></html>'),
        throwsA(
          isA<MangaException>().having(
            (e) => e.message,
            'message',
            '漫蛙章节页没有找到图片参数，站点结构可能变了',
          ),
        ),
      );
    });
  });
}