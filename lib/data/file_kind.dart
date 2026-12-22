/// 文件类型嗅探：先看文件头，再决定要不要信扩展名。
///
/// 为什么需要这层：导入链原来只看 `PickedFile.ext`。而现实里
///  - 网盘下载的叫 `download`、`xxx.php`，没有扩展名；
///  - 站点把 EPUB 存成 `.txt`（过滤脚本改的后缀），TXT 又存成 `.epub`；
///  - 手机分享时后缀被截断成 `.t`；
///  - 记事本「Unicode」存出来的 TXT 是 UTF-16，`decodeText` 按 UTF-8/GBK
///    解出来满屏乱码。
///
/// 这些错误以前各自的表现是：一整本乱码书 / 「EPUB 结构异常」/ 漫画
/// 导入报底层 Zip 异常。判一次文件头就能在入口处改道，并给用户一句
/// 说人话的提示。
///
/// 原则：**强魔数赢过文本后缀，但已经可信的版式后缀不做内容判定**。
/// 后者是因为 docx / xps / caj 这些容器内部本身就是 zip 或二进制，
/// 嗅探只会把它们误判成 zip，反而打乱现有的文献分流。
library;

/// 本项目导入链会分流的类型。`unknown` 表示认不出（多半是二进制垃圾）。
///
/// 【v1.26.87】新增 `apk`：安卓安装包本质是 ZIP，以前掉进「zip → 漫画」那条
/// 兜底，一本安装包被当成 3 话漫画收进书架，还带着假进度。
enum FileKind {
  txt,
  epub,
  pdf,
  zip,
  rar,
  sevenZip,
  docx,
  mobi,
  chm,
  djvu,
  image,
  apk,
  unknown,
}

/// 剥掉文件名末尾的扩展名（`a.b.pdf` → `a.b`）。
String stripExtension(String name) {
  final i = name.lastIndexOf('.');
  // 隐藏文件 `.txt` 没有主干，也算没有扩展名
  if (i <= 0) return name;
  return name.substring(0, i);
}

/// 把 [name] 的扩展名换成 [ext]，没有就补一个。
String swapExtension(String name, String ext) {
  final stem = stripExtension(name);
  if (ext.isEmpty) return stem;
  return '$stem.$ext';
}

/// 文件头（+ 可选文件尾）里能确定的真实类型。
///
/// [head] 只需要前 4KB。[tail] 是可选的末尾若干字节：ZIP 的**中央目录**
/// 在文件末尾，条目名是明文，而 EPUB 的 `mimetype` 条目虽然规范要求
/// 不压缩，实际有很多打包工具照压——这时只看文件头就判不出 EPUB。
/// 尾部中央目录里一定有 `META-INF/container.xml` 的条目名，这是个更稳的
/// 判据。
FileKind sniffKind(List<int> head, {List<int> tail = const []}) {
  if (head.isEmpty) return FileKind.unknown;

  // ---- 图片：先判，因为「.txt 里其实是一张封面」很常见 ----
  if (_at(head, 0, const [0x89, 0x50, 0x4E, 0x47]))
    return FileKind.image; // PNG
  if (_at(head, 0, const [0xFF, 0xD8, 0xFF])) return FileKind.image; // JPEG
  if (_at(head, 0, const [0x47, 0x49, 0x46, 0x38]))
    return FileKind.image; // GIF8
  if (_at(head, 0, const [0x52, 0x49, 0x46, 0x46]) &&
      _at(head, 8, const [0x57, 0x45, 0x42, 0x50])) {
    return FileKind.image; // RIFF....WEBP
  }

  // ---- PDF：规范允许文件头出现在前 1024 字节内（前面可能垫了垃圾）----
  final pdfLim = head.length < 1024 ? head.length : 1024;
  for (var i = 0; i + 5 <= pdfLim; i++) {
    if (head[i] == 0x25 &&
        head[i + 1] == 0x50 &&
        head[i + 2] == 0x44 &&
        head[i + 3] == 0x46 &&
        head[i + 4] == 0x2D) {
      return FileKind.pdf;
    }
  }

  // ---- ZIP 家族：epub / docx / cbz 都是它 ----
  final isZip =
      _at(head, 0, const [0x50, 0x4B, 0x03, 0x04]) ||
      _at(head, 0, const [0x50, 0x4B, 0x05, 0x06]) ||
      _at(head, 0, const [0x50, 0x4B, 0x07, 0x08]);
  if (isZip) {
    // 条目名在局部文件头里是明文。
    final headProbe = _latin1(head, 0, head.length < 8192 ? head.length : 8192);
    final tailProbe = tail.isEmpty
        ? ''
        : _latin1(tail, 0, tail.length < 65536 ? tail.length : 65536);
    final probe = '$headProbe\n$tailProbe';
    // Android 安装包（.apk）也是 ZIP —— 必须先认出来。里面一定有
    // `AndroidManifest.xml` / `classes.dex` / `resources.arsc`，条目名在中央
    // 目录里是明文，尾巴那段就能看到。不认它，就会掉进「zip → 漫画（CBZ）」
    // 的兜底：它的 res/drawable-*/*.png 会被当成 3 话漫画，一本安装包就这么
    // 上了书架。
    if (probe.contains('AndroidManifest.xml') ||
        probe.contains('classes.dex') ||
        probe.contains('resources.arsc')) {
      return FileKind.apk;
    }
    if (probe.contains('application/epub+zip')) return FileKind.epub;
    // 只看条目名的兜底（mimetype 被压缩时内容不可见）。
    // 排除 JAR：它也有 META-INF，但没有 container.xml。
    if (probe.contains('META-INF/container.xml') &&
        !probe.contains('META-INF/MANIFEST.MF')) {
      return FileKind.epub;
    }
    if (probe.contains('[Content_Types].xml') ||
        probe.contains('word/document.xml')) {
      return FileKind.docx;
    }
    return FileKind.zip;
  }

  // ---- RAR（v4 `Rar!\x1a\x07\x00` / v5 `Rar!\x1a\x07\x01\x00`）----
  if (_at(head, 0, const [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07])) {
    return FileKind.rar;
  }
  // ---- 7z ----
  if (_at(head, 0, const [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C])) {
    return FileKind.sevenZip;
  }
  // ---- MOBI / AZW / AZW3：PalmDB 头 60 字节处的类型串 ----
  if (head.length >= 68) {
    final t = _latin1(head, 60, 68);
    if (t == 'BOOKMOBI' || t == 'TEXtREAd') return FileKind.mobi;
  }
  // ---- CHM ----
  if (_at(head, 0, const [0x49, 0x54, 0x53, 0x46])) return FileKind.chm; // ITSF
  // ---- DjVu ----
  if (_at(head, 0, const [0x41, 0x54, 0x26, 0x54])) {
    final f = _latin1(head, 12, head.length < 16 ? head.length : 16);
    if (f.startsWith('DJVU') || f.startsWith('DJVM')) return FileKind.djvu;
  }

  if (_looksLikeText(head)) return FileKind.txt;
  return FileKind.unknown;
}

/// 取末尾 [n] 字节（不足就整段返回），配合 [sniffKind] 的 `tail` 用。
List<int> tailOf(List<int> bytes, [int n = 65536]) {
  if (bytes.length <= n) return bytes;
  return bytes.sublist(bytes.length - n);
}

/// `sniffKind` 的结果 + 该不该改判 + 一句给人看的话。
class FileSniff {
  final FileKind kind;

  /// 建议使用的扩展名。只在「改判」时与声明值不同。
  final String ext;

  /// 空串表示按原样走，不必告诉用户任何事。
  final String note;

  const FileSniff(this.kind, this.ext, {this.note = ''});

  /// 是否与声明扩展名不一致（需要换文件名再往下传）。
  bool rewrittenFrom(String declaredExt) =>
      declaredExt.toLowerCase() != ext.toLowerCase();

  /// 给提示文案用的中文名。
  String get label => fileKindLabel(kind);
}

/// 按扩展名猜类型（不读文件）。
FileKind kindOfExt(String ext) {
  switch (ext.toLowerCase()) {
    case 'txt':
    case 'text':
    case 'md':
    case 'markdown':
    case 'log':
    case 'fb2':
    case 'html':
    case 'htm':
      return FileKind.txt;
    case 'epub':
    case 'epub3':
      return FileKind.epub;
    case 'pdf':
      return FileKind.pdf;
    case 'zip':
    case 'cbz':
      return FileKind.zip;
    case 'rar':
    case 'cbr':
      return FileKind.rar;
    case '7z':
      return FileKind.sevenZip;
    case 'docx':
      return FileKind.docx;
    case 'mobi':
    case 'azw':
    case 'azw3':
      return FileKind.mobi;
    case 'chm':
      return FileKind.chm;
    case 'djvu':
      return FileKind.djvu;
    default:
      return FileKind.unknown;
  }
}

/// 绝不能进书架的扩展名：可执行文件、安装包、共享库、脚本。
///
/// 【为什么按后缀也要拦一道】内容嗅探要读文件头，而分享 / 下载来的文件常
/// 常没有后缀或后缀被改；反过来，`.apk` 这种一眼就知道不能收的，不该等
/// 嗅探结果再拒。两道一起上，才是「先校验、后入库」。
const _forbiddenExts = <String>{
  'apk',
  'aab',
  'exe',
  'msi',
  'dll',
  'so',
  'dylib',
  'bat',
  'cmd',
  'com',
  'sh',
  'ps1',
  'jar',
  'dex',
  'elf',
  'bin',
  'iso',
  'img',
  'dmg',
};

/// 版式文档后缀：内容看着像 zip 也不能改判。
///
/// docx / xps / caj / chm / djvu / mobi 的内部结构本来就是压缩包或二进制，
/// 内容嗅探既判不准也没意义——它们的分流靠后缀，不靠正文。
const _layoutExts = <String>{
  'doc',
  'docx',
  'caj',
  'xps',
  'epub3',
  'chm',
  'djvu',
  'mobi',
  'azw',
  'azw3',
  'pdf',
};

/// 导入入口的最终判定：合并「声明扩展名」与「文件头」。
///
/// [declaredExt] 来自文件名（已小写或未小写都行）。
FileSniff judgeImport({
  required List<int> head,
  List<int> tail = const [],
  required String declaredExt,
}) {
  final ext = declaredExt.toLowerCase();
  final kind = sniffKind(head, tail: tail);

  // 0) 可执行 / 安装包 / 库文件：**无论内容像什么，一律不收**。
  //    书架只放能读的东西；把二进制塞进来，轻则书架里多一本假书，重则
  //    诱导用户去「用系统应用打开」装个来路不明的包。
  if (_forbiddenExts.contains(ext)) {
    return FileSniff(
      FileKind.unknown,
      '',
      note: '不支持的文件类型：.$ext —— 书架只收 txt / epub / pdf / cbz 这类电子书',
    );
  }
  // 内容就是安卓安装包（哪怕后缀改成了 .cbz / .zip / 没后缀）。
  if (kind == FileKind.apk) {
    return const FileSniff(FileKind.apk, '', note: '这是一个安卓安装包（.apk），不是书，没导入');
  }

  // 图片是唯一「无论声明什么都要拦」的类型：把它当书会产出满屏乱码，
  // 当漫画又会报「压缩包里没有图片」，提前说明白更好。
  if (kind == FileKind.image) {
    return FileSniff(
      FileKind.image,
      'img',
      note: ext.isEmpty ? '这个文件是图片，不是书' : '扩展名是 .$ext，内容却是图片',
    );
  }

  // 1) 版式文档后缀：一律信任。
  if (_layoutExts.contains(ext)) {
    return FileSniff(kindOfExt(ext), ext);
  }

  // 2) .epub 声明：真 EPUB 才认；里面是纯文本就按文本读（比抛「结构异常」有用）；
  //    其余情况交给 EPUB 解析器，它会给出更具体的错。
  if (ext == 'epub') {
    if (kind == FileKind.txt) {
      return const FileSniff(FileKind.txt, 'txt', note: '后缀是 .epub，里面其实是纯文本');
    }
    return const FileSniff(FileKind.epub, 'epub');
  }

  // 3) 压缩包后缀：内容更硬，按内容改判。
  if (ext == 'zip' || ext == 'cbz') {
    if (kind == FileKind.rar) {
      return FileSniff(FileKind.rar, 'rar', note: '后缀是 .$ext，其实是 RAR');
    }
    if (kind == FileKind.sevenZip) {
      return FileSniff(FileKind.sevenZip, '7z', note: '后缀是 .$ext，其实是 7Z');
    }
    if (kind == FileKind.epub) {
      return FileSniff(FileKind.epub, 'epub', note: '后缀是 .$ext，其实是 EPUB 电子书');
    }
    return FileSniff(kindOfExt(ext), ext);
  }
  if (ext == 'rar' || ext == 'cbr') {
    if (kind == FileKind.zip) {
      return FileSniff(FileKind.zip, 'zip', note: '后缀是 .$ext，其实是 ZIP');
    }
    return FileSniff(FileKind.rar, ext);
  }
  if (ext == '7z') return const FileSniff(FileKind.sevenZip, '7z');

  // 4) 文本后缀 / 无后缀 / 认不出的后缀：全看内容。
  if (kind == FileKind.txt) {
    if (ext.isEmpty) {
      return const FileSniff(FileKind.txt, 'txt', note: '没有扩展名，按纯文本导入');
    }
    return FileSniff(
      FileKind.txt,
      'txt',
      note: kindOfExt(ext) == FileKind.txt ? '' : '按文件内容识别为纯文本',
    );
  }
  if (kind == FileKind.unknown) {
    if (ext.isEmpty) {
      return const FileSniff(FileKind.unknown, '', note: '读不出文件类型');
    }
    if (kindOfExt(ext) == FileKind.txt) {
      // 声明是 txt，内容却像二进制：可能是冷门编码，也可能是真二进制。
      // 不当场拒绝，交给 decodeText 兜底——但要说一句，用户才知道
      // 后面看到的乱码不是阅读器坏了。
      return FileSniff(FileKind.txt, 'txt', note: '内容不像常见文本编码，可能会乱码');
    }
    return FileSniff(FileKind.unknown, '', note: '认不出 .$ext 是什么格式');
  }

  // 强魔数命中：改判到真实类型。
  final real = _extOfKind(kind);
  return FileSniff(
    kind,
    real,
    note: ext.isEmpty
        ? '按文件内容识别为 ${_labelOf(kind)}'
        : '后缀是 .$ext，内容其实是 ${_labelOf(kind)}',
  );
}

/// 类型的中文名（提示文案用）。
String fileKindLabel(FileKind k) {
  switch (k) {
    case FileKind.txt:
      return '纯文本';
    case FileKind.epub:
      return 'EPUB';
    case FileKind.pdf:
      return 'PDF';
    case FileKind.zip:
      return 'ZIP 压缩包';
    case FileKind.rar:
      return 'RAR 压缩包';
    case FileKind.sevenZip:
      return '7Z 压缩包';
    case FileKind.docx:
      return 'DOCX';
    case FileKind.mobi:
      return 'MOBI/AZW3';
    case FileKind.chm:
      return 'CHM';
    case FileKind.djvu:
      return 'DjVu';
    case FileKind.image:
      return '图片';
    case FileKind.apk:
      return '安卓安装包';
    case FileKind.unknown:
      return '未知格式';
  }
}

String _extOfKind(FileKind k) {
  switch (k) {
    case FileKind.txt:
      return 'txt';
    case FileKind.epub:
      return 'epub';
    case FileKind.pdf:
      return 'pdf';
    case FileKind.zip:
      return 'zip';
    case FileKind.rar:
      return 'rar';
    case FileKind.sevenZip:
      return '7z';
    case FileKind.docx:
      return 'docx';
    case FileKind.mobi:
      return 'mobi';
    case FileKind.chm:
      return 'chm';
    case FileKind.djvu:
      return 'djvu';
    case FileKind.image:
      return 'img';
    case FileKind.apk:
      return 'apk';
    case FileKind.unknown:
      return '';
  }
}

String _labelOf(FileKind k) => FileSniff(k, _extOfKind(k)).label;

// ---------------- 底层判据 ----------------

bool _at(List<int> b, int at, List<int> sig) {
  if (at < 0 || at + sig.length > b.length) return false;
  for (var i = 0; i < sig.length; i++) {
    if (b[at + i] != sig[i]) return false;
  }
  return true;
}

/// Latin-1 视图：只看 ASCII 子集，不猜编码。
String _latin1(List<int> b, int start, int end) {
  final s = StringBuffer();
  for (var i = start; i < end && i < b.length; i++) {
    s.writeCharCode(b[i] & 0xFF);
  }
  return s.toString();
}

/// 字节看着像文本吗。
///
/// 判据：有 UTF-8/UTF-16 BOM 直接算；否则看前 4KB 里 NUL 与控制字符的
/// 比例。GBK / BIG5 / EUC 这些中文编码都没有 NUL 且控制字符极少，所以
/// 不会误伤——这点比「能不能用 utf8 解出来」重要得多，后者会把所有
/// 中文老书判成二进制。
bool _looksLikeText(List<int> b) {
  if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
    return true; // UTF-8 BOM
  }
  if (b.length >= 2 &&
      ((b[0] == 0xFF && b[1] == 0xFE) || (b[0] == 0xFE && b[1] == 0xFF))) {
    return true; // UTF-16 BOM
  }

  final n = b.length < 4096 ? b.length : 4096;
  var nul = 0;
  var ctrl = 0;
  var nulOnlyEven = true;
  var nulOnlyOdd = true;
  for (var i = 0; i < n; i++) {
    final c = b[i];
    if (c == 0) {
      nul++;
      if (i.isEven) {
        nulOnlyOdd = false;
      } else {
        nulOnlyEven = false;
      }
    } else if (c < 0x20 && c != 0x09 && c != 0x0A && c != 0x0D && c != 0x0C) {
      ctrl++;
    }
  }
  if (nul > 0) {
    // 无 BOM 的 UTF-16（英文记事本另存 Unicode）：NUL 全落在同一奇偶位。
    final ratio = nul / n;
    if ((nulOnlyEven || nulOnlyOdd) && ratio > 0.2 && ratio < 0.9) {
      return true;
    }
    return false;
  }
  return ctrl / n <= 0.05;
}

/// UTF-16 无 BOM 时的字节序猜测。
///
/// 返回 1 = 小端（LE）、2 = 大端（BE）、0 = 不像 UTF-16。
///
/// 只对「ASCII 占比高」的内容有效（记事本存英文/半角）。纯中文 UTF-16
/// 两个字节都不是 0，靠字节序猜不出来，那种情况只能当乱码——所以这里
/// 不做激进推断，猜错比不猜更糟。
int utf16ByteOrder(List<int> b) {
  final n = b.length < 2048 ? b.length : 2048;
  if (n < 16) return 0;
  var evenZero = 0;
  var oddZero = 0;
  var evenTotal = 0;
  var oddTotal = 0;
  for (var i = 0; i < n; i++) {
    if (i.isEven) {
      evenTotal++;
      if (b[i] == 0) evenZero++;
    } else {
      oddTotal++;
      if (b[i] == 0) oddZero++;
    }
  }
  // LE：低位字节在前，ASCII 的高位字节是 0 → NUL 集中在奇数位
  if (oddZero > oddTotal * 0.6 && evenZero == 0) return 1;
  if (evenZero > evenTotal * 0.6 && oddZero == 0) return 2;
  return 0;
}

/// 按给定字节序把 UTF-16 解成字符串（代理对交给 String.fromCharCodes）。
String decodeUtf16(List<int> bytes, {required bool little, int start = 0}) {
  final units = <int>[];
  for (var i = start; i + 1 < bytes.length; i += 2) {
    final a = bytes[i];
    final b = bytes[i + 1];
    units.add(little ? (a | (b << 8)) : ((a << 8) | b));
  }
  return String.fromCharCodes(units);
}

/// 供调试/提示用：把 head 转成一小段可读字符。
String headPreview(List<int> head, [int max = 32]) {
  return _latin1(
    head,
    0,
    head.length < max ? head.length : max,
  ).replaceAll(RegExp(r'[\x00-\x1F]'), '.');
}
