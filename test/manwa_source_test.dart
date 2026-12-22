/// 批29 漫蛙漫画离线回归：AES-128-CBC 解密、章节参数还原、详情去重与按章节 id 排序。
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/sources/manwa_aes.dart';
import 'package:moyue_reader/manga/sources/manwa_comic_source.dart';
import 'package:moyue_reader/manga/sources/manwa_params.dart';
import 'package:moyue_reader/manga/sources/rule_comic_source.dart';

Uint8List _hex(String s) => Uint8List.fromList([
  for (var i = 0; i < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
]);

void main() {
  group('ManwaAes', () {
    test('AES-128-CBC 原始向量（NIST SP 800-38A）', () {
      final key = _hex('2b7e151628aed2a6abf7158809cf4f3c');
      final iv = _hex('000102030405060708090a0b0c0d0e0f');
      final ct = _hex('7649abac8119b246cee98e9b12e9197d');
      final pt = aes128CbcDecryptRaw(key, iv, ct);
      expect(
        pt.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        '6bc1bee22e409f96e93d7e117393172a',
      );
    });

    test('aes128CbcDecryptPkcs7 严格去填充（空明文/整块/坏填充）', () {
      final key = _hex('2b7e151628aed2a6abf7158809cf4f3c');
      final iv = _hex('000102030405060708090a0b0c0d0e0f');
      // 整块 0x10 填充 → 空明文（必须返回空数组，不是失败）。
      expect(
        aes128CbcDecryptPkcs7(
          key,
          iv,
          _hex('c84af0b613435d5d9182801a9bd9320b'),
        ),
        isEmpty,
      );
      // "hello" + 11×0x0b
      expect(
        String.fromCharCodes(
          aes128CbcDecryptPkcs7(
            key,
            iv,
            _hex('d8666ea8aad65cc08354b4bc43d4ff56'),
          ),
        ),
        'hello',
      );
      // 末 3 字节 0x03 0x03 0x02：填充长度合法但填充字节不一致，必须拒绝。
      expect(
        () => aes128CbcDecryptPkcs7(
          key,
          iv,
          _hex('5b4c58189b27cdd48a9a89d06890a251'),
        ),
        throwsFormatException,
      );
      // 末两字节 0x02 0x02 → 合法 2 字节填充，明文为 14×0x41。
      expect(
        aes128CbcDecryptPkcs7(
          key,
          iv,
          _hex('214d7609a4194d457c029bbd7166436a'),
        ),
        Uint8List.fromList(List<int>.filled(14, 0x41)),
      );
    });
  });

  group('ManwaParams', () {
    // 用固定密钥 + IV 00112233..eeff 加密章节 JSON 得到的夹具。
    const b64 =
        'ABEiM0RVZneImaq7zN3u/4asr5jGDnXouQqeWV8oVuFX+CNq3UOKdFs1JeQ/xLO3P'
        'tz+ZcYzk+SPkdQQ+i1K4E/tXpPkRxmJb7oIoBoDhmMzo1HnPFq1Aj/8n8UMJOsrgO'
        '9xA6QQiD3Qs/TUdUwQyZZyASC6aZvkiRsLnk96gL7NY2s8S6TU1+IzAcSHjN9pHj2'
        '8Vg45JktWwhntrFqSlc+JmMuzdSus32C3hiVQI8JVG1XaXIcNUNxBb8/2DO9K600t5'
        'FtXcFAlM36+LsXeOH9/5WLFBxpBszAo2yVYJq/xU7hps1wuSkECbWeofVel';
    const escapedB64 =
        'ABEiM0RVZneImaq7zN3u\\/4asr5jGDnXouQqeWV8oVuFX+CNq3UOKdFs1JeQ\\/xLO3P'
        'tz+ZcYzk+SPkdQQ+i1K4E\\/tXpPkRxmJb7oIoBoDhmMzo1HnPFq1Aj\\/8n8UMJOsrgO'
        '9xA6QQiD3Qs\\/TUdUwQyZZyASC6aZvkiRsLnk96gL7NY2s8S6TU1+IzAcSHjN9pHj2'
        '8Vg45JktWwhntrFqSlc+JmMuzdSus32C3hiVQI8JVG1XaXIcNUNxBb8\\/2DO9K600t5'
        'FtXcFAlM36+LsXeOH9\\/5WLFBxpBszAo2yVYJq\\/xU7hps1wuSkECbWeofVel';

    test('extractManwaParams 识别 var params 并解 JS 转义', () {
      final html = '<html><script>var params = "$escapedB64";</script></html>';
      final raw = extractManwaParams(html);
      expect(raw, isNotNull);
      final decoded = manwaUnescapeJsString(raw!);
      expect(decoded, b64);
    });

    test('decryptManwaChapterHtml 还原图片地址与元信息', () {
      final html =
          '<html><script>\nvar params = \'$escapedB64\';\n</script></html>';
      final data = decryptManwaChapterHtml(html);
      expect(data.title, '第1话 测试');
      expect(data.comicName, '测试漫画');
      expect(data.noReferrer, isTrue);
      expect(data.images, [
        'https://six.mhpic.net/a.webp',
        'https://www.manwamh5.com/rel/b.webp',
        'https://cdn.example/c.webp',
        'https://host.example/d.webp',
      ]);
    });

    test('缺少 params 时抛出解析异常', () {
      expect(
        () => decryptManwaChapterHtml('<html><body>nginx</body></html>'),
        throwsA(
          isA<MangaException>().having(
            (e) => e.kind,
            'kind',
            MangaErrorKind.parse,
          ),
        ),
      );
    });

    test('非合法 base64 时抛出解析异常', () {
      const html = '<script>var params = "!!!!";</script>';
      expect(
        () => decryptManwaChapterHtml(html),
        throwsA(isA<MangaException>()),
      );
    });
  });

  group('Manwa 详情解析', () {
    const html = '''
<html><body>
  <div class="de-info__box"><img src="https://tu.manwamh5.com/comic/kwyQJQRpbL.webp"></div>
  <div class="comics-detail__author">原子猫</div>
  <div class="comics-detail__desc">起开，这个魔法少女我来当</div>
  <div class="tag-list">连载</div>
  <div id="chapter-items">
    <div class="comics-chapters">
      <a class="comics-chapters__item" href="/kwyQJQRpbL/979903"><span>44 公告</span></a>
      <a class="comics-chapters__item" href="/kwyQJQRpbL/979860"><span>1 这下子真·我行我上了</span></a>
      <a class="comics-chapters__item" href="/kwyQJQRpbL/979903"><span>44 公告</span></a>
      <a class="comics-chapters__item" href="/kwyQJQRpbL/979861"><span>2 第二话</span></a>
    </div>
  </div>
</body></html>
''';

    test('选择器解析、去重并按章节 id 升序重排 index', () {
      final src = ManwaComicSource();
      final brief = MangaBrief(
        id: 'x',
        title: '起开，这个魔法少女我来当',
        cover: '',
        latest: '',
        sourceId: src.id,
        url: 'https://www.manwamh5.com/comic/kwyQJQRpbL',
      );
      final d = parseDetailHtml(html, src.rule, brief);
      expect(d.author, '原子猫');
      expect(d.intro, '起开，这个魔法少女我来当');
      expect(d.status, '连载');
      expect(d.brief.cover, 'https://tu.manwamh5.com/comic/kwyQJQRpbL.webp');
      expect(d.chapters.length, 3);

      final sorted = sortManwaChapters(d.chapters);
      expect(sorted.map((c) => c.index).toList(), [0, 1, 2]);
      expect(sorted[0].name, contains('1 这下子真'));
      expect(sorted[1].name, contains('2 第二话'));
      expect(sorted[2].name, contains('44 公告'));
      expect(
        decodeLink(sorted.last.id),
        'https://www.manwamh5.com/kwyQJQRpbL/979903',
      );
    });

    test('已有章节按数字排序，不依赖输入顺序', () {
      final chapters = [
        for (final cid in ['200', '10', '300', '20'])
          MangaChapter(
            id: encodeLink('https://www.manwamh5.com/comic/abc/$cid'),
            name: cid,
            url: 'manga:manwamh:x:$cid',
            index: 0,
          ),
      ];
      final sorted = sortManwaChapters(chapters);
      expect(sorted.map((c) => c.name).toList(), ['10', '20', '200', '300']);
      expect(sorted.map((c) => c.index).toList(), [0, 1, 2, 3]);
    });

    test('图片请求头带漫蛙 Referer，避免图床 403', () {
      final h = ManwaComicSource().imageHeaders(
        'https://six.mhpic.net/x.webp',
      );
      expect(h['Referer'], 'https://www.manwamh5.com/');
    });
  });
}
