// 文献源解析回归：全部对着真实抓下来的页面/响应跑，不用手写假数据。
//
// 样本来源（2026-11-19，境内无代理直连抓取）：
// - libgen_search.html：`libgen.bz/index.php?req=deep+learning&view=simple`
// - libgen_ads.html：`libgen.bz/ads.php?md5=75cad1...`
// - scihub_doi.html：`sci-hub.st/10.1126/science.169.3946.635`
// - se_search.html：`standardebooks.org/ebooks?query=jack+london`
// - arxiv.xml：`export.arxiv.org/api/query?search_query=all:electron`
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/lit/arxiv_source.dart';
import 'package:moyue_reader/lit/lit_models.dart';
import 'package:moyue_reader/lit/lit_repo.dart';
import 'package:moyue_reader/lit/libgen_source.dart';
import 'package:moyue_reader/lit/scihub_source.dart';
import 'package:moyue_reader/lit/standard_ebooks_source.dart';

String _fixture(String name) =>
    File('test/fixtures/lit/$name').readAsStringSync();

void main() {
  group('Libgen', () {
    test('检索页解析出真实的 25 条结果', () {
      final hits = LibgenSource.parseSearch(_fixture('libgen_search.html'));
      expect(hits.length, 25);
      final first = hits.first;
      expect(first.source, 'libgen');
      expect(first.id, '75cad1d01cc5e88cb5f1a406ce44ae8d');
      expect(first.title, contains('Deep Learning in Spanish'));
      expect(first.author, 'Rudolph Russell');
      expect(first.year, '2018');
      expect(first.ext, 'pdf');
      expect(first.size, '1 MB');
      // 标题里的换行必须被压平，否则列表行高会跳。
      expect(first.title.contains('\n'), isFalse);
    });

    test('ads.php 里取得下载票据', () {
      final rel = LibgenSource.parseDownloadPath(_fixture('libgen_ads.html'));
      expect(rel, 'get.php?md5=75cad1d01cc5e88cb5f1a406ce44ae8d&key=E9G6WE32DH7V8ENN');
    });

    test('CDN 直链降级成明文，只对自家存储域生效', () {
      final cdn = LibgenSource.forcePlainHttp(
        Uri.parse('https://cdn5.booksdl.lc/get.php?md5=abc'),
      );
      expect(cdn.scheme, 'http');
      expect(cdn.host, 'cdn5.booksdl.lc');
      expect(cdn.query, 'md5=abc');

      final other = LibgenSource.forcePlainHttp(
        Uri.parse('https://standardebooks.org/a.epub'),
      );
      expect(other.scheme, 'https');
    });
  });

  group('Sci-Hub', () {
    test('从落地页取 PDF 地址（相对路径拼成绝对）', () {
      final url = SciHubSource.parsePdfUrl(
        _fixture('scihub_doi.html'),
        'https://sci-net.xyz',
      );
      expect(
        url,
        'https://sci-net.xyz/storage/2024/2282/1f1eae65d5a08e9cf00af001ec218f2b/frank1970.pdf',
      );
    });

    test('标题与年份从 <title> 里拆出来', () {
      final meta = SciHubSource.parseMeta(_fixture('scihub_doi.html'));
      expect(meta.title, 'The Structure of Ordinary Water');
      expect(meta.year, '1970');
    });

    test('DOI 识别：纯 DOI / doi.org / doi: 前缀都认，普通词不认', () {
      expect(SciHubSource.doiOf('10.1038/nature14539'), '10.1038/nature14539');
      expect(
        SciHubSource.doiOf('https://doi.org/10.1126/science.169.3946.635'),
        '10.1126/science.169.3946.635',
      );
      expect(SciHubSource.doiOf('doi: 10.1000/xyz123.'), '10.1000/xyz123');
      expect(SciHubSource.doiOf('deep learning'), isNull);
    });
  });

  group('标准电子书', () {
    test('检索页解析出条目与 EPUB 直链', () {
      final hits = StandardEbooksSource.parseSearch(_fixture('se_search.html'));
      expect(hits, isNotEmpty);
      final first = hits.first;
      expect(first.source, 'se');
      expect(first.ext, 'epub');
      expect(first.id.contains('/'), isTrue);
      expect(first.directUrl, endsWith('.epub?source=download'));
      // 同一本书在页面里出现两次（封面 + 标题），必须去重。
      final ids = hits.map((h) => h.id).toList();
      expect(ids.length, ids.toSet().length);
      expect(hits.any((h) => h.title.contains('The Call of the Wild')), isTrue);
    });
  });

  group('arXiv', () {
    test('Atom 解析出条目、作者与 pdf 直链', () {
      final hits = ArxivSource.parseFeed(_fixture('arxiv.xml'));
      expect(hits.length, 2);
      final first = hits.first;
      expect(first.source, 'arxiv');
      expect(first.id, 'cond-mat/0011267v1');
      expect(first.title, isNotEmpty);
      expect(first.author, isNotEmpty);
      expect(first.directUrl, contains('arxiv.org/pdf/'));
      expect(first.year.length, 4);
    });

    test('Atom 里的摘要被带出来（详情页简介靠它）', () {
      final hits = ArxivSource.parseFeed(_fixture('arxiv.xml'));
      expect(hits.first.summary, isNotEmpty);
      expect(hits.first.summary.contains('\n'), isFalse);
    });
  });

  group('详情页简介', () {
    test('标准电子书 #description 取到正文，募捐话术被丢掉', () {
      final text = LitRepo.parseSeDescription(_fixture('se_book.html'));
      expect(text, isNotEmpty);
      expect(text.toLowerCase(), isNot(contains('donation')));
      expect(text.toLowerCase(), isNot(contains('support our efforts')));
      expect(text.length, greaterThan(80));
    });
  });

  group('格式映射', () {
    test('PDF / EPUB / CAJ 都给出正确的 MIME', () {
      expect(litMimeOf('pdf'), 'application/pdf');
      expect(litMimeOf('EPUB'), 'application/epub+zip');
      expect(litMimeOf('caj'), 'application/caj');
      expect(litMimeOf('weird'), 'application/octet-stream');
    });
  });
}
