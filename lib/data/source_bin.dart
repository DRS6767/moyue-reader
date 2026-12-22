/// 内置书源二进制索引的编解码（由 `tool/build_sources_bin.dart` 生成）。
///
/// 布局（全部小端）：
///   `MSRC` | u32 version=1 | u32 stringCount | u32 sourceCount
///   stringCount × [u32 byteLen + UTF-8 bytes]（0 号固定空串）
///   sourceCount × [15×u32 字符串下标 | u8 enabled/paragraphTagClosed/
///     catalogSearch/needsLogin/optionalLogin | u8 type | i32 retiredAt |
///     u8 hasSelectedMirror [+ u32] | u32 mirrorCount + ids |
///     4 × [u32 mapCount + mapCount × (u32 keyId + u32 valueId)]]
///
/// 解码任何越界、非法下标、坏 UTF-8、尾随字节都返回 null，由
/// `SourceRepo` 回落原来的 6 个 JSON 包路径。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'models.dart';

const List<int> _magic = [0x4d, 0x53, 0x52, 0x43]; // MSRC
const int sourcesBinVersion = 1;

Uint8List encodeSourcesBin(List<BookSource> sources) {
  final ids = <String, int>{'': 0};
  final strings = <String>[''];

  int sid(String s) {
    final hit = ids[s];
    if (hit != null) return hit;
    final id = strings.length;
    ids[s] = id;
    strings.add(s);
    return id;
  }

  for (final s in sources) {
    for (final text in [
      s.name,
      s.url,
      s.group,
      s.comment,
      s.searchUrl,
      s.searchPreUrl,
      s.cleanTxt,
      s.cleanTag,
      s.paragraphTag,
      s.jsLib,
      s.tocUrl,
      s.tocIdPattern,
      s.loginUrl,
      s.userAgent,
      s.goSite,
    ]) {
      sid(text);
    }
    final sel = s.selectedMirror;
    if (sel != null) sid(sel);
    for (final m in s.mirrorUrls) {
      sid(m);
    }
    for (final map in [
      s.ruleSearch,
      s.ruleBookInfo,
      s.ruleToc,
      s.ruleContent,
    ]) {
      for (final e in map.entries) {
        sid(e.key);
        sid(e.value);
      }
    }
  }

  final out = BytesBuilder(copy: false);
  void u8(int v) => out.addByte(v);
  void u32(int v) {
    final b = ByteData(4)..setUint32(0, v, Endian.little);
    out.add(b.buffer.asUint8List());
  }

  void i32(int v) {
    final b = ByteData(4)..setInt32(0, v, Endian.little);
    out.add(b.buffer.asUint8List());
  }

  out.add(_magic);
  u32(sourcesBinVersion);
  u32(strings.length);
  u32(sources.length);
  for (final s in strings) {
    final bytes = utf8.encode(s);
    u32(bytes.length);
    out.add(bytes);
  }

  for (final s in sources) {
    for (final text in [
      s.name,
      s.url,
      s.group,
      s.comment,
      s.searchUrl,
      s.searchPreUrl,
      s.cleanTxt,
      s.cleanTag,
      s.paragraphTag,
      s.jsLib,
      s.tocUrl,
      s.tocIdPattern,
      s.loginUrl,
      s.userAgent,
      s.goSite,
    ]) {
      u32(ids[text]!);
    }
    u8(s.enabled ? 1 : 0);
    u8(s.paragraphTagClosed ? 1 : 0);
    u8(s.catalogSearch ? 1 : 0);
    u8(s.needsLogin ? 1 : 0);
    u8(s.optionalLogin ? 1 : 0);
    u8(s.type.index);
    i32(s.retiredAt);
    final sel = s.selectedMirror;
    if (sel == null) {
      u8(0);
    } else {
      u8(1);
      u32(ids[sel]!);
    }
    u32(s.mirrorUrls.length);
    for (final m in s.mirrorUrls) {
      u32(ids[m]!);
    }
    for (final map in [
      s.ruleSearch,
      s.ruleBookInfo,
      s.ruleToc,
      s.ruleContent,
    ]) {
      u32(map.length);
      for (final e in map.entries) {
        u32(ids[e.key]!);
        u32(ids[e.value]!);
      }
    }
  }
  return out.toBytes();
}

class _Reader {
  _Reader(this.bytes) : data = ByteData.sublistView(bytes);
  final Uint8List bytes;
  final ByteData data;
  int pos = 0;

  int get remaining => bytes.length - pos;

  int u8() {
    if (remaining < 1) throw const FormatException('sources_bin 截断');
    return data.getUint8(pos++);
  }

  int u32() {
    if (remaining < 4) throw const FormatException('sources_bin 截断');
    final v = data.getUint32(pos, Endian.little);
    pos += 4;
    return v;
  }

  int i32() {
    if (remaining < 4) throw const FormatException('sources_bin 截断');
    final v = data.getInt32(pos, Endian.little);
    pos += 4;
    return v;
  }
}

List<BookSource>? decodeSourcesBin(Uint8List bytes) {
  try {
    if (bytes.length < 16) return null;
    for (var i = 0; i < 4; i++) {
      if (bytes[i] != _magic[i]) return null;
    }
    final r = _Reader(bytes)..pos = 4;
    if (r.u32() != sourcesBinVersion) return null;
    final nStr = r.u32();
    final nSrc = r.u32();
    if (nStr == 0 || nStr > 1 << 20 || nSrc > 1 << 20) return null;

    final strings = List<String>.filled(nStr, '');
    for (var i = 0; i < nStr; i++) {
      final len = r.u32();
      if (len > r.remaining) return null;
      strings[i] = utf8.decode(
        Uint8List.sublistView(bytes, r.pos, r.pos + len),
      );
      r.pos += len;
    }

    String strId() {
      final id = r.u32();
      if (id >= nStr) throw const FormatException('sources_bin 字符串下标越界');
      return strings[id];
    }

    Map<String, String> strMap() {
      final n = r.u32();
      if (n > r.remaining ~/ 8) {
        throw const FormatException('sources_bin map 长度越界');
      }
      final map = <String, String>{};
      for (var i = 0; i < n; i++) {
        final k = strId();
        final v = strId();
        map[k] = v;
      }
      return map;
    }

    final out = <BookSource>[];
    for (var i = 0; i < nSrc; i++) {
      final name = strId();
      final url = strId();
      final group = strId();
      final comment = strId();
      final searchUrl = strId();
      final searchPreUrl = strId();
      final cleanTxt = strId();
      final cleanTag = strId();
      final paragraphTag = strId();
      final jsLib = strId();
      final tocUrl = strId();
      final tocIdPattern = strId();
      final loginUrl = strId();
      final userAgent = strId();
      final goSite = strId();

      final enabled = r.u8();
      final paragraphTagClosed = r.u8();
      final catalogSearch = r.u8();
      final needsLogin = r.u8();
      final optionalLogin = r.u8();
      if (enabled > 1 ||
          paragraphTagClosed > 1 ||
          catalogSearch > 1 ||
          needsLogin > 1 ||
          optionalLogin > 1) {
        return null;
      }
      final typeIndex = r.u8();
      if (typeIndex >= MediaKind.values.length) return null;
      final retiredAt = r.i32();

      final hasSel = r.u8();
      if (hasSel > 1) return null;
      final selectedMirror = hasSel == 1 ? strId() : null;

      final nM = r.u32();
      if (nM > r.remaining ~/ 4) {
        throw const FormatException('sources_bin 镜像长度越界');
      }
      final mirrors = <String>[];
      for (var k = 0; k < nM; k++) {
        mirrors.add(strId());
      }
      final rs = strMap();
      final rb = strMap();
      final rt = strMap();
      final rc = strMap();

      out.add(
        BookSource(
          name: name,
          url: url,
          group: group,
          comment: comment,
          enabled: enabled == 1,
          type: MediaKind.values[typeIndex],
          searchUrl: searchUrl,
          searchPreUrl: searchPreUrl,
          ruleSearch: rs,
          ruleBookInfo: rb,
          ruleToc: rt,
          ruleContent: rc,
          cleanTxt: cleanTxt,
          cleanTag: cleanTag,
          paragraphTag: paragraphTag,
          paragraphTagClosed: paragraphTagClosed == 1,
          jsLib: jsLib,
          tocUrl: tocUrl,
          catalogSearch: catalogSearch == 1,
          tocIdPattern: tocIdPattern,
          needsLogin: needsLogin == 1,
          optionalLogin: optionalLogin == 1,
          loginUrl: loginUrl,
          userAgent: userAgent,
          goSite: goSite,
          mirrorUrls: mirrors,
          selectedMirror: selectedMirror,
          retiredAt: retiredAt,
        ),
      );
    }
    if (r.pos != bytes.length) return null;
    return out;
  } catch (_) {
    return null;
  }
}

/// 仅离线生成器自检与单测使用：逐字段比较两条书源是否完全一致。
bool sourcesBinEqual(BookSource a, BookSource b) {
  bool mapEq(Map<String, String> x, Map<String, String> y) {
    if (x.length != y.length) return false;
    for (final e in x.entries) {
      if (y[e.key] != e.value) return false;
    }
    return true;
  }

  if (a.name != b.name ||
      a.url != b.url ||
      a.group != b.group ||
      a.comment != b.comment ||
      a.enabled != b.enabled ||
      a.type != b.type ||
      a.searchUrl != b.searchUrl ||
      a.searchPreUrl != b.searchPreUrl ||
      a.cleanTxt != b.cleanTxt ||
      a.cleanTag != b.cleanTag ||
      a.paragraphTag != b.paragraphTag ||
      a.paragraphTagClosed != b.paragraphTagClosed ||
      a.jsLib != b.jsLib ||
      a.tocUrl != b.tocUrl ||
      a.catalogSearch != b.catalogSearch ||
      a.tocIdPattern != b.tocIdPattern ||
      a.needsLogin != b.needsLogin ||
      a.optionalLogin != b.optionalLogin ||
      a.loginUrl != b.loginUrl ||
      a.userAgent != b.userAgent ||
      a.goSite != b.goSite ||
      a.selectedMirror != b.selectedMirror ||
      a.retiredAt != b.retiredAt ||
      a.mirrorUrls.length != b.mirrorUrls.length) {
    return false;
  }
  for (var i = 0; i < a.mirrorUrls.length; i++) {
    if (a.mirrorUrls[i] != b.mirrorUrls[i]) return false;
  }
  return mapEq(a.ruleSearch, b.ruleSearch) &&
      mapEq(a.ruleBookInfo, b.ruleBookInfo) &&
      mapEq(a.ruleToc, b.ruleToc) &&
      mapEq(a.ruleContent, b.ruleContent);
}
