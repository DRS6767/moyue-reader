/// 宿主（Windows）跑 JS 引擎测试前预载 QuickJS 动态库。
///
/// flutter_js 在 FLUTTER_TEST 环境下按裸名 `quickjs_c_bridge.dll` 加载
/// （`lib/quickjs/ffi.dart`），搜不到就降级：所有脚本返回空、
/// `JsEngine.available == false`。pub-cache 里的
/// `flutter_js-*/windows/shared/` 不在默认搜索路径上，裸名必挂。
///
/// 做法：把 DLL 复制在 `test/quickjs_c_bridge.dll`，setUpAll 里按路径显式
/// 载入。Windows 的模块表是进程级的——worker isolate 里 flutter_js 的
/// 裸名 LoadLibrary 按 basename 命中已加载模块，不再需要 PATH。
library;

import 'dart:ffi';
import 'dart:io';

void preloadQuickJs() {
  if (!Platform.isWindows) return;
  final f = File('test/quickjs_c_bridge.dll');
  if (!f.existsSync()) return;
  try {
    DynamicLibrary.open(f.absolute.path);
  } catch (_) {
    // 已加载或加载失败都不阻断测试；JsEngine.available 兜底。
  }
}
