import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/models.dart';
import '../lit/lit_models.dart';

/// 下载页「文献」一轮枚举的结果：清单 + 采集时的目录版本号。
typedef LitListSnapshot = ({List<LitFile> files, int revision});

/// 下载页的四个分组。
enum DownloadSection { novels, comics, lits, audio }

/// 下载页四个分组的独立加载状态（性能卡 A3 第二次交付的后续小改）。
///
/// 以前 `_load()` 用 `Future.wait` 等四组结果全回来才 setState：朗读音频统计
/// 一慢，已经查好的正文 / 漫画 / 文献也一起转圈、不能操作。现在四组各自
/// 完成、各自就绪：
///  · 已完成的分组立刻可操作；
///  · 未就绪 / 失败的分组不可操作（不能误删），失败可单独重试；
///  · 勾选项只在「小说正文」这一组刷新完成后，按这一组的真实内容校正，
///    不会被其它分组的晚到结果误清；
///  · 文献清单出来后把同轮快照交给 [onLitsLoaded] 回填书架，不再二次枚举。
class DownloadSectionsController extends ChangeNotifier {
  DownloadSectionsController({
    required this.loadNovels,
    required this.loadComics,
    required this.loadLits,
    required this.loadAudio,
    required this.onLitsLoaded,
  });

  final Future<List<CachedBookGroup>> Function() loadNovels;
  final Future<List<CachedComicGroup>> Function() loadComics;
  final Future<LitListSnapshot> Function() loadLits;
  final Future<int> Function() loadAudio;

  /// 文献清单到货后回填书架（复用同轮快照，传回采集时的目录版本）。
  final Future<void> Function(List<LitFile> files, int revision) onLitsLoaded;

  List<CachedBookGroup> novels = const [];
  List<CachedComicGroup> comics = const [];
  List<LitFile> lits = const [];
  int audioBytes = 0;

  bool novelsReady = false;
  bool comicsReady = false;
  bool litsReady = false;
  bool audioReady = false;

  Object? novelsError;
  Object? comicsError;
  Object? litsError;
  Object? audioError;

  /// 小说分组的勾选（路径）。
  final Set<String> selected = {};

  /// 已展开的分组键（小说 / 漫画共用一个集合，键格式不同）。
  final Set<String> expanded = {};

  int _gen = 0;

  bool get allReady => novelsReady && comicsReady && litsReady && audioReady;

  /// 还有任意一组没就绪（或正在重试）。
  bool get anyLoading => !allReady;

  bool get isEmpty =>
      novelsReady &&
      comicsReady &&
      litsReady &&
      novels.isEmpty &&
      comics.isEmpty &&
      lits.isEmpty;

  int get totalChapters => novels.fold(0, (s, g) => s + g.chapters.length);

  int get totalComicPages => comics.fold(0, (s, g) => s + g.chapters.length);

  int get totalBytes =>
      novels.fold<int>(0, (s, g) => s + g.bytes) +
      comics.fold<int>(0, (s, g) => s + g.bytes) +
      lits.fold<int>(0, (s, f) => s + f.bytes);

  /// 全选 / 取消全选用的路径总数。只数不建列表。
  int get allPathCount => novels.fold(0, (s, g) => s + g.chapters.length);

  /// 只在这一行内容真的变了才重建路径列表（选中数 / 总数）。
  List<String> get allPaths =>
      novels.expand((g) => g.chapters.map((c) => c.path)).toList();

  bool isReady(DownloadSection section) => switch (section) {
    DownloadSection.novels => novelsReady,
    DownloadSection.comics => comicsReady,
    DownloadSection.lits => litsReady,
    DownloadSection.audio => audioReady,
  };

  Object? errorOf(DownloadSection section) => switch (section) {
    DownloadSection.novels => novelsError,
    DownloadSection.comics => comicsError,
    DownloadSection.lits => litsError,
    DownloadSection.audio => audioError,
  };

  bool canDelete(DownloadSection section) {
    final ready = isReady(section);
    final err = errorOf(section);
    return ready && err == null;
  }

  /// 开始（或重试）加载。四组各自完成即通知，先回来的先可用。
  ///
  /// [onlyFailed] 为 true 时只重跑失败 / 未就绪的分组，已就绪的保持原状。
  void load({bool onlyFailed = false}) {
    final gen = ++_gen;
    final retryNovels = !onlyFailed || !canDelete(DownloadSection.novels);
    final retryComics = !onlyFailed || !canDelete(DownloadSection.comics);
    final retryLits = !onlyFailed || !canDelete(DownloadSection.lits);
    final retryAudio = !onlyFailed || !canDelete(DownloadSection.audio);
    if (retryNovels) {
      novelsError = null;
      if (onlyFailed) novelsReady = false;
      unawaited(_runNovels(gen));
    }
    if (retryComics) {
      comicsError = null;
      if (onlyFailed) comicsReady = false;
      unawaited(_runComics(gen));
    }
    if (retryLits) {
      litsError = null;
      if (onlyFailed) litsReady = false;
      unawaited(_runLits(gen));
    }
    if (retryAudio) {
      audioError = null;
      if (onlyFailed) audioReady = false;
      unawaited(_runAudio(gen));
    }
    notifyListeners();
  }

  Future<void> _runNovels(int gen) async {
    try {
      final g = await loadNovels();
      if (gen != _gen) return;
      novels = g;
      novelsReady = true;
      novelsError = null;
      // 勾选项只在「小说正文」这一组刷新完成后按真实内容校正。
      final live = <String>{
        for (final group in g)
          for (final c in group.chapters) c.path,
      };
      selected.retainWhere(live.contains);
      notifyListeners();
    } catch (e) {
      if (gen != _gen) return;
      novelsError = e;
      novelsReady = false;
      notifyListeners();
    }
  }

  Future<void> _runComics(int gen) async {
    try {
      final g = await loadComics();
      if (gen != _gen) return;
      comics = g;
      comicsReady = true;
      comicsError = null;
      notifyListeners();
    } catch (e) {
      if (gen != _gen) return;
      comicsError = e;
      comicsReady = false;
      notifyListeners();
    }
  }

  Future<void> _runLits(int gen) async {
    try {
      final snap = await loadLits();
      if (gen != _gen) return;
      lits = snap.files;
      litsReady = true;
      litsError = null;
      unawaited(
        onLitsLoaded(snap.files, snap.revision).catchError((Object _) {}),
      );
      notifyListeners();
    } catch (e) {
      if (gen != _gen) return;
      litsError = e;
      litsReady = false;
      notifyListeners();
    }
  }

  Future<void> _runAudio(int gen) async {
    try {
      final bytes = await loadAudio();
      if (gen != _gen) return;
      audioBytes = bytes;
      audioReady = true;
      audioError = null;
      notifyListeners();
    } catch (e) {
      if (gen != _gen) return;
      audioError = e;
      audioReady = false;
      notifyListeners();
    }
  }

  void toggleSelected(String path) {
    if (!canDelete(DownloadSection.novels)) return;
    if (!selected.remove(path)) selected.add(path);
    notifyListeners();
  }

  void toggleGroup(CachedBookGroup g) {
    if (!canDelete(DownloadSection.novels)) return;
    final paths = g.chapters.map((c) => c.path).toList();
    final allOn = paths.every(selected.contains);
    if (allOn) {
      selected.removeAll(paths);
    } else {
      selected.addAll(paths);
    }
    notifyListeners();
  }

  void toggleAll() {
    if (!canDelete(DownloadSection.novels)) return;
    final total = allPathCount;
    if (total > 0 && selected.length == total) {
      selected.clear();
    } else {
      selected.addAll(allPaths);
    }
    notifyListeners();
  }

  void toggleExpanded(String key) {
    if (!expanded.remove(key)) expanded.add(key);
    notifyListeners();
  }

  /// 删除完成后从选中集合里摘掉这些路径（随后刷新分组时还会再校正一次）。
  void forgetSelected(Iterable<String> paths) {
    selected.removeAll(paths);
    notifyListeners();
  }

  void clearExpanded(String key) {
    expanded.remove(key);
    notifyListeners();
  }
}