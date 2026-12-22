/// Crossref 适配器（DOI 元数据库，1.5 亿条）。
///
/// 这里只做**检索**：Crossref 是登记机构，给的是书目元数据与 DOI，本身
/// 不托管 PDF。命中项拿到 DOI 之后，全文由 Sci-Hub 那条链路去解析 ——
/// 两个源互补，不重叠。
///
/// 为什么值得单独接一个源：arXiv 只覆盖预印本、标准电子书只覆盖公版书、
/// Libgen 覆盖盗版书刊，**正式出版的期刊论文 / 专著**在它们之间是个空洞。
/// Crossref 正好把这个洞补上：搜到 DOI 之后交给 Sci-Hub，或者用户自己拿
/// DOI 去别处取。
///
/// 实测可用端点：`api.crossref.org`（境内 200，无需 key）。带上
/// `mailto` 会进 polite pool（更快、更少限流），所以 [mailto] 是必填风格。
library;

import 'dart:convert';

import 'lit_models.dart';
import 'lit_net.dart';

class CrossrefSource {
  static const id = 'crossref';
  static const name = 'Crossref';

  static const api = 'https://api.crossref.org';

  /// polite pool 标识。没有它也能用，但会被降到公共池里限流。
  static const mailto = 'reader@moyue.app';

  Uri searchUri(String query, {int rows = 20}) => Uri.parse('$api/works')
      .replace(
        queryParameters: {
          'query.bibliographic': query,
          'rows': '$rows',
          'select':
              'DOI,title,author,issued,type,publisher,container-title,abstract,'
              'page,volume,issue,subject,URL',
          'mailto': mailto,
        },
      );

  Future<List<LitHit>> search(String query, {int rows = 20}) async {
    final res = await LitNet.getRetry(
      searchUri(query, rows: rows),
      headers: LitNet.baseHeaders()..['Accept'] = 'application/json',
      tries: 3,
      timeout: const Duration(seconds: 25),
    );
    if (!res.ok) throw LitNetException('Crossref 检索失败：HTTP ${res.status}');
    return parse(res.text);
  }

  static List<LitHit> parse(String source) {
    final Object? root;
    try {
      root = jsonDecode(source);
    } catch (_) {
      return const [];
    }
    if (root is! Map) return const [];
    final msg = root['message'];
    if (msg is! Map) return const [];
    final items = msg['items'];
    if (items is! List) return const [];

    final out = <LitHit>[];
    for (final raw in items) {
      if (raw is! Map) continue;
      final hit = _hitOf(raw);
      if (hit != null) out.add(hit);
    }
    return out;
  }

  static LitHit? _hitOf(Map raw) {
    final doi = (raw['DOI'] as String? ?? '').trim();
    if (doi.isEmpty) return null;

    final title = _first(raw['title']);
    if (title.isEmpty) return null;

    final author = _authors(raw['author']);
    final year = _yearOf(raw['issued']);
    final container = _first(raw['container-title']);
    final publisher = (raw['publisher'] as String? ?? '').trim();
    final type = (raw['type'] as String? ?? '').trim();

    // 摘要里带 JATS 标签（`<jats:p>`），剥成纯文本；没有就留空。
    final abstract = _stripTags(raw['abstract'] as String? ?? '');

    final bits = <String>[
      if (type.isNotEmpty) _typeName(type),
      if (container.isNotEmpty) container,
      if (publisher.isNotEmpty && publisher != container) publisher,
    ];
    // 类型 / 期刊 / 出版社拼成一句放在 publisher 里没意义（字段语义不同），
    // 只在简介尾部补一行「出处」，让详情页能看出这是什么文献。
    final provenance = bits.join(' · ');
    final desc = abstract.isEmpty
        ? provenance
        : (provenance.isEmpty ? abstract : '$abstract\n\n$provenance');

    return LitHit(
      source: CrossrefSource.id,
      id: doi,
      title: title,
      author: author,
      year: year,
      publisher: publisher,
      summary: desc,
      // 元数据条目本身没有文件；真正下载要靠 DOI 换全文。
      // 标成 pdf 是因为 Crossref 收录的绝大多数是文章，用户点下载时我们
      // 会走 Sci-Hub 拿 PDF —— 标成其它格式反而让「下载」按钮判定错。
      ext: 'pdf',
      size: '',
      pages: (raw['page'] as String? ?? '').trim(),
      detailUrl: 'https://doi.org/$doi',
      // 没有直链：下载统一交给 LitRepo 里的 DOI 解析。
      directUrl: null,
    );
  }

  static final RegExp _kWsRe = RegExp(r'\s+');
  static final RegExp _kTagRe = RegExp(r'<[^>]+>');

  static String _first(Object? v) {
    if (v is List) {
      for (final e in v) {
        if (e is String && e.trim().isNotEmpty) {
          return e.replaceAll(_kWsRe, ' ').trim();
        }
      }
      return '';
    }
    if (v is String) return v.replaceAll(_kWsRe, ' ').trim();
    return '';
  }

  static String _authors(Object? v) {
    if (v is! List) return '';
    final names = <String>[];
    for (final a in v) {
      if (a is! Map) continue;
      final given = (a['given'] as String? ?? '').trim();
      final family = (a['family'] as String? ?? '').trim();
      final name = '$given $family'.trim();
      if (name.isNotEmpty) names.add(name);
      if (names.length >= 6) break;
    }
    return names.join(', ');
  }

  static String _yearOf(Object? v) {
    if (v is! Map) return '';
    final parts = v['date-parts'];
    if (parts is! List || parts.isEmpty) return '';
    final first = parts.first;
    if (first is! List || first.isEmpty) return '';
    final y = first.first;
    return y is int ? '$y' : '';
  }

  static String _stripTags(String s) {
    if (s.isEmpty) return '';
    return s.replaceAll(_kTagRe, ' ').replaceAll(_kWsRe, ' ').trim();
  }

  static String _typeName(String t) {
    switch (t) {
      case 'journal-article':
        return '期刊论文';
      case 'journal-issue':
        return '期刊期号';
      case 'journal-volume':
        return '期刊卷';
      case 'book':
        return '专著';
      case 'edited-book':
        return '编著';
      case 'book-chapter':
        return '书章';
      case 'book-section':
        return '书章';
      case 'book-part':
        return '书章';
      case 'monograph':
        return '专著';
      case 'reference-book':
        return '工具书';
      case 'proceedings-article':
        return '会议论文';
      case 'proceedings':
        return '会议录';
      case 'dissertation':
        return '学位论文';
      case 'posted-content':
        return '预印本';
      case 'report':
        return '报告';
      case 'report-series':
        return '报告系列';
      case 'dataset':
        return '数据集';
      case 'standard':
        return '标准';
      case 'peer-review':
        return '同行评审';
      case 'other':
        return '其它';
      case 'component':
        return '组件';
      default:
        return t;
    }
  }
}
