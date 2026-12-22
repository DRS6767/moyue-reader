/// 封面字节缓存：内存 LRU → 磁盘 → 网络（限并发）。
///
/// 书架书的数量一上来，卡的不是网络，是「解码」和「反复取字节」：
/// 一张 600×800 的封面按原图解码是 1.9MB 位图，一百本就把 Flutter 的
/// imageCache（默认 100MB）冲爆，滚动时不停解码 / 驱逐；
/// 原来 UI 里还有一处 `_cache.length > 150 → clear()`，书超过 150 本之后
/// 每加载一张新封面就把整张表清空，滚回去又全部重下，直接雪崩。
///
/// 这一层只管「压缩后的字节」拿得稳：内存 LRU、磁盘落盘、并发限流、
/// 失败不缓存；解码尺寸由 `Cover` 按格子实际像素做 `cacheWidth` 下采样。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../core/atomic_io.dart';
import 'net.dart';

/// 这份字节看起来像一张图片吗（按容器魔数判断）。
///
/// 【为什么必须在「进内存 / 落盘」之前判】
/// 不少书源给的封面地址，实际回的是 **404 页 / 风控页 / 登录跳转页** ——
/// HTTP 200、`Content-Type: text/html`。老实现拿到什么就存什么：这坨 HTML
/// 按 url 的 sha1 落盘，紧接着被 [CoverStore.pin] 钉住永不淘汰。
/// `Cover.errorBuilder` 只是画个占位字，表面上看不出毛病，但那本书从此
/// **再也取不到封面**：`load()` 走磁盘命中，把 HTML 又原样交回来，
/// 重启、换网、换设备都一样 —— 一张坏字节 = 一本书永久没封面。
///
/// 只认主流容器的魔数（JPEG / PNG / GIF / WebP / BMP / ISO-BMFF 系），
/// 够覆盖全部书源封面；认不出的一律当失败 —— 宁可下次重试，也绝不把
/// 垃圾钉进缓存。判一次只是十几次字节比较，读盘路径上可以忽略。
bool looksLikeImage(List<int> b) {
  if (b.length < 12) return false;
  // JPEG: FF D8 FF
  if (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return true;
  // PNG: 89 50 4E 47 0D 0A 1A 0A
  if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) {
    return true;
  }
  // GIF: "GIF8"
  if (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38) return true;
  // WebP: "RIFF"????"WEBP"
  if (b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50) {
    return true;
  }
  // BMP: "BM"
  if (b[0] == 0x42 && b[1] == 0x4D) return true;
  // ISO-BMFF（AVIF / HEIF）：偏移 4 起是 "ftyp"
  if (b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70) return true;
  return false;
}

/// 网络取字节的函数签名。[CoverStore.netFetch] 允许测试注入，避免真联网。
typedef CoverNetFetch = Future<Uint8List?> Function(
  String url,
  String? referer,
);

/// 解码宽度的档位。
///
/// 按档位而不是精确像素解码，同一个封面在书架格子 / 列表行 / 详情页里
/// 只要落进同一档就共用一份解码结果，不会各解一遍占好几份内存。
/// 封面解码档位（**唯一档，v1.26.0**）。
///
/// 过去这里有「草稿档 / 正式档」两套：滚动中低一档、滚停后升一档，
/// 再配两个闸门 + 一条预热队列协调它们，几百行互相牵制，用户抱怨的
/// 「卡、慢、屎山」全在这一坨。现在直接按**格子显示宽度**解一张低档图：
/// 书架格子约 105dp × dpr2.75 ≈ 289px → 288 档（旧版是 320），像素少 19%，
/// 一次解码到位、不再升档，回屏命中 imageCache 直接出图。
const List<int> kCoverDecodeSteps = <int>[96, 128, 160, 192, 224, 256, 288];

/// 逻辑宽度 + 屏幕像素比 → 解码宽度（向上取档，只缩不糊）。
int coverDecodeWidth(double logicalWidth, double devicePixelRatio) {
  final px = logicalWidth * devicePixelRatio;
  for (final s in kCoverDecodeSteps) {
    if (px <= s) return s;
  }
  return kCoverDecodeSteps.last;
}

class CoverStore {
  CoverStore._();

  static final CoverStore instance = CoverStore._();

  /// 内存里最多留多少张压缩字节（**软上限**）。
  ///
  /// 【v1.24.7 关键改动】这条「条数」上限原本是硬淘汰（`_mem.length > memMax`
  /// 就淘汰），300 条 × 每张几十~两百 KB 往往只用掉 40MB 预算的零头就开始
  /// 往外挤，而书架动辄几百本 —— 一旦某本封面的字节被挤出内存，用户滑回来时
  /// 只能重新读盘，得到一个**新的 `Uint8List` 实例**；`Image.memory(MemoryImage)`
  /// 的 imageCache key 是按字节对象身份算的，实例一换 key 就变，哪怕那张解码
  /// 图还躺在 imageCache 里也命中不了 → 重新解码。用户看到的「老是加载书籍、
  /// 一加载就卡」，很大一块就是这个。
  ///
  /// 现在这条只当日志/诊断用的参考值，**淘汰只认字节上限**（[memMaxBytes]）。
  /// 封面本身就小（压缩字节），40MB 能稳装近千张，条数上限没有存在必要，
  /// 留着反而害人。
  static const int memMax = 1000;

  /// 内存字节上限：一张压缩封面几十~两百 KB，40MB 够一千本上下翻一遍而不淘汰。
  /// **这才是唯一的淘汰依据。**
  static const int memMaxBytes = 40 << 20;

  /// 磁盘上限；超了按 mtime 从旧到新删，削到 80%。
  ///
  /// 这是**非书架封面**（搜索 / 推荐临时看到的）的预算。书架上的封面由
  /// [pin] 钉住，永不参与淘汰 —— 用户要求「只取一次图，一直保存在书架里，
  /// 不要每次打开都重新取图」。160MB 给临时封面用，足够。
  static const int diskMax = 160 << 20;

  /// 同时下载几张。一屏十几张一起发包，IO / 解码会挤在一个帧里。
  static const int parallel = 4;

  final LinkedHashMap<String, Uint8List> _mem =
      LinkedHashMap<String, Uint8List>();
  final LinkedHashMap<String, Uint8List> _thumbs = LinkedHashMap<String, Uint8List>();
  final Map<String, Future<Uint8List?>> _inflight =
      <String, Future<Uint8List?>>{};
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();
  int _memBytes = 0;
  int _running = 0;

  // 冷启动/滚动预热：同一 key 归并成一次读盘；全局并发不超过 parallel。
  final Map<String, Future<Uint8List?>> _warmInflight =
      <String, Future<Uint8List?>>{};
  final Queue<Completer<void>> _warmWaiters = Queue<Completer<void>>();
  int _warmActive = 0;
  int debugWarmReads = 0;
  int debugWarmPeak = 0;

  void resetWarmDebugForTest() {
    debugWarmReads = 0;
    debugWarmPeak = 0;
  }

  Future<void> _acquireWarm() async {
    if (_warmActive >= parallel) {
      final c = Completer<void>();
      _warmWaiters.add(c);
      await c.future;
    }
    _warmActive++;
  }

  void _releaseWarm() {
    _warmActive--;
    if (_warmWaiters.isNotEmpty) _warmWaiters.removeFirst().complete();
  }

  Future<Uint8List?> _warmOne(String key) {
    final hit = _mem[key];
    if (hit != null) return Future<Uint8List?>.value(hit);
    final running = _warmInflight[key];
    if (running != null) return running;
    final f = () async {
      await _acquireWarm();
      try {
        debugWarmReads++;
        if (_warmActive > debugWarmPeak) debugWarmPeak = _warmActive;
        final b = await _readLocalOrDisk(key);
        if (b != null) _remember(key, b);
        return b;
      } catch (_) {
        return null;
      } finally {
        _releaseWarm();
      }
    }();
    _warmInflight[key] = f;
    return f.whenComplete(() => _warmInflight.remove(key));
  }

  /// 钉住的封面 key（= 书架里每本书的封面地址）。这些的**磁盘**文件永不淘汰，
  /// 内存命中后也不进 LRU 队首（不会被挤走）。由书架在首帧 + 变动时 [pin]。
  ///
  /// 为什么要钉：磁盘 LRU 是 64→160MB，一本书一张封面 ~100KB，书架 1000 本
  /// 也才 100MB；但以前没有区分，书架封面和搜索 / 推荐的临时封面一视同仁按
  /// mtime 淘汰，书一多 / 临时封面一多，书架上的老封面就被挤掉 —— 下次打开
  /// 重新联网取图。钉住之后书架封面落盘一次就一直在。
  final Set<String> _pinned = <String>{};

  /// -1 = 还没数过（后台在数）。
  int _diskBytes = -1;
  Directory? _dir;

  Future<void> init(Directory dir) async {
    _dir = dir;
    try {
      if (!await dir.exists()) await dir.create(recursive: true);
    } catch (_) {}
    unawaited(_measure());
  }

  /// 网络取字节的入口。默认走 [Net.fetchBytes]；测试可替换成假函数，
  /// 免得为了验一条缓存规则真发一个 HTTP 请求。
  ///
  /// 也供「把封面落成本地文件」那条链路复用（AI 抓的书写本地封面时，
  /// 走同一个取字节入口，才能共享同一套「坏字节不许当图」的校验）。
  static CoverNetFetch netFetch = (String url, String? referer) =>
      Net.fetchBytes(url, referer: referer);

  /// 冷启动预热：把一批 url 的**磁盘字节**批量搬进内存，不联网。
  ///
  /// 用户报「每次重进应用书架都要重新加载书籍」：字节层其实一直钉在磁盘上，
  /// 但冷启动内存是空的，首屏十几格要逐个走 `exists → readAsBytes → setState`，
  /// 看着就是「一格一格蹦出来」。这里在启动后一次性并发读回内存，书架首帧
  /// `peek()` 全命中、直接出图。并发受 [parallel] 限制，不和正文下载抢 IO。
  Future<int> warmFromDisk(Iterable<String> urls) async {
    // `file://` 也要预热：AI 换封面写的是本地文件，以前这里被显式跳过，
    // 于是书架滚出视口再滚回来时 `peek()` 永远 miss —— 每次都要重新读文件、
    // 拿到新的 Uint8List、重新解码，表现为「AI 抓的封面一滑就闪」。
    final pending = <String>[];
    final seen = <String>{};
    for (final raw in urls) {
      final u = raw.trim();
      if (u.isEmpty || !seen.add(u) || _mem.containsKey(u)) continue;
      pending.add(u);
    }
    if (pending.isEmpty) return 0;
    var cursor = 0;
    var warmed = 0;
    Future<void> worker() async {
      while (cursor < pending.length) {
        final key = pending[cursor++];
        final b = await _warmOne(key);
        if (b != null) warmed++;
      }
    }

    final n = parallel < pending.length ? parallel : pending.length;
    await Future.wait(List.generate(n, (_) => worker()));
    return warmed;
  }

  /// Rust 生成的 512px 缩略图（稳定字节对象，重建时复用同一 imageCache key）。
  Uint8List? peekThumb(String url) {
    final key = url.trim();
    if (key.isEmpty) return null;
    final hit = _thumbs.remove(key);
    if (hit == null) return null;
    _thumbs[key] = hit;
    return hit;
  }

  void putThumb(String url, Uint8List bytes) {
    final key = url.trim();
    if (key.isEmpty || bytes.isEmpty) return;
    _thumbs[key] = bytes;
    while (_thumbs.length > 600) {
      _thumbs.remove(_thumbs.keys.first);
    }
  }

  /// 同步命中：滚回一屏时不该先闪一下占位字再出图。
  Uint8List? peek(String url) {
    final key = url.trim();
    if (key.isEmpty) return null;
    final hit = _mem.remove(key);
    if (hit == null) return null;
    _mem[key] = hit; // 挪到队尾 = 最近使用
    return hit;
  }

  Future<Uint8List?> load(String url, {String? referer}) {
    final key = url.trim();
    if (key.isEmpty) return Future<Uint8List?>.value(null);
    final hit = peek(key);
    if (hit != null) return Future<Uint8List?>.value(hit);
    final pending = _inflight[key];
    if (pending != null) return pending;
    final f = _load(key, referer);
    _inflight[key] = f;
    return f.whenComplete(() => _inflight.remove(key));
  }

  static String _originOf(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return '';
    return '${u.scheme}://${u.host}/';
  }

  Future<Uint8List?> _load(String key, String? referer) async {
    // AI 换封面把图写成本地文件（`file://`），不走网络也不进封面磁盘缓存：
    // 直接读那个文件、校验魔数、进内存。这样 `peek()` 才能命中，书架格子
    // 被回收重建时是同步出图，不再「白一下再出图」。
    if (key.startsWith('file://')) {
      final local = await _readLocalFile(key);
      if (local != null) _remember(key, local);
      return local;
    }
    final disk = await _readDisk(key);
    if (disk != null) {
      _remember(key, disk);
      return disk;
    }
    await _acquire();
    try {
      final again = _mem[key];
      if (again != null) return again;
      var bytes = await netFetch(key, referer);
      // 防盗链兜底：不少站点的图床只认「无 Referer」或「图床自己的源站」，
      // 书源页 referer 被 403 时按这个顺序再试一次，拿到的仍是正常图片；
      // 命中图片就落盘，后续不再重复请求。
      if (bytes == null || bytes.isEmpty) {
        if (referer != null && referer.isNotEmpty) {
          bytes = await netFetch(key, null);
        }
      }
      if (bytes == null || bytes.isEmpty) {
        final imgOrigin = _originOf(key);
        if (imgOrigin.isNotEmpty && imgOrigin != referer) {
          bytes = await netFetch(key, imgOrigin);
        }
      }
      if (bytes == null || bytes.isEmpty) return null;
      // 404 页 / 风控页 / 登录跳转页常常是 HTTP 200 + text/html：老实现
      // 拿到就存、还被 pin 钉死，这本书从此永久没封面。这里直接丢，
      // 不进内存、不落盘 —— 下次滚动 / 下次启动还会重试。
      if (!looksLikeImage(bytes)) return null;
      _remember(key, bytes);
      unawaited(_writeDisk(key, bytes));
      return bytes;
    } finally {
      _release();
    }
  }

  void evict(Iterable<String> urls) {
    for (final u in urls) {
      final key = u.trim();
      if (key.isEmpty) continue;
      final old = _mem.remove(key);
      if (old != null) _memBytes -= old.length;
      _thumbs.remove(key);
      final d = _dir;
      if (d != null) {
        unawaited(_deleteQuietly(File('${d.path}/${_fileName(key)}')));
      }
    }
  }

  void evictAll() {
    _mem.clear();
    _thumbs.clear();
    _memBytes = 0;
    _pinned.clear();
    final d = _dir;
    if (d == null) return;
    _diskBytes = 0;
    unawaited(_clearDir(d));
  }

  /// 把一批封面 key（书架里每本书的 `coverUrl`）钉住：它们的磁盘文件永不淘汰。
  /// 调用方每次都传**全量**书架封面，这里做增量 diff —— 新上架的加入、下架的
  /// 移出；移出后落回普通 LRU，磁盘满了可以被清掉（书都不在书架了，留着没意义）。
  ///
  /// 只在 key 集合真的变了时改动，调用它很便宜（书架几百本一次 Set 比较）。
  void pin(Iterable<String> urls) {
    final next = <String>{
      for (final u in urls)
        if (u.trim().isNotEmpty) u.trim(),
    };
    if (next.length == _pinned.length && next.containsAll(_pinned)) return;
    _pinned
      ..clear()
      ..addAll(next);
  }

  /// 某个 key 是否被钉住（诊断 / 测试用）。
  bool isPinned(String url) => _pinned.contains(url.trim());

  /// 磁盘上这张封面**已经落盘的那份文件**；没有就返回 null，绝不联网。
  ///
  /// 【v1.30.5 为什么需要它】系统播放器（通知栏 / 锁屏 / 车机）的封面走
  /// `MediaItem.artUri`，由 audio_service 自己去读。给一个 http 地址，它会
  /// 在**系统进程**里再下一次图 —— 那批盗版站几乎全开防盗链，换个 UA/不带
  /// Referer 就是 403，拿到的不是图而是错误页，于是媒体通知永远显示默认的
  /// 应用图标。把**已经缓存到本地的那份文件**交出去（file://）就没有这个
  /// 二次请求，也没有防盗链问题。
  ///
  /// 顺带一个好处：封面早就被书架 pin 住，本地文件一定在；用户在没网时
  /// 也能看到封面。
  Future<File?> cachedFile(String url) async {
    final key = url.trim();
    if (key.isEmpty) return null;
    if (key.startsWith('file://')) {
      final f = File(key.substring(7));
      try {
        if (!await f.exists()) return null;
        final b = await f.readAsBytes();
        if (b.isEmpty || !looksLikeImage(b)) return null;
        return f;
      } catch (_) {
        return null;
      }
    }
    final d = _dir;
    if (d == null) return null;
    final f = File('${d.path}/${_fileName(key)}');
    try {
      if (!await f.exists()) return null;
      // 旧版本把 404 页 / 风控 HTML 当封面存过；这种文件交出去，系统播放器
      // 解不出来，仍然回落到默认图标 —— 不如当没有。
      final b = await f.readAsBytes();
      if (b.isEmpty || !looksLikeImage(b)) return null;
      return f;
    } catch (_) {
      return null;
    }
  }

  /// 读本地文件封面（`file://`）。
  ///
  /// 与网络字节走同一套魔数校验：坏文件不交给 UI，也不进内存。
  Future<Uint8List?> _readLocalFile(String url) async {
    try {
      final f = File(url.substring(7));
      if (!await f.exists()) return null;
      final b = await f.readAsBytes();
      if (b.isEmpty || !looksLikeImage(b)) return null;
      return b;
    } catch (_) {
      return null;
    }
  }

  /// `file://` → 本地文件；其余 → 封面磁盘缓存。预热 / 直读共用。
  Future<Uint8List?> _readLocalOrDisk(String key) =>
      key.startsWith('file://') ? _readLocalFile(key) : _readDisk(key);

  /// 磁盘直读：只查磁盘（读到了顺手进内存 LRU），**绝不联网**。
  ///
  /// 给 `prefetchHeroCover` 用：冷启动第一次点封面时内存是空的，但磁盘上多半
  /// 早有这张图（钉住了）。`peek()` 只查内存会直接放弃预解，于是详情页落地那帧
  /// 才现解 —— 又闪一下。这里补一条纯磁盘路径，读到了就顺手预热。
  Future<Uint8List?> diskPeek(String url) async {
    final key = url.trim();
    if (key.isEmpty) return null;
    final hit = peek(key);
    if (hit != null) return hit;
    final b = await _readLocalOrDisk(key);
    if (b != null) _remember(key, b);
    return b;
  }

  /// 磁盘上是否已有这张封面的字节（用于判断「要不要真的去联网取」）。
  Future<bool> hasDisk(String url) async {
    final key = url.trim();
    if (key.isEmpty) return false;
    if (key.startsWith('file://')) {
      try {
        return await File(key.substring(7)).exists();
      } catch (_) {
        return false;
      }
    }
    final d = _dir;
    if (d == null) return false;
    try {
      return await File('${d.path}/${_fileName(key)}').exists();
    } catch (_) {
      return false;
    }
  }

  /// 磁盘缓存总大小（诊断用）。
  Future<int> diskSize() async {
    final d = _dir;
    if (d == null || !await d.exists()) return 0;
    var total = 0;
    await for (final e in d.list(followLinks: false)) {
      if (e is File) {
        try {
          total += await e.length();
        } catch (_) {}
      }
    }
    return total;
  }

  void _remember(String key, Uint8List bytes) {
    final old = _mem.remove(key);
    if (old != null) _memBytes -= old.length;
    _mem[key] = bytes;
    _memBytes += bytes.length;
    // 只按字节上限淘汰（见 [memMax] 的说明：条数不再是硬线）。单张超大字节
    // 也要保证能留下，所以先加后削、且不全削光。
    //
    // 【v1.26.14】淘汰时先挑**没钉住**的（搜索 / 推荐里扫过去的临时封面），
    // 书架封面放到最后才动。用户口径是「一直在内存中」：书架封面一旦被挤出去，
    // 滑回来就是新的 `Uint8List` 实例 → imageCache 的 key 变了 → 重新解码，
    // 这正是他说的「反复加载封面而卡顿」。全被钉住时仍然按最旧淘汰，内存
    // 上限是硬线，不能因为钉住就无限涨。
    while (_mem.length > 1 && _memBytes > memMaxBytes) {
      String? victim;
      for (final k in _mem.keys) {
        if (!_pinned.contains(k)) {
          victim = k;
          break;
        }
      }
      final k = victim ?? _mem.keys.first;
      final v = _mem.remove(k);
      if (v != null) _memBytes -= v.length;
    }
  }

  String _fileName(String key) =>
      sha1.convert(utf8.encode(key)).toString().substring(0, 32);

  Future<Uint8List?> _readDisk(String key) async {
    final d = _dir;
    if (d == null) return null;
    final f = File('${d.path}/${_fileName(key)}');
    try {
      if (!await f.exists()) return null;
      final b = await f.readAsBytes();
      if (b.isEmpty) return null;
      // 旧版本把 404 页 / 风控 HTML 当封面存过（那时还没有入口校验）。
      // 这些脏文件现在躺在盘上又被 pin 住，如果照样交出去，那本书永远
      // 翻不了身。读到不像图 → 当场删掉并返回 null，让上层走网络重取一次。
      if (!looksLikeImage(b)) {
        unawaited(_deleteQuietly(f));
        return null;
      }
      // 顺手更新 mtime，作为 LRU 的「最近使用」依据
      unawaited(_touch(f));
      return b;
    } catch (_) {
      return null;
    }
  }

  Future<void> _touch(File f) async {
    try {
      await f.setLastModified(DateTime.now());
    } catch (_) {}
  }

  Future<void> _writeDisk(String key, Uint8List bytes) async {
    final d = _dir;
    if (d == null) return;
    // 二层兜底：所有调用路径都该已经验过，这里再挡一次，保证磁盘里
    // 永远只有真图 —— 一旦脏字节落盘又被 pin，就是「永久没封面」。
    if (!looksLikeImage(bytes)) return;
    final f = File('${d.path}/${_fileName(key)}');
    try {
      // 原子写 + 同路径串行队列：这里由 unawaited 调用，前一次落盘
      // 还没结束时同一张封面可能再次进来；固定 `.part` 会互相覆盖。
      await atomicWriteBytes(f, bytes);
    } catch (_) {
      return;
    }
    if (_diskBytes < 0) return; // 还在数，数完再决定要不要削
    _diskBytes += bytes.length;
    if (_diskBytes > diskMax) unawaited(_prune(d));
  }

  /// 只数一次，之后靠 [_diskBytes] 增量维护，别每写一张就扫目录。
  Future<void> _measure() async {
    final d = _dir;
    if (d == null) return;
    try {
      var total = 0;
      await for (final e in d.list(followLinks: false)) {
        if (e is! File) continue;
        if (e.path.endsWith('.part')) {
          unawaited(_deleteQuietly(e));
          continue;
        }
        try {
          total += await e.length();
        } catch (_) {}
      }
      _diskBytes = total;
      if (total > diskMax) await _prune(d);
    } catch (_) {
      _diskBytes = 0;
    }
  }

  Future<void> _prune(Directory d) async {
    try {
      final files = <File, int>{};
      var total = 0;
      await for (final e in d.list(followLinks: false)) {
        if (e is! File || e.path.endsWith('.part')) continue;
        try {
          final st = await e.stat();
          total += st.size;
          files[e] = st.modified.millisecondsSinceEpoch;
        } catch (_) {}
      }
      final target = (diskMax * 0.8).round();
      if (total > target) {
        // 钉住的文件名集合只算一次（`_fileName` 要 sha1，别每删一个文件就重算）。
        final pinnedNames = <String>{for (final k in _pinned) _fileName(k)};
        String base(String p) => p.split(Platform.pathSeparator).last;
        final order = files.entries.toList()
          ..sort((a, b) => a.value.compareTo(b.value));
        for (final e in order) {
          if (total <= target) break;
          // 钉住的（书架封面）永不删：即便 total 一时超过 target 也留着，
          // 由「书架只取一次图」这条更重要的约束优先。
          if (pinnedNames.contains(base(e.key.path))) continue;
          try {
            total -= await e.key.length();
            await e.key.delete();
          } catch (_) {}
        }
      }
      _diskBytes = total;
    } catch (_) {}
  }

  Future<void> _clearDir(Directory d) async {
    try {
      if (!await d.exists()) return;
      await for (final e in d.list(followLinks: false)) {
        if (e is File) await _deleteQuietly(e);
      }
    } catch (_) {}
  }

  Future<void> _deleteQuietly(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<void> _acquire() {
    if (_running < parallel) {
      _running++;
      return Future<void>.value();
    }
    final c = Completer<void>();
    _waiters.add(c);
    return c.future;
  }

  void _release() {
    if (_waiters.isNotEmpty) {
      _waiters.removeFirst().complete();
    } else if (_running > 0) {
      _running--;
    }
  }
}
