/// AI 助手 · 会话历史导入 / 导出（ZIP）
///
/// 借鉴 `deepseek-ai/chat-demo` 的「历史导入导出（ZIP）」，但格式按本项目自定：
///
/// ```
/// moyue_ai_sessions_20261203_1620.zip
///   ├─ manifest.json          {app, version, exported_at, count}
///   └─ sessions/<id>.json     每条会话一份（与本地落盘同格式，可互相直接用）
/// ```
///
/// 兼容：导入时也接受「一个 sessions.json 数组」的宽松打包方式（别人手搓的包）。
/// 冲突：id 撞了会自动改新 id（内容不动），重复导入不会覆盖现有会话。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../../data/zip_native.dart' as zn;
import 'session.dart';

class ImportResult {
  final int imported;
  final int skipped;
  final List<String> titles;

  const ImportResult({
    required this.imported,
    required this.skipped,
    required this.titles,
  });

  String get message {
    if (imported == 0) {
      return skipped == 0 ? '这个压缩包里没有可导入的会话。' : '没有可导入的会话（跳过 $skipped 条）。';
    }
    final head = titles.take(3).join('、');
    final more = titles.length > 3 ? ' 等 ${titles.length} 条' : '';
    return '已导入 $imported 条会话：$head$more'
        '${skipped > 0 ? '（跳过 $skipped 条）' : ''}';
  }
}

class SessionTransfer {
  SessionTransfer._();

  static const appTag = 'moyue_reader/ai-sessions';
  static const formatVersion = 1;

  /// 打包一组会话为 ZIP 文件，写到 [outDir]（不存在会创建）。
  static Future<File> exportZip(
    List<AssistantSession> sessions, {
    required Directory outDir,
    String? appVersion,
    int? nowMs,
  }) async {
    if (!await outDir.exists()) await outDir.create(recursive: true);
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final archive = Archive();
    final nativeEntries = <zn.ZipEntry>[];
    final manifest = {
      'app': appTag,
      'format': formatVersion,
      'version': appVersion ?? '',
      'exported_at': ts,
      'count': sessions.length,
    };
    final mBytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(manifest),
    );
    archive.addFile(ArchiveFile('manifest.json', mBytes.length, mBytes));
    nativeEntries.add(zn.ZipEntry('manifest.json', Uint8List.fromList(mBytes)));
    for (final s in sessions) {
      final bytes = utf8.encode(jsonEncode(s.toJson()));
      archive.addFile(
        ArchiveFile('sessions/${s.id}.json', bytes.length, bytes),
      );
      nativeEntries.add(
        zn.ZipEntry('sessions/${s.id}.json', Uint8List.fromList(bytes)),
      );
    }
    // 原生优先（Rust miniz_oxide），失败回落纯 Dart archive。
    final zipped =
        zn.nativeZipBuild(nativeEntries) ?? ZipEncoder().encode(archive);
    if (zipped == null) {
      throw StateError('打包失败：ZIP 编码返回空');
    }
    final name = 'moyue_ai_sessions_${_stamp(ts)}.zip';
    final f = File('${outDir.path}/$name');
    await f.writeAsBytes(zipped, flush: true);
    return f;
  }

  /// 解析 ZIP，返回其中所有可导入会话的原始 Map。
  ///
  /// 只认两种结构：`sessions/*.json` 或多文件包里的 `sessions.json` 数组。
  static Future<List<Map<String, dynamic>>> readZip(File zip) async {
    final bytes = await zip.readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes, verify: false);
    final out = <Map<String, dynamic>>[];
    for (final entry in archive) {
      if (!entry.isFile) continue;
      final name = entry.name;
      final lower = name.toLowerCase();
      if (!lower.endsWith('.json')) continue;
      if (lower == 'manifest.json') continue;
      final raw = entry.content;
      if (raw is! List<int>) continue;
      String text;
      try {
        text = utf8.decode(raw, allowMalformed: true);
      } catch (_) {
        continue;
      }
      try {
        final j = jsonDecode(text);
        if (j is List) {
          // sessions.json 数组形态
          for (final e in j) {
            if (e is Map) out.add(Map<String, dynamic>.from(e));
          }
        } else if (j is Map) {
          final m = Map<String, dynamic>.from(j);
          // 跳过 manifest（即使改过名）
          if (m['app'] == appTag && m['count'] != null) continue;
          out.add(m);
        }
      } catch (_) {
        continue;
      }
    }
    return out;
  }

  static String _stamp(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}${two(d.month)}${two(d.day)}_'
        '${two(d.hour)}${two(d.minute)}';
  }
}
