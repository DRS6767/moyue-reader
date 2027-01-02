/// AI 助手 · 多档案配置存储
///
/// 落盘 `<files>/assistant/profiles.json`，与项目其它数据同根目录。
/// 结构与旧 `AiConfigStore` 一致：ChangeNotifier + dart:io 直写 json，
/// 不引 shared_preferences。
///
/// ⚠️ 密钥只写本地文件，代码里**没有任何网络上报路径**。UI 明确提示用户。
library;

import '../../core/recent_deletes.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/atomic_io.dart';
import 'free_sources.dart';
import 'profile.dart';

class ProfileStore extends ChangeNotifier {
  ProfileStore._();
  static final ProfileStore instance = ProfileStore._();

  final List<AiProfile> _profiles = [];
  String? _activeId;
  File? _file;
  bool _loaded = false;

  List<AiProfile> get profiles => List.unmodifiable(_profiles);
  bool get loaded => _loaded;

  AiProfile? get active {
    if (_profiles.isEmpty) return null;
    final id = _activeId;
    if (id == null) return _profiles.first;
    return _profiles.firstWhere(
      (p) => p.id == id,
      orElse: () => _profiles.first,
    );
  }

  String? get activeId => active?.id;

  Future<void> load(Directory baseDir) async {
    if (_loaded) return;
    final dir = Directory('${baseDir.path}/assistant');
    if (!await dir.exists()) await dir.create(recursive: true);
    _file = File('${dir.path}/profiles.json');
    try {
      if (await _file!.exists()) {
        final j = jsonDecode(await _file!.readAsString());
        if (j is Map) {
          _activeId = j['active_id']?.toString();
          final list = j['profiles'];
          if (list is List) {
            for (final e in list) {
              if (e is Map) {
                _profiles.add(AiProfile.fromJson(Map<String, dynamic>.from(e)));
              }
            }
          }
        }
      }
    } catch (_) {
      // 配置损坏：从空开始，不阻塞启动
    }
    if (_profiles.isEmpty) seedFreeSources();
    _loaded = true;
    notifyListeners();
  }

  /// 首次启动（或用户清空后）按内置免费源预置多份档案，开箱即用。
  ///
  /// 首选源（`preferred`）排在第一位并设为 active，其余作为可切换的备选，
  /// 这样某个源挂掉时用户切一下就能继续用，不用手填 baseUrl。
  void seedFreeSources({bool notify = true}) {
    if (_profiles.isNotEmpty) return;
    final presets = [...FreeSources.direct]
      ..sort((a, b) => (b.preferred ? 1 : 0) - (a.preferred ? 1 : 0));
    for (final p in presets) {
      _profiles.add(
        AiProfile(
          id: AiProfile.genProfileId(),
          name: p.name,
          baseUrl: p.baseUrl,
          apiKey: p.apiKey,
          model: p.model,
        ),
      );
    }
    _activeId = _profiles.first.id;
    if (notify) notifyListeners();
    _persist();
  }

  /// 是否**全部**档案都指向内置免费源（决定 UI 是否强制展示不稳定性提示）
  bool get allIsFreeSource {
    if (_profiles.isEmpty) return true;
    final urls = FreeSources.direct.map((p) => p.baseUrl).toSet();
    return _profiles.every((p) => urls.contains(p.baseUrl));
  }

  /// 把内置免费源里**当前缺失**的那些补回来（设置页「一键加回免费源」）
  Future<int> restoreFreeSources() async {
    final have = _profiles.map((p) => p.baseUrl).toSet();
    var added = 0;
    for (final p in FreeSources.direct) {
      if (have.contains(p.baseUrl)) continue;
      _profiles.add(
        AiProfile(
          id: AiProfile.genProfileId(),
          name: p.name,
          baseUrl: p.baseUrl,
          apiKey: p.apiKey,
          model: p.model,
        ),
      );
      added++;
    }
    if (added > 0) {
      notifyListeners();
      await _persist();
    }
    return added;
  }

  Future<void> _persist() async {
    try {
      final f = _file;
      if (f == null) return;
      await atomicWriteString(
        f,
        jsonEncode({
          'active_id': _activeId,
          'profiles': [for (final p in _profiles) p.toJson()],
        }),
      );
    } catch (_) {}
  }

  Future<void> setActive(String id) async {
    if (!_profiles.any((p) => p.id == id)) return;
    _activeId = id;
    notifyListeners();
    await _persist();
  }

  /// 新增一份档案（复制当前默认值，空 id 自动生成）
  Future<AiProfile> add({String? name}) async {
    final p = AiProfile(
      id: AiProfile.genProfileId(),
      name: name ?? '配置 ${_profiles.length + 1}',
    );
    _profiles.add(p);
    notifyListeners();
    await _persist();
    return p;
  }

  /// 覆盖式更新一份档案（按 id）
  Future<void> upsert(AiProfile p) async {
    final i = _profiles.indexWhere((e) => e.id == p.id);
    if (i >= 0) {
      _profiles[i] = p;
    } else {
      _profiles.add(p);
    }
    notifyListeners();
    await _persist();
  }

  Future<void> remove(String id) async {
    final index = _profiles.indexWhere((p) => p.id == id);
    if (index < 0) return;
    final old = _profiles.removeAt(index);
    final wasActive = _activeId == id;
    RecentDeletes.instance.record('AI 配置', () async {
      if (!_profiles.any((p) => p.id == id)) {
        _profiles.insert(index.clamp(0, _profiles.length), old);
        if (wasActive && _activeId == null) _activeId = id;
      }
      notifyListeners();
      await _persist();
    });
    if (_profiles.isEmpty) {
      seedFreeSources(notify: false);
      return;
    }
    if (_activeId == id) _activeId = _profiles.first.id;
    notifyListeners();
    await _persist();
  }
}
