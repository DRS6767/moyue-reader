import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data';

/// 逐页写 CBZ 的流式 ZIP 写入器（性能卡 D5）。
///
/// 以前的 CBZ 导出先把整本所有页读进内存（`List<List<int>>` / `ArchiveFile`
/// + 原生打包的整段输入缓冲 + 整包输出），500 页漫画的「原图 + 连续输入 +
/// 整包输出」会同时压在内存里。这里改成逐页写临时归档：
///  · 每页只持有当前页的原始字节与它的 deflate 结果，写完立刻释放；
///  · 标准 ZIP 结构（local header + deflate 数据 + central directory + EOCD），
///    文件名 UTF-8 标记、顺序与扩展名由调用方决定；
///  · [ZipVerify.verify] 在发布前重新打开临时文件核对 EOCD、中央目录、
///    每个 local header 的文件名 / CRC / 大小，全部对得上才允许 rename 发布。
///
/// 失败时调用方 `abort()` 删掉临时文件并回退旧的整包导出，不影响既有行为。
class CbzStreamWriter {
  CbzStreamWriter._(this.file, this._raf, this._dosTime, this._dosDate);

  final File file;
  RandomAccessFile? _raf;
  int _offset = 0;
  bool _closed = false;
  final List<_CentralEntry> _central = <_CentralEntry>[];
  final int _dosTime;
  final int _dosDate;

  static Future<CbzStreamWriter> open(File file) async {
    await file.parent.create(recursive: true);
    final raf = await file.open(mode: FileMode.write);
    final now = DateTime.now();
    final dosTime =
        (now.hour << 11) | (now.minute << 5) | (now.second ~/ 2);
    final dosDate =
        ((now.year - 1980).clamp(0, 127) << 9) | (now.month << 5) | now.day;
    return CbzStreamWriter._(file, raf, dosTime, dosDate);
  }

  int get entryCount => _central.length;

  /// 追加一页。写完后不保留 [bytes] 或压缩结果。
  Future<void> addPage(String name, List<int> bytes) async {
    final raf = _raf;
    if (raf == null || _closed) throw StateError('writer closed');
    final nameBytes = Uint8List.fromList(utf8.encode(name));
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final crc = crc32(data);
    // 已经是图片压缩格式，deflate 收益有限，但仍按老实现 level 6 压缩，
    // 保证产物与旧路径同口径（都是 method=8）。
    final compressed = Uint8List.fromList(
      ZLibEncoder(raw: true, level: 6).convert(data),
    );
    if (_central.length >= 0xFFFF) {
      throw StateError('too many zip entries');
    }
    final localOffset = _offset;
    final header = Uint8List(30 + nameBytes.length);
    final bd = ByteData.sublistView(header);
    bd.setUint32(0, 0x04034b50, Endian.little); // local file header
    bd.setUint16(4, 20, Endian.little); // version needed
    bd.setUint16(6, 0x0800, Endian.little); // UTF-8 name flag
    bd.setUint16(8, 8, Endian.little); // deflate
    bd.setUint16(10, _dosTime, Endian.little);
    bd.setUint16(12, _dosDate, Endian.little);
    bd.setUint32(14, crc, Endian.little);
    bd.setUint32(18, compressed.length, Endian.little);
    bd.setUint32(22, data.length, Endian.little);
    bd.setUint16(26, nameBytes.length, Endian.little);
    bd.setUint16(28, 0, Endian.little); // extra len
    header.setRange(30, 30 + nameBytes.length, nameBytes);
    await raf.writeFrom(header);
    await raf.writeFrom(compressed);
    _offset += header.length + compressed.length;
    _central.add(
      _CentralEntry(
        name: name,
        nameBytes: nameBytes,
        crc: crc,
        compressedSize: compressed.length,
        uncompressedSize: data.length,
        localOffset: localOffset,
        method: 8,
      ),
    );
  }

  /// 写中央目录 + EOCD 并关闭文件。
  Future<void> finish() async {
    final raf = _raf;
    if (raf == null || _closed) return;
    _closed = true;
    final cdStart = _offset;
    for (final e in _central) {
      final h = Uint8List(46 + e.nameBytes.length);
      final bd = ByteData.sublistView(h);
      bd.setUint32(0, 0x02014b50, Endian.little); // central dir header
      bd.setUint16(4, 20, Endian.little); // version made by
      bd.setUint16(6, 20, Endian.little); // version needed
      bd.setUint16(8, 0x0800, Endian.little); // UTF-8
      bd.setUint16(10, e.method, Endian.little);
      bd.setUint16(12, _dosTime, Endian.little);
      bd.setUint16(14, _dosDate, Endian.little);
      bd.setUint32(16, e.crc, Endian.little);
      bd.setUint32(20, e.compressedSize, Endian.little);
      bd.setUint32(24, e.uncompressedSize, Endian.little);
      bd.setUint16(28, e.nameBytes.length, Endian.little);
      bd.setUint16(30, 0, Endian.little); // extra len
      bd.setUint16(32, 0, Endian.little); // comment len
      bd.setUint16(34, 0, Endian.little); // disk number start
      bd.setUint16(36, 0, Endian.little); // internal attr
      bd.setUint32(38, 0, Endian.little); // external attr
      bd.setUint32(42, e.localOffset, Endian.little);
      h.setRange(46, 46 + e.nameBytes.length, e.nameBytes);
      await raf.writeFrom(h);
      _offset += h.length;
    }
    final cdSize = _offset - cdStart;
    final eocd = Uint8List(22);
    final eb = ByteData.sublistView(eocd);
    eb.setUint32(0, 0x06054b50, Endian.little); // EOCD
    eb.setUint16(4, 0, Endian.little); // this disk
    eb.setUint16(6, 0, Endian.little); // cd start disk
    eb.setUint16(8, _central.length, Endian.little);
    eb.setUint16(10, _central.length, Endian.little);
    eb.setUint32(12, cdSize, Endian.little);
    eb.setUint32(16, cdStart, Endian.little);
    eb.setUint16(20, 0, Endian.little); // comment len
    await raf.writeFrom(eocd);
    _offset += eocd.length;
    await raf.flush();
    await raf.close();
    _raf = null;
  }

  /// 放弃这次写入并删掉临时文件。
  Future<void> abort() async {
    final raf = _raf;
    _raf = null;
    _closed = true;
    try {
      await raf?.close();
    } catch (_) {}
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  }

class _CentralEntry {
  _CentralEntry({
    required this.name,
    required this.nameBytes,
    required this.crc,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localOffset,
    required this.method,
  });

  final String name;
  final Uint8List nameBytes;
  final int crc;
  final int compressedSize;
  final int uncompressedSize;
  final int localOffset;
  final int method;
}

/// 发布前的临时归档校验：EOCD、中央目录、每个 local header 的文件名 /
/// CRC / 大小都要和写入时记录的一致，否则不允许发布。
class ZipVerify {
  ZipVerify._();

  static Future<bool> verify(File file, {required List<String> expectedNames}) async {
    RandomAccessFile? raf;
    try {
      raf = await file.open(mode: FileMode.read);
      final length = await raf.length();
      if (length < 22) return false;
      await raf.setPosition(length - 22);
      final tail = await raf.read(22);
      final tb = ByteData.sublistView(tail);
      if (tb.getUint32(0, Endian.little) != 0x06054b50) return false;
      final total = tb.getUint16(10, Endian.little);
      final cdSize = tb.getUint32(12, Endian.little);
      final cdOffset = tb.getUint32(16, Endian.little);
      if (total != expectedNames.length) return false;
      if (cdOffset + cdSize > length - 22) return false;

      await raf.setPosition(cdOffset);
      for (final expected in expectedNames) {
        final h = await raf.read(46);
        if (h.length != 46) return false;
        final hb = ByteData.sublistView(h);
        if (hb.getUint32(0, Endian.little) != 0x02014b50) return false;
        final crc = hb.getUint32(16, Endian.little);
        final csize = hb.getUint32(20, Endian.little);
        final usize = hb.getUint32(24, Endian.little);
        final nameLen = hb.getUint16(28, Endian.little);
        final extraLen = hb.getUint16(30, Endian.little);
        final commentLen = hb.getUint16(32, Endian.little);
        final localOffset = hb.getUint32(42, Endian.little);
        final nameBytes = await raf.read(nameLen);
        if (nameBytes.length != nameLen) return false;
        final name = Uri.decodeComponent(
          nameBytes.map((b) => '%${b.toRadixString(16).padLeft(2, '0')}').join(),
        );
        if (name != expected) return false;
        if (extraLen + commentLen > 0) {
          await raf.setPosition(await raf.position() + extraLen + commentLen);
        }
        // 核对 local header
        final save = await raf.position();
        await raf.setPosition(localOffset);
        final lh = await raf.read(30);
        if (lh.length != 30) return false;
        final lb = ByteData.sublistView(lh);
        if (lb.getUint32(0, Endian.little) != 0x04034b50) return false;
        if (lb.getUint32(14, Endian.little) != crc) return false;
        if (lb.getUint32(18, Endian.little) != csize) return false;
        if (lb.getUint32(22, Endian.little) != usize) return false;
        final lNameLen = lb.getUint16(26, Endian.little);
        final lExtra = lb.getUint16(28, Endian.little);
        if (lNameLen != nameLen) return false;
        final lNameBytes = await raf.read(lNameLen);
        if (lNameBytes.length != nameLen) return false;
        for (var i = 0; i < nameLen; i++) {
          if (lNameBytes[i] != nameBytes[i]) return false;
        }
        // 数据区必须完整落在 EOCD 之前
        if (localOffset + 30 + lNameLen + lExtra + csize > cdOffset) return false;
        await raf.setPosition(save);
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      try {
        await raf?.close();
      } catch (_) {}
    }
  }
}

List<int>? _crcTable;

int _crc32TableAt(int i) => (_crcTable ??= _buildCrcTable())[i];

List<int> _buildCrcTable() {
  final t = List<int>.filled(256, 0);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    t[n] = c;
  }
  return t;
}

/// 标准 CRC32（IEEE 802.3），ZIP 用的就是它。
int crc32(List<int> data) {
  var c = 0xFFFFFFFF;
  for (final b in data) {
    c = _crc32TableAt((c ^ b) & 0xFF) ^ (c >>> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}