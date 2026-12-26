import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/importer.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_bin.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/data/textdecode_native.dart' as tdn;

BookSource _sample({
  String name = '样例源',
  String url = 'https://example.com',
  String? selectedMirror,
}) => BookSource(
  name: name,
  url: url,
  group: '分组A',
  comment: '注释😀',
  enabled: true,
  type: MediaKind.comic,
  searchUrl: '/s?q=%s',
  searchPreUrl: '/pre',
  ruleSearch: {'bookList': '.item', 'name': 'h3 a', 'empty': ''},
  ruleBookInfo: {'name': 'h1'},
  ruleToc: {'chapterList': '#list a'},
  ruleContent: {'content': '#content'},
  cleanTxt: r'\s+',
  cleanTag: 'script',
  paragraphTag: 'p',
  paragraphTagClosed: true,
  jsLib: 'function x(){}',
  tocUrl: '/toc/%s',
  catalogSearch: true,
  tocIdPattern: r'/book/(\d+)',
  needsLogin: true,
  optionalLogin: true,
  loginUrl: '/login',
  userAgent: 'UA/1.0',
  goSite: 'sfacg',
  mirrorUrls: ['https://m1.example.com', 'https://m2.example.com'],
  selectedMirror: selectedMirror,
  retiredAt: 1700000000,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('批 124 TXT 解码清洗', () {
    test('纯 Dart 兜底清洗：CRLF / 孤立 CR / BOM 与 Rust 口径一致', () {
      const raw = '\uFEFF第一段\r\n第二段\r第三段\n\uFEFF第四段\r\r\n第五段\r';
      expect(cleanImportedText(raw), '第一段\n第二段\n第三段\n第四段\n\n第五段\n');
      expect(cleanImportedText('无特殊字符'), '无特殊字符');
      expect(cleanImportedText('\uFEFF'), '');
      expect(cleanImportedText('\uF000\uF8FF中'), '\uF000\uF8FF中');
    });

    test('decodeImportText 回落路径：UTF-8 BOM + CRLF 导入正文', () {
      final bytes = Uint8List.fromList([
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('第一章 起点\r\n正文第一行\r\n正文第二行\r'),
      ]);
      expect(decodeImportText(bytes), '第一章 起点\n正文第一行\n正文第二行\n');
    });

    test('decodeImportText 与 decodeText + cleanImportedText 逐字符一致', () {
      final samples = <List<int>>[
        utf8.encode('A\r\nB\rC\uFEFFD'),
        gbk.encode('中文测试\r\n第二行\r'),
        [
          0xFF,
          0xFE,
          ...'小端\r\n'.codeUnits.expand((c) => [c & 0xFF, c >> 8]),
        ],
        [],
      ];
      for (final bytes in samples) {
        expect(
          decodeImportText(bytes),
          cleanImportedText(decodeText(bytes)),
          reason: '$bytes',
        );
      }
    });

    test('非 Android 环境原生解码清洗返回 null（走 Dart 回落）', () {
      expect(tdn.decodeNativeReady, isFalse);
      expect(tdn.nativeDecodeCleanText(utf8.encode('a\r\nb')), isNull);
    });
  });

  group('批 124 书源二进制索引', () {
    test('编解码往返：全部字段、空值、Unicode、布尔与枚举保持一致', () {
      final a = _sample(selectedMirror: 'https://m2.example.com');
      final b = _sample(
        name: '普通源',
        url: 'https://plain.example.com',
        selectedMirror: null,
      );
      final c = BookSource(
        name: '',
        url: 'https://empty.example.com',
        type: MediaKind.audio,
        enabled: false,
        retiredAt: -7,
      );
      final bytes = encodeSourcesBin([a, b, c]);
      final got = decodeSourcesBin(bytes);
      expect(got, isNotNull);
      expect(got!.length, 3);
      expect(sourcesBinEqual(a, got[0]), isTrue);
      expect(sourcesBinEqual(b, got[1]), isTrue);
      expect(sourcesBinEqual(c, got[2]), isTrue);
      expect(got[1].selectedMirror, isNull);
      expect(got[2].retiredAt, -7);
      expect(got[2].type, MediaKind.audio);
    });

    test('assets/sources_bin.bin 与 6 个 JSON 包预编译结果逐条一致', () {
      final sources = <BookSource>[];
      final seen = <String>{};
      for (final pack in const [
        'assets/sources.json',
        'assets/sources_extra.json',
        'assets/sources_live.json',
        'assets/sources_pool.json',
        'assets/sources_fresh.json',
        'assets/sources_pack.json',
      ]) {
        final list = jsonDecode(File(pack).readAsStringSync()) as List;
        for (final j in list) {
          final src = BookSource.fromJson(j as Map<String, dynamic>);
          if (src.url.isEmpty || !seen.add(src.url)) continue;
          sources.add(src);
        }
      }
      final bin = File('assets/sources_bin.bin').readAsBytesSync();
      final decoded = decodeSourcesBin(bin);
      expect(decoded, isNotNull);
      expect(decoded!.length, sources.length);
      for (var i = 0; i < sources.length; i++) {
        expect(
          sourcesBinEqual(sources[i], decoded[i]),
          isTrue,
          reason: '第 $i 条不一致：${sources[i].url}',
        );
      }
    });

    test('损坏数据全部安全返回 null', () {
      final good = encodeSourcesBin([_sample()]);
      expect(decodeSourcesBin(good), isNotNull);

      Uint8List copy() => Uint8List.fromList(good);

      final badMagic = copy()..[0] = 0x00;
      expect(decodeSourcesBin(badMagic), isNull);

      final badVer = copy()..[4] = 99;
      expect(decodeSourcesBin(badVer), isNull);

      expect(decodeSourcesBin(Uint8List(0)), isNull);
      expect(decodeSourcesBin(Uint8List(15)), isNull);
      expect(
        decodeSourcesBin(Uint8List.sublistView(good, 0, good.length - 1)),
        isNull,
      );
      expect(decodeSourcesBin(Uint8List.fromList([...good, 0])), isNull);

      // 字符串表第一项是空串（len=0），第二项是 name；改坏其 UTF-8 字节
      final badUtf8 = copy()..[24] = 0xFF;
      expect(decodeSourcesBin(badUtf8), isNull);

      // 改坏记录区里的字符串下标（最后一个 u32 是 ruleContent 末条 value id）
      final badId = copy();
      badId[badId.length - 4] = 0xFF;
      badId[badId.length - 3] = 0xFF;
      badId[badId.length - 2] = 0xFF;
      badId[badId.length - 1] = 0x7F;
      expect(decodeSourcesBin(badId), isNull);

      // 篡改记录尾部计数为超大值（截断/越界保护）
      final badCount = copy();
      for (var i = badCount.length - 8; i < badCount.length - 4; i++) {
        badCount[i] = 0x7F;
      }
      expect(decodeSourcesBin(badCount), isNull);
    });

    test('SourceRepo.init 走预编译二进制路径（资产可加载且条数完整）', () async {
      final data = await rootBundle.load(SourceRepo.kSourcesBinAsset);
      expect(data.lengthInBytes, greaterThan(16));
      final decoded = decodeSourcesBin(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      expect(decoded, isNotNull);
      // 书源包会随导入扩充；完整性与逐条一致由上面的 JSON 对比测试保证，
      // 这里只兜底资产确实装进了完整的一大批（不再写死会过期的具体条数）。
      expect(decoded!.length, greaterThan(900));

      final dir = Directory.systemTemp.createTempSync('batch124_repo_');
      try {
        final repo = SourceRepo();
        await repo.init(dir);
        expect(repo.all.length, decoded.length);
        expect(repo.all.first.url, decoded.first.url);
        expect(repo.all.last.url, decoded.last.url);
        expect(repo.builtinUrls.length, decoded.length);
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });
}
