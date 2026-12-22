# 液态玻璃 Dock 栏移植指南

> 把墨阅（D:/NovelApp）底部的玻璃 Dock 搬到别的 Flutter 项目。**自包含**：本文给出全部源码、4 个 GLSL 着色器、令牌依赖、接入方式、踩坑清单和移植 checklist。照着文件顺序建好、改改图标和配色就能用。
>
> 参考实现来源：`AndroidLiquidGlass`（Kyant0, Apache-2.0）的 `RoundedRectRefractionShaderString` / `DefaultHighlightShaderString`，以及 demo `LiquidBottomTabs.kt`。SDF、circleMap、法线、7 通道色散权重与其同构。
>
> 适用：Flutter + Impeller（Android 默认）。用到的都是 `dart:ui` 的 `FragmentProgram` / `ImageFilter.shader` / `BackdropFilter`，无第三方包依赖。浅色 / 暗色主题，手机 / 平板通用。

---

## 0. 先看效果与职责

这是一个**悬浮在页面内容之上**的 4 tab 底部导航栏，按住任意一格时：

- 整条胶囊轻微放大（像被捏住的液滴）；
- 选中的那一格出现一枚**水膜水滴**——把底下的图标按凸透镜折射 + 边缘色散后重新画出来，图标在水里放大 1.2×；
- 手指位置跟着一团白色高光；
- 松手吸附到最近一格。

三层物理结构（`lib/ui/glass/glass_dock.dart` 文件头）：

| 层 | 组件 | 作用 |
|---|---|---|
| ① 容器 | `GlassSurface` + `GlassGlow` | 64dp 胶囊玻璃：`blur(8)` + 40% 表面色 + 45° 轮廓光；手指高光。按下整体放大 `1+16dp/width` |
| ② 图标 | `RepaintBoundary` 里的 `Row` | 4 个图标 + 文字。**必须在选择器之下**——选择器要折射的就是这一层 |
| ③ 选择器 | `DockLensPainter` + `_SelectorChromePainter` | 56dp 水膜：采样图标层抓图做折射，再叠表面色 / 投影 / 内阴影 / 轮廓光 |
| ④ 手势 | 顶层 `GestureDetector` | 命中独立置顶，点击不被玻璃吞 |

**两个关键设计先记住**（后面「踩坑」会展开，这是最容易做错的地方）：

1. **选择器不用 `ImageFilter.shader` 滤镜**，而用 `Paint.shader` + 一张 Dart 侧显式传入的图标抓图。因为 `ImageFilter.shader` 注入纹理的原点由引擎裁剪决定，Dart 拿不到，必然错位（水滴里显示的是选中项上面那一格）。
2. **静息态与按住态互斥**：静息（press≤0.02）时水膜一格不画，图标由②的真实图标层提供；按住时②挖洞、水膜把折射结果画回来。两边同时画 = 用户看到的「多出一层重影图标」。

---

## 1. 文件清单与依赖

### 1.1 需要的文件

| 文件 | 作用 | 必需 |
|---|---|---|
| `lib/ui/glass/glass_dock.dart` | Dock 主体 + `DockLensPainter` + 挖洞 / 玻璃本体 painter | ✅ |
| `lib/ui/glass/glass_motion.dart` | `DampedDrag`（弹簧手感）+ `GlassGlow`（手指高光） | ✅ |
| `lib/ui/glass/glass_surface.dart` | `GlassSurface` 容器玻璃 + 高光 / 内阴影参数 | ✅ |
| `lib/ui/glass/lens.dart` | `GlassShaders` 加载器 + `LensMath` + 高光 / 内阴影数据类 | ✅ |
| `shaders/glass_water.frag` | 水膜折射（选择器专用，`Paint.shader`） | ✅ |
| `shaders/glass_highlight.frag` | 方向性轮廓高光（`GlassSurface` 用） | ✅ |
| `shaders/glass_realtime.frag` | 实时背景折射（`GlassSurface` 的 `live:true` 才用；容器层不用） | 建议一起拷 |
| `shaders/glass_lens.frag` | 旧快照折射路径，当前实现不加载也能跑 | 可省 |
| `lib/core/theme.dart`（部分） | `AppColors`（颜色 + `isDark`）+ `ThemeScope.watch`（主题切换重建） | ✅ 依赖令牌 |
| `lib/core/ios27.dart`（部分） | `Ios27Colors.light/dark` 调色板 | ✅ 依赖令牌 |
| `lib/core/layout.dart`（部分） | `Layout.dockMaxWidth = 400` | 可选，可写死 |

其中 `glass_components.dart`（按钮 / 开关 / 滑杆）和 `glass_realtime.frag` / `glass_lens.frag` 不是 Dock 运行所必需——Dock 容器层只挂 `GlassBlur(8)`，`live` 默认 false，不构建实时折射链。但拷过来不碍事，`lens.dart` 会尝试加载它们，加载失败也只 fallback。

### 1.2 pubspec 注册着色器

```yaml
flutter:
  shaders:
    - shaders/glass_water.frag
    - shaders/glass_highlight.frag
    - shaders/glass_realtime.frag
    - shaders/glass_lens.frag
```

### 1.3 令牌依赖

Dock 从 `core/theme.dart` 拿 3 样东西，移植时用你项目里的等价物替换即可：

```dart
// ① 颜色（静态字段，随明暗主题切换）
AppColors.isDark      // bool
AppColors.bg          // Color，页底色（容器 fallback / 挖洞蒙色用）
AppColors.bgEnd       // Color，页底色渐变末端

// ② 主题切换重建：无副作用的 InheritedWidget watch
ThemeScope.watch(context);
```

`ThemeScope` 本质是 `InheritedNotifier<ThemeSignal>`，`watch` 就是 `dependOnInheritedWidgetOfExactType` 注册依赖，返回主题版本号。如果你的项目没有主题广播，最小实现：

```dart
class ThemeSignal extends ChangeNotifier {
  int revision = 0;
  void bump() { revision++; notifyListeners(); }
}
final themeSignal = ThemeSignal();

class ThemeScope extends InheritedNotifier<ThemeSignal> {
  const ThemeScope({super.key, required ThemeSignal signal, required super.child})
      : super(notifier: signal);
  static int watch(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ThemeScope>()?.notifier?.revision
      ?? themeSignal.revision;
}
```

配色各自填，`bg` / `bgEnd` 要能代表页面底色（玻璃要采它）。`AppColors.isDark` 决定图标用黑还是白、选中蓝用哪个值。

---

## 2. 移植 checklist（先看步骤，细节在后文）

1. 按 1.2 注册 4 个 shader，按 1.1 建文件。
2. 把 4 个 `.frag` 原样放进 `shaders/`——**uniform 顺序是契约，一个字都别改**（改了必须同步 Dart 的 `setFloat`）。
3. 把 `core/theme.dart` 的令牌依赖接到你的主题系统。
4. 在 `pubspec.yaml` 的 `environment` 确认 Dart ≥ 3（`dart:ui` 的 `FragmentProgram` 需要较新 Flutter）。
5. 页面最外层先 `GlassShaders.ensure()` 预热着色器。
6. 用 `GlassDock(items:…, selected:…, onChanged:…)` 放进 `Stack` 的 `Positioned`，见第 7 节。
7. 把 `IosIcons.*` 换成你项目的 `IconData`。
8. 跑 `flutter test`。若 Impeller 关掉（`--no-enable-impeller`），`ImageFilter.isShaderFilterSupported` 为 false，玻璃会走纯色 fallback，不会崩。

---

## 3. 着色器（GLSL）

> uniform 的声明顺序即 Dart 侧 `setFloat(index, …)` 的槽位。两条 shader 的坐标系**不同**，这是全篇最大的坑，务必读注释。

### 3.1 `shaders/glass_water.frag` —— 水膜折射（选择器专用）

采样源是 Dart 侧显式传入的**图标抓图**，`fragCoord` 是画布局部逻辑坐标，两者都由 Dart 算，没有引擎插入的偏移 → 像素级对齐。

```glsl
#version 460 core

// 水膜折射：把「一层已经画好的图标」按凸透镜的方式重新采样。
//
// 与 glass_lens.frag / glass_realtime.frag 的区别在**采样源与坐标系**：
//   · glass_realtime.frag 供 `ImageFilter.shader` 用，采样源由引擎注入，坐标
//     原点由引擎决定 —— 实测原点不等于玻璃组件的左上角，玻璃里显示的内容
//     会整体错位（用户的截图：透过水滴看到的是选中项上方那一格）。
//   · 这里供 `Paint..shader` 用：采样源是 Dart 侧显式传入的一张图（Dock 图标层
//     的抓图），而 fragCoord 是画布局部逻辑坐标，两者都由我们算，没有引擎
//     插入的偏移，所以像素级对齐。
//
// 三件事叠在一起才像「隔着水看」：
//   ① 内部放大（uDepth）：不只是边缘弯，中间也把图标放大一点；
//   ② 边缘弯折（uHeight/uAmount）：一圈水膜，越贴边折得越狠；
//   ③ 7 通道色散（uChromatic）：四角出现彩虹，只在按住时开。
//
// uniform 顺序即 setFloat 的槽位顺序，改顺序必须同步 Dart 侧
// （lib/ui/glass/glass_dock.dart 的 DockLensPainter）。

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;         // 0,1   组件局部逻辑尺寸
uniform vec2 uCenter;       // 2,3   组件中心在内容坐标系里的位置（逻辑）
uniform vec2 uWarp;         // 4,5   局部 → 内容的缩放（外层 Transform.scale）
uniform vec2 uContentSize;  // 6,7   内容图的像素尺寸
uniform vec4 uRadii;        // 8..11 四角半径（逻辑）TL / TR / BR / BL
uniform float uHeight;      // 12    折射高度（逻辑）
uniform float uAmount;      // 13    折射位移（逻辑，负 = 向内）
uniform float uDepth;       // 14    内部放大倍率
uniform float uChromatic;   // 15    色散强度（0 = 关）
uniform float uScale;       // 16    逻辑 → 内容像素的倍率（dpr）

uniform sampler2D uContent; // sampler 0

out vec4 fragColor;

float radiusAt(vec2 coord, vec4 radii) {
    if (coord.x >= 0.0) {
        if (coord.y <= 0.0) return radii.y;
        else return radii.z;
    } else {
        if (coord.y <= 0.0) return radii.x;
        else return radii.w;
    }
}

float sdRoundedRect(vec2 coord, vec2 halfSize, float radius) {
    vec2 cornerCoord = abs(coord) - (halfSize - vec2(radius));
    float outside = length(max(cornerCoord, 0.0)) - radius;
    float inside = min(max(cornerCoord.x, cornerCoord.y), 0.0);
    return outside + inside;
}

vec2 gradSdRoundedRect(vec2 coord, vec2 halfSize, float radius) {
    vec2 cornerCoord = abs(coord) - (halfSize - vec2(radius));
    if (cornerCoord.x >= 0.0 || cornerCoord.y >= 0.0) {
        return sign(coord) * normalize(max(cornerCoord, 0.0) + vec2(1e-6));
    }
    float gradX = step(cornerCoord.y, cornerCoord.x);
    return sign(coord) * vec2(gradX, 1.0 - gradX);
}

float circleMap(float x) {
    return 1.0 - sqrt(max(0.0, 1.0 - x * x));
}

vec4 sampleDock(vec2 dockCoord) {
    vec2 uv = (dockCoord * uScale) / uContentSize;
#ifdef IMPELLER_TARGET_OPENGLES
    uv.y = 1.0 - uv.y;
#endif
    return texture(uContent, clamp(uv, vec2(0.0), vec2(1.0)));
}

void main() {
    vec2 coord = FlutterFragCoord().xy;
    vec2 halfSize = uSize * 0.5;
    vec2 centered = coord - halfSize;
    float radius = min(radiusAt(centered, uRadii), min(halfSize.x, halfSize.y));

    float sd = sdRoundedRect(centered, halfSize, radius);
    if (sd >= 0.0) {
        // 轮廓外（正常情况下已被 ClipPath 裁掉）。
        fragColor = vec4(0.0);
        return;
    }
    sd = min(sd, 0.0);

    // ① 内部放大：以中心为原点收缩采样坐标，等于把图标放大 1/(1-uDepth)。
    vec2 local = coord;
    if (uDepth != 0.0) {
        local = halfSize + centered * (1.0 - uDepth);
    }

    // ② 边缘弯折：水膜厚 uHeight，越贴边位移越大。
    float band = (uHeight > 0.0) ? (1.0 - (-sd) / uHeight) : 0.0;
    vec2 disp = vec2(0.0);
    if (band > 0.0) {
        float d = circleMap(clamp(band, 0.0, 1.0)) * uAmount;
        float gradRadius = min(radius * 1.5, min(halfSize.x, halfSize.y));
        disp = d * normalize(gradSdRoundedRect(centered, halfSize, gradRadius));
        local += disp;
    }

    // 局部坐标 → 内容坐标（补偿外层 Transform.scale）。
    vec2 dockCoord = uCenter + (local - halfSize) * uWarp;

    if (uChromatic <= 0.0) {
        fragColor = sampleDock(dockCoord);
        return;
    }

    // ③ 色散：四角极值、边中为零，朝 45° 象限铺开 7 个采样。
    float intensity =
        uChromatic * ((centered.x * centered.y) / (halfSize.x * halfSize.y));
    vec2 spread = (disp * uWarp) * intensity;

    vec4 color = vec4(0.0);

    vec4 red = sampleDock(dockCoord + spread);
    color.r += red.r / 3.5;
    color.a += red.a / 7.0;

    vec4 orange = sampleDock(dockCoord + spread * (2.0 / 3.0));
    color.r += orange.r / 3.5;
    color.g += orange.g / 7.0;
    color.a += orange.a / 7.0;

    vec4 yellow = sampleDock(dockCoord + spread * (1.0 / 3.0));
    color.r += yellow.r / 3.5;
    color.g += yellow.g / 3.5;
    color.a += yellow.a / 7.0;

    vec4 green = sampleDock(dockCoord);
    color.g += green.g / 3.5;
    color.a += green.a / 7.0;

    vec4 cyan = sampleDock(dockCoord - spread * (1.0 / 3.0));
    color.g += cyan.g / 3.5;
    color.b += cyan.b / 3.0;
    color.a += cyan.a / 7.0;

    vec4 blue = sampleDock(dockCoord - spread * (2.0 / 3.0));
    color.b += blue.b / 3.0;
    color.a += blue.a / 7.0;

    vec4 purple = sampleDock(dockCoord - spread);
    color.r += purple.r / 7.0;
    color.b += purple.b / 3.0;
    color.a += purple.a / 7.0;

    fragColor = color;
}
```

> **色散的坑**：alpha 行恒为 `1/7` 累加（预乘空间），不要为了让颜色和权重对齐去改 alpha 分母——改成 1/3 之类会把 RGB 压成灰。这是照抄 demo 的权重，别自作聪明。色散位移要封顶 ≤4px，否则四角彩虹拖成条。

### 3.2 `shaders/glass_highlight.frag` —— 方向性轮廓高光

用 SDF 梯度在 45° 方向取点积，`pow(abs(d), falloff)` 得到沿光方向渐弱、背光侧渐强的环形亮度；由 Dart 以 1~2px 描边 + 轻微 blur 画在形状上。

```glsl
#version 460 core

// 方向性边缘高光：与 Kyant0/Backdrop 的 DefaultHighlightShaderString 同构。
//
// 用 SDF 梯度在 45° 方向上取点积，pow(abs(d), falloff) 得到沿光方向渐弱、
// 背光侧渐强的环形亮度；由 Dart 侧以 1~2px 描边 + 轻微 blur 画在形状上。

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize; // 0,1
uniform vec4 uRadii; // 2..5
uniform vec4 uColor; // 6..9  （预乘）
uniform float uAngle; // 10  弧度
uniform float uFalloff; // 11

out vec4 fragColor;

float radiusAt(vec2 coord, vec4 radii) {
    if (coord.x >= 0.0) {
        if (coord.y <= 0.0) return radii.y;
        else return radii.z;
    } else {
        if (coord.y <= 0.0) return radii.x;
        else return radii.w;
    }
}

float sdRoundedRect(vec2 coord, vec2 halfSize, float radius) {
    vec2 cornerCoord = abs(coord) - (halfSize - vec2(radius));
    float outside = length(max(cornerCoord, 0.0)) - radius;
    float inside = min(max(cornerCoord.x, cornerCoord.y), 0.0);
    return outside + inside;
}

vec2 gradSdRoundedRect(vec2 coord, vec2 halfSize, float radius) {
    vec2 cornerCoord = abs(coord) - (halfSize - vec2(radius));
    if (cornerCoord.x >= 0.0 || cornerCoord.y >= 0.0) {
        return sign(coord) * normalize(max(cornerCoord, 0.0));
    } else {
        float gradX = step(cornerCoord.y, cornerCoord.x);
        return sign(coord) * vec2(gradX, 1.0 - gradX);
    }
}

void main() {
    vec2 coord = FlutterFragCoord().xy;
    vec2 halfSize = uSize * 0.5;
    vec2 centeredCoord = coord - halfSize;
    float radius = radiusAt(centeredCoord, uRadii);

    float gradRadius = min(radius * 1.5, min(halfSize.x, halfSize.y));
    vec2 grad = gradSdRoundedRect(centeredCoord, halfSize, gradRadius);
    vec2 normal = vec2(cos(uAngle), sin(uAngle));
    float d = dot(grad, normal);
    float intensity = pow(abs(d), uFalloff);
    fragColor = uColor * intensity;
}
```

> **高光是 Stroke 不是填充**：Dart 侧用 `PaintingStyle.stroke` + `blendMode: plus` + 0.25 模糊。颜色要**预乘**（`c.r * a` 等）再传，否则 plus 混合在预乘空间累加时会把暗部提亮成灰。

### 3.3 `shaders/glass_realtime.frag` —— 实时背景折射（可选）

> 供 `ImageFilter.shader` 用，引擎每帧把玻璃背后的真实画面注入 sampler。**这个着色器不能用在 Dock 选择器上**（纹理原点由引擎决定 → 错位），只用于 `GlassSurface(live: true)`。Dock 容器层 `live` 为 false，不构建这条链，所以拷过来不改也能跑。这里是项目现役完整源码。

```glsl
#version 460 core

// 实时背景折射 + 7 通道色散 —— 供 BackdropFilter(imageFilter: ImageFilter.shader) 使用。
//
// 与 Kyant0/AndroidLiquidGlass 的 RoundedRectRefractionWithDispersionShaderString
// （AGSL）逐行同构；区别只在输入来源：
//   · AGSL  : uniform shader content; content.eval(coord)
//   · Flutter: uniform sampler2D uInput; texture(uInput, uv)（引擎每帧注入真实背景）
// 因此移动时看到的是背后内容的**实时**折射，而不是一次性截图。
//
// ImageFilter.shader 的硬性约定（见 sky_engine/painting.dart:4426）：
//   · 第一个 uniform 必须是 vec2，引擎填入 bound texture 尺寸（像素）；
//   · 第一个 sampler2D 由引擎填入 filter input（实时背景）；
//   · setFloat 的下标忽略 sampler，按声明顺序：uSize=0,1 / uRadii=2..5 /
//     uHeight=6 / uAmount=7 / uDepth=8 / uChromatic=9。
//     顺序错 = release 直接崩（setFloat 越界），单测 glass_shader_test 会抓。
//   · uv = coord / uSize 要求两者同单位：作为 imageFilter 时 fragCoord 与
//     uSize 都是纹理像素（引擎 runtime_effect_filter_contents.cc 里
//     `geom = Rect::MakeSize(texture_size)` 且 uniform 写的是 texture size），
//     Dart 侧半径 / 折射量按 dpr 放大即可，shader 里不再二次换算。
//   · GLES 后端 y 轴相反，采样前翻转 uv.y（Vulkan/Metal 不需要）。

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;       // 0,1  引擎填：输入纹理像素尺寸
uniform vec4 uRadii;      // 2..5 四角半径（像素）TL / TR / BR / BL
uniform float uHeight;    // 6    折射高度（像素）
uniform float uAmount;    // 7    折射位移（像素，负 = 向内）
uniform float uDepth;     // 8    内部放大倍率（0.06 → 内容看大 6%；0 = 只弯边缘）
uniform float uChromatic; // 9    色散强度（0 = 关）

uniform sampler2D uInput; // 引擎填：实时背景

out vec4 fragColor;

float radiusAt(vec2 centeredCoord, vec4 radii) {
    if (centeredCoord.x >= 0.0) {
        if (centeredCoord.y <= 0.0) return radii.y;
        else return radii.z;
    } else {
        if (centeredCoord.y <= 0.0) return radii.x;
        else return radii.w;
    }
}

float sdRoundedRect(vec2 coord, vec2 halfSize, float radius) {
    vec2 cornerCoord = abs(coord) - (halfSize - vec2(radius));
    float outside = length(max(cornerCoord, 0.0)) - radius;
    float inside = min(max(cornerCoord.x, cornerCoord.y), 0.0);
    return outside + inside;
}

vec2 gradSdRoundedRect(vec2 coord, vec2 halfSize, float radius) {
    vec2 cornerCoord = abs(coord) - (halfSize - vec2(radius));
    if (cornerCoord.x >= 0.0 || cornerCoord.y >= 0.0) {
        return sign(coord) * normalize(max(cornerCoord, 0.0) + vec2(1e-6));
    }
    float gradX = step(cornerCoord.y, cornerCoord.x);
    return sign(coord) * vec2(gradX, 1.0 - gradX);
}

float circleMap(float x) {
    return 1.0 - sqrt(max(0.0, 1.0 - x * x));
}

vec4 sampleAt(vec2 coord) {
    vec2 uv = coord / uSize;
#ifdef IMPELLER_TARGET_OPENGLES
    uv.y = 1.0 - uv.y;
#endif
    return texture(uInput, clamp(uv, vec2(0.0), vec2(1.0)));
}

void main() {
    // 统一到**像素**空间：后面所有 SDF / 边带都按像素算。
    vec2 coord = FlutterFragCoord().xy;
    // 两条通道全关：原样返回（等价于一块透明玻璃）。
    if (uHeight <= 0.0 && uDepth == 0.0) {
        fragColor = sampleAt(coord);
        return;
    }

    vec2 halfSize = uSize * 0.5;
    vec2 centeredCoord = coord - halfSize;
    // 半径收敛到短边一半：胶囊、小方块、超大圆角都走同一条路径，
    // 否则 radius > halfSize 时 SDF 会算出负距离，整块玻璃变成一圈色带。
    float radius = min(radiusAt(centeredCoord, uRadii), min(halfSize.x, halfSize.y));

    float sd = sdRoundedRect(centeredCoord, halfSize, radius);
    if (sd >= 0.0) {
        // 轮廓外（正常情况下已经被 ClipPath 裁掉了）。
        fragColor = sampleAt(coord);
        return;
    }
    sd = min(sd, 0.0);

    // ① 内部放大：水滴是一块凸透镜，**中间**也在把图标放大，不只是边缘弯。
    //    以中心为原点把采样坐标收缩 (1-uDepth)，等效于背后内容放大
    //    1/(1-uDepth) 倍。
    vec2 refractedCoord = coord;
    if (uDepth != 0.0) {
        refractedCoord = halfSize + centeredCoord * (1.0 - uDepth);
    }

    // ② 边缘弯折：uHeight 厚的边带里按 circleMap 向内收，越贴边越狠，
    //    形成一圈「水膜」凸边。中心（-sd >= uHeight）d = 0，不受影响。
    float band = uHeight > 0.0 ? (1.0 - (-sd) / uHeight) : 0.0;
    float d = 0.0;
    vec2 grad = vec2(0.0);
    if (band > 0.0) {
        d = circleMap(clamp(band, 0.0, 1.0)) * uAmount;
        float gradRadius = min(radius * 1.5, min(halfSize.x, halfSize.y));
        grad = normalize(gradSdRoundedRect(centeredCoord, halfSize, gradRadius));
        refractedCoord += d * grad;
    }

    if (uChromatic <= 0.0) {
        fragColor = sampleAt(refractedCoord);
        return;
    }

    float dispersionIntensity =
        uChromatic * ((centeredCoord.x * centeredCoord.y) / (halfSize.x * halfSize.y));
    vec2 dispersedCoord = d * grad * dispersionIntensity;

    vec4 color = vec4(0.0);

    vec4 red = sampleAt(refractedCoord + dispersedCoord);
    color.r += red.r / 3.5;
    color.a += red.a / 7.0;

    vec4 orange = sampleAt(refractedCoord + dispersedCoord * (2.0 / 3.0));
    color.r += orange.r / 3.5;
    color.g += orange.g / 7.0;
    color.a += orange.a / 7.0;

    vec4 yellow = sampleAt(refractedCoord + dispersedCoord * (1.0 / 3.0));
    color.r += yellow.r / 3.5;
    color.g += yellow.g / 3.5;
    color.a += yellow.a / 7.0;

    vec4 green = sampleAt(refractedCoord);
    color.g += green.g / 3.5;
    color.a += green.a / 7.0;

    vec4 cyan = sampleAt(refractedCoord - dispersedCoord * (1.0 / 3.0));
    color.g += cyan.g / 3.5;
    color.b += cyan.b / 3.0;
    color.a += cyan.a / 7.0;

    vec4 blue = sampleAt(refractedCoord - dispersedCoord * (2.0 / 3.0));
    color.b += blue.b / 3.0;
    color.a += blue.a / 7.0;

    vec4 purple = sampleAt(refractedCoord - dispersedCoord);
    color.r += purple.r / 7.0;
    color.b += purple.b / 3.0;
    color.a += purple.a / 7.0;

    fragColor = color;
}

```

> uniform 顺序是硬契约：改声明顺序必须同步 `GlassSurface._buildFilter` 里的 `setFloat` 下标；GLES 后端要翻 `uv.y`（见 `sampleAt`）。


---

## 4. Dart 源码

下面按依赖顺序给出：`lens.dart`（着色器加载 + 数学 + 数据类）→ `glass_motion.dart`（手感）→ `glass_surface.dart`（容器玻璃）→ `glass_dock.dart`（主体）。均为项目现役源码，可直接复制。

### 4.1 `lib/ui/glass/lens.dart` —— 着色器加载器、折射数学、参数数据类

```dart
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 着色器程序缓存。程序只编一次，每个玻璃面持有自己的 shader 实例。
class GlassShaders {
  GlassShaders._();

  static ui.FragmentProgram? _lens;
  static ui.FragmentProgram? _realtime;
  static ui.FragmentProgram? _highlight;
  static ui.FragmentProgram? _water;
  static Future<void>? _loading;

  static bool get isReady =>
      _lens != null && _realtime != null && _highlight != null;

  /// 幂等加载。失败时保持 [isReady] == false，玻璃退回纯色托底。
  static Future<void> ensure() {
    final pending = _loading;
    if (pending != null) return pending;
    final f = _load();
    _loading = f;
    return f;
  }

  static Future<void> _load() async {
    try {
      final lens = await ui.FragmentProgram.fromAsset(
        'shaders/glass_lens.frag',
      );
      _lens = lens;
    } catch (_) {}
    try {
      final realtime = await ui.FragmentProgram.fromAsset(
        'shaders/glass_realtime.frag',
      );
      final highlight = await ui.FragmentProgram.fromAsset(
        'shaders/glass_highlight.frag',
      );
      _realtime = realtime;
      _highlight = highlight;
    } catch (_) {
      _loading = null;
    }
    // 水膜着色器独立加载：它只给 Dock 选择器用，失败也只影响那一个水滴。
    try {
      _water = await ui.FragmentProgram.fromAsset('shaders/glass_water.frag');
    } catch (_) {}
  }

  static ui.FragmentShader? newLens() => _lens?.fragmentShader();
  static ui.FragmentShader? newRealtime() => _realtime?.fragmentShader();
  static ui.FragmentShader? newHighlight() => _highlight?.fragmentShader();
  static ui.FragmentShader? newWater() => _water?.fragmentShader();
  static bool get isWaterReady => _water != null;
}

/// 折射数学。全部静态，便于单测直接断言（与着色器里的公式同值）。
class LensMath {
  LensMath._();

  static double hypot(double a, double b) => math.sqrt(a * a + b * b);

  static double sdRoundedRect(double x, double y, double halfWidth,
      double halfHeight, double radius) {
    final r = math.min(radius, math.min(halfWidth, halfHeight));
    final cx = x.abs() - (halfWidth - r);
    final cy = y.abs() - (halfHeight - r);
    final outside = hypot(math.max(cx, 0.0), math.max(cy, 0.0)) - r;
    final inside = math.min(math.max(cx, cy), 0.0);
    return outside + inside;
  }

  static Offset sdGradient(double x, double y, double halfWidth,
      double halfHeight, double radius) {
    final r = math.min(radius, math.min(halfWidth, halfHeight));
    final cx = x.abs() - (halfWidth - r);
    final cy = y.abs() - (halfHeight - r);
    final sx = x >= 0 ? 1.0 : -1.0;
    final sy = y >= 0 ? 1.0 : -1.0;
    if (cx >= 0 || cy >= 0) {
      final vx = math.max(cx, 0.0);
      final vy = math.max(cy, 0.0);
      final len = hypot(vx, vy);
      if (len == 0) return Offset(sx, 0);
      return Offset(sx * vx / len, sy * vy / len);
    }
    final gx = cx >= cy ? 1.0 : 0.0;
    return Offset(sx * gx, sy * (1.0 - gx));
  }

  static double circleMap(double x) {
    final t = x.clamp(0.0, 1.0);
    return 1.0 - math.sqrt(math.max(0.0, 1.0 - t * t));
  }

  static Offset displacement({
    required double x, required double y,
    required double halfWidth, required double halfHeight,
    required double radius,
    required double refractionHeight, required double refractionAmount,
    double depthEffect = 0,
  }) {
    if (refractionHeight <= 0 || refractionAmount <= 0) return Offset.zero;
    final r = math.min(radius, math.min(halfWidth, halfHeight));
    final sd = sdRoundedRect(x, y, halfWidth, halfHeight, r);
    if (-sd >= refractionHeight) return Offset.zero;
    final depth = math.min(sd, 0.0);
    final t = 1.0 - (-depth) / refractionHeight;
    final d = -circleMap(t) * refractionAmount;
    final gradRadius = math.min(r * 1.5, math.min(halfWidth, halfHeight));
    var g = sdGradient(x, y, halfWidth, halfHeight, gradRadius);
    if (depthEffect != 0) {
      final len = hypot(x, y);
      if (len > 0) {
        g = Offset(g.dx + depthEffect * x / len, g.dy + depthEffect * y / len);
      }
    }
    final gl = hypot(g.dx, g.dy);
    if (gl == 0) return Offset.zero;
    return Offset(d * g.dx / gl, d * g.dy / gl);
  }

  static double dispersionIntensity({
    required double x, required double y,
    required double halfWidth, required double halfHeight,
  }) {
    final denom = math.max(1e-3, halfWidth * halfHeight);
    return (x * y) / denom;
  }

  static double highlightIntensity({
    required double x, required double y,
    required double halfWidth, required double halfHeight,
    required double radius,
    required double angleRadians, required double falloff,
  }) {
    final gradRadius = math.min(radius * 1.5, math.min(halfWidth, halfHeight));
    final g = sdGradient(x, y, halfWidth, halfHeight, gradRadius);
    final d = g.dx * math.cos(angleRadians) + g.dy * math.sin(angleRadians);
    return math.pow(d.abs(), math.max(0.01, falloff)).toDouble();
  }

  /// 色散的 7 个采样倍率（相对基础位移），从红到紫。
  static const List<double> dispersionOffsets = <double>[
    1.0, 2.0 / 3.0, 1.0 / 3.0, 0.0, -1.0 / 3.0, -2.0 / 3.0, -1.0,
  ];
}

/// 轮廓高光参数（对齐 Highlight.Default）。
@immutable
class GlassHighlight {
  final Color color;
  final double angleDegrees;   // 默认 45°
  final double falloff;
  final BlendMode blendMode;
  final double width;          // dp，绘制时 ×2
  final double alpha;

  const GlassHighlight({
    this.color = const Color(0x80FFFFFF),
    this.angleDegrees = 45,
    this.falloff = 1,
    this.blendMode = BlendMode.plus,
    this.width = 0.5,
    this.alpha = 1,
  });

  GlassHighlight copyWith({Color? color, double? alpha, double? width}) =>
      GlassHighlight(
        color: color ?? this.color,
        angleDegrees: angleDegrees,
        falloff: falloff,
        blendMode: blendMode,
        width: width ?? this.width,
        alpha: alpha ?? this.alpha,
      );

  static const GlassHighlight none = GlassHighlight(color: Color(0x00000000));

  @override
  bool operator ==(Object other) =>
      other is GlassHighlight &&
      other.color == color && other.angleDegrees == angleDegrees &&
      other.falloff == falloff && other.blendMode == blendMode &&
      other.width == width && other.alpha == alpha;

  @override
  int get hashCode =>
      Object.hash(color, angleDegrees, falloff, blendMode, width, alpha);
}

/// 内阴影参数（对齐 InnerShadow.Default：默认从顶部往下压）。
@immutable
class GlassInnerShadow {
  final double radius;
  final Offset offset;
  final Color color;
  final double alpha;

  const GlassInnerShadow({
    this.radius = 12,
    this.offset = const Offset(0, 6),
    this.color = const Color(0xFF000000),
    this.alpha = 1,
  });

  static const GlassInnerShadow none = GlassInnerShadow(alpha: 0);

  @override
  bool operator ==(Object other) =>
      other is GlassInnerShadow &&
      other.radius == radius && other.offset == offset &&
      other.color == color && other.alpha == alpha;

  @override
  int get hashCode => Object.hash(radius, offset, color, alpha);
}
```

> 移植时可以只保留 `GlassShaders`、`GlassHighlight`、`GlassInnerShadow`；`LensMath` 是给单测断言折射公式用的，运行路径不调用（折射在 GPU 算），但建议保留以便验证。

### 4.2 `lib/ui/glass/glass_motion.dart` —— 手感层（DampedDrag + GlassGlow）

```dart
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';

double glassTanh(double x) {
  final e = math.exp((2 * x).clamp(-16.0, 16.0));
  return (e - 1) / (e + 1);
}

SpringDescription _spring(double ratio, double stiffness) =>
    SpringDescription.withDampingRatio(
      mass: 1, stiffness: stiffness, ratio: ratio,
    );

/// 阻尼拖拽：Dock 选择器 / 开关 / 滑杆共用。
class DampedDrag extends ChangeNotifier {
  DampedDrag({
    required TickerProvider vsync,
    required this.minValue,
    required this.maxValue,
    required double initialValue,
    this.visibilityThreshold = 0.001,
    this.initialScale = 1,
    this.pressedScale = 1.39,
    this.onDragStopped,
  }) : _target = initialValue.clamp(minValue, maxValue),
       _value = AnimationController.unbounded(
         vsync: vsync,
         value: initialValue.clamp(minValue, maxValue),
       ),
       _velocity = AnimationController.unbounded(vsync: vsync),
       _press = AnimationController.unbounded(vsync: vsync),
       _scaleX = AnimationController.unbounded(
         vsync: vsync, value: initialScale,
       ),
       _scaleY = AnimationController.unbounded(
         vsync: vsync, value: initialScale,
       ) {
    for (final c in _controllers) {
      c.addListener(notifyListeners);
    }
  }

  final double minValue;
  final double maxValue;
  final double visibilityThreshold;
  final double initialScale;
  final double pressedScale;
  final VoidCallback? onDragStopped;

  late final AnimationController _value;
  late final AnimationController _velocity;
  late final AnimationController _press;
  late final AnimationController _scaleX;
  late final AnimationController _scaleY;

  double _target;
  bool _releasePending = false;

  List<AnimationController> get _controllers => <AnimationController>[
    _value, _velocity, _press, _scaleX, _scaleY,
  ];

  double get value => _value.value;
  double get targetValue => _target;

  double get progress {
    final span = maxValue - minValue;
    if (span.abs() < 1e-9) return 0;
    return ((_value.value - minValue) / span).clamp(0.0, 1.0);
  }

  double get pressProgress => _press.value.clamp(0.0, 1.5);
  double get scaleX => _scaleX.value;
  double get scaleY => _scaleY.value;
  double get velocity => _velocity.value;

  final List<(int, double)> _samples = <(int, double)>[];

  void _animateTo(AnimationController c, double target, SpringDescription s,
      {double threshold = 0.001}) {
    c.animateWith(SpringSimulation(
      s, c.value, target, c.velocity,
      tolerance: Tolerance(distance: threshold, velocity: threshold * 10),
    ));
  }

  void press() {
    _samples.clear();
    _animateTo(_press, 1, _spring(1, 1000));
    _animateTo(_scaleX, pressedScale, _spring(0.6, 250));
    _animateTo(_scaleY, pressedScale, _spring(0.7, 250));
  }

  void release() {
    if (_releasePending) return;
    _releasePending = true;
    // 立刻回弹：值是独立弹簧，回弹压力不会打断它的飞行轨迹。
    // （不挂 Timer 也不等 value 停稳 —— 弹簧 tolerance 可能永不收敛，
    //   一旦卡死，后续所有 release 都会被吞掉。）
    _finishRelease();
  }

  void _finishRelease() {
    _releasePending = false;
    _animateTo(_press, 0, _spring(1, 1000));
    _animateTo(_scaleX, initialScale, _spring(0.6, 250));
    _animateTo(_scaleY, initialScale, _spring(0.7, 250));
    onDragStopped?.call();
  }

  /// 松手吸附：把值弹簧推到最近的档位。必须无条件调用，不能依赖
  /// onDragStopped 里的 onChanged —— 停在两格之间偏一点、round() 又落回
  /// 原来那一项时 onChanged 不触发，选择器会永久停在非整数位置。
  void snapTo(double v) {
    _target = v.clamp(minValue, maxValue);
    _animateTo(_value, _target, _spring(0.95, 480));
    if (velocity != 0) _animateTo(_velocity, 0, _spring(0.5, 300));
  }

  /// 拖动中：值必须 1:1 跟着手指走（弹簧只在松手吸附时用）。
  void updateValue(double v) {
    final target = v.clamp(minValue, maxValue);
    _target = target;
    _value.value = target;
    _trackVelocity(target);
  }

  void animateToValue(double v) {
    _target = v.clamp(minValue, maxValue);
    _releasePending = false;
    press();
    _animateTo(_value, _target, _spring(1, 1000),
        threshold: visibilityThreshold);
    if (velocity != 0) _animateTo(_velocity, 0, _spring(0.5, 300));
    _finishReleaseDelayed();
  }

  void _finishReleaseDelayed() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _animateTo(_press, 0, _spring(1, 1000));
      _animateTo(_scaleX, initialScale, _spring(0.6, 250));
      _animateTo(_scaleY, initialScale, _spring(0.7, 250));
    });
  }

  void _trackVelocity(double v) {
    final now = DateTime.now().microsecondsSinceEpoch;
    _samples.add((now, v));
    while (_samples.length > 8) { _samples.removeAt(0); }
    if (_samples.length < 2) return;
    final first = _samples.first;
    final dt = (now - first.$1) / 1e6;
    if (dt <= 0) return;
    final span = math.max(1e-6, maxValue - minValue);
    final raw = (v - first.$2) / dt / span;
    _animateTo(_velocity, raw.clamp(-8.0, 8.0), _spring(0.5, 300));
  }

  @override
  void dispose() {
    for (final c in _controllers) { c.dispose(); }
    super.dispose();
  }
}

/// 手指跟随的液态高光：白色径向光斑 + 一层整体提亮，plus 混合。
class GlassGlow extends StatelessWidget {
  final double progress;
  final Offset position;
  final Widget? child;

  const GlassGlow({
    super.key, required this.progress, required this.position, this.child,
  });

  @override
  Widget build(BuildContext context) {
    if (progress <= 0) return child ?? const SizedBox.expand();
    return CustomPaint(
      foregroundPainter: GlassGlowPainter(
        progress: progress.clamp(0.0, 1.0), position: position,
      ),
      child: child,
    );
  }
}

class GlassGlowPainter extends CustomPainter {
  final double progress;
  final Offset position;

  const GlassGlowPainter({required this.progress, required this.position});

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0 || size.isEmpty) return;
    final p = Offset(
      position.dx.clamp(0.0, size.width),
      position.dy.clamp(0.0, size.height),
    );
    // 不要用 clipRect(Rect.fromCircle(...)) 收窄合成面积：圆的外接框是方形，
    // 那笔 0.08 白色 plus 会在光斑四周铺出硬边方框。画满整块，靠外层
    // ClipRRect(胶囊) 收边。
    final radius = math.max(1.0, size.shortestSide * 1.5);
    canvas.drawRect(Offset.zero & size, Paint()
      ..color = Colors.white.withValues(alpha: 0.08 * progress)
      ..blendMode = BlendMode.plus);
    canvas.drawRect(Offset.zero & size, Paint()
      ..shader = ui.Gradient.radial(
        p, radius,
        <Color>[
          Colors.white.withValues(alpha: 0.15 * progress),
          Colors.white.withValues(alpha: 0.0),
        ],
        <double>[0.5, 1.0],
      )
      ..blendMode = BlendMode.plus);
  }

  @override
  bool shouldRepaint(covariant GlassGlowPainter old) =>
      old.progress != progress || old.position != position;
}
```

### 4.3 `lib/ui/glass/glass_surface.dart` —— 容器玻璃层

> 文件里有 `GlassBackdrop`/`GlassScope`（旧快照兼容层）、`GlassPainter`（旧快照绘制器）。Dock 只用 `GlassSurface` + `GlassBlur` + `GlassHighlight`。下面保留完整的 `GlassSurface` 与其依赖，省略旧快照的 `GlassPainter`（不影响运行）。

```dart
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'lens.dart';

abstract class GlassEffect { const GlassEffect(); }

/// 高斯模糊（逻辑像素 sigma）。
class GlassBlur extends GlassEffect {
  final double sigma;
  const GlassBlur(this.sigma);
}

/// 向下传递背景来源（Dock 实时路径不依赖它，保留以兼容旧调用）。
class GlassBackdrop {
  GlassBackdrop({required this.key});
  final GlobalKey key;
  int revision = 0;
  bool get isReady => true;
  Future<ui.Image>? capture(double dpr) => null;
  void invalidate() {}
}

class GlassScope extends InheritedWidget {
  final GlassBackdrop? backdrop;
  const GlassScope({super.key, required this.backdrop, required super.child});
  static GlassBackdrop? backdropOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassScope>()?.backdrop;
  @override
  bool updateShouldNotify(GlassScope old) => old.backdrop != backdrop;
}

/// 玻璃表面：背后内容实时折射 + 模糊，表面色，高光 / 内阴影 / 投影。
class GlassSurface extends StatefulWidget {
  final double radius;
  final List<GlassEffect> effects;
  final double refractionHeight;
  final double refractionAmount;
  final double depthEffect;
  final bool chromatic;
  final GlassHighlight highlight;
  final GlassInnerShadow innerShadow;
  final Color? shadowColor;
  final double shadowBlur;
  final Offset shadowOffset;
  final Color? surfaceColor;
  final Color fallbackColor;
  final Path Function(Size size)? pathBuilder;
  final Widget? child;

  /// 是否启用实时折射着色器。只有大块玻璃该开；小开关全开会拖死 GPU。
  /// Dock 容器层不开（只 blur + 表面色）。
  final bool live;

  const GlassSurface({
    super.key,
    this.radius = 32,
    this.effects = const <GlassEffect>[],
    this.refractionHeight = 24,
    this.refractionAmount = 24,
    this.depthEffect = 0,
    this.chromatic = false,
    this.highlight = const GlassHighlight(),
    this.innerShadow = GlassInnerShadow.none,
    this.shadowColor,
    this.shadowBlur = 16,
    this.shadowOffset = const Offset(0, 6),
    this.surfaceColor,
    this.fallbackColor = const Color(0x33FFFFFF),
    this.pathBuilder,
    this.child,
    this.live = false,
  });

  @override
  State<GlassSurface> createState() => _GlassSurfaceState();
}

class _GlassSurfaceState extends State<GlassSurface> {
  ui.FragmentShader? _lens;
  ui.FragmentShader? _hl;

  /// 滤镜缓存：ImageFilter 没有值相等，重建一次就是新对象，BackdropFilter
  /// 会当成换了滤镜 → 重分配离屏缓冲 + 重跑整条链。参数没变就复用旧的。
  ui.ImageFilter? _filterCache;
  String _filterSig = '';

  @override
  void initState() {
    super.initState();
    _createShaders();
    if (!GlassShaders.isReady) {
      GlassShaders.ensure().then((_) {
        if (!mounted) return;
        setState(() => _createShaders());
      });
    }
  }

  void _createShaders() {
    _lens?.dispose();
    _hl?.dispose();
    _lens = GlassShaders.newRealtime();
    _hl = GlassShaders.newHighlight();
  }

  @override
  void dispose() {
    _lens?.dispose();
    _hl?.dispose();
    super.dispose();
  }

  /// blur ∘ lens（与 Kyant 的 effect chain 同序）。
  ui.ImageFilter? _buildFilter() {
    var sigma = 0.0;
    for (final e in widget.effects) {
      if (e is GlassBlur) sigma = e.sigma;
    }
    final shader = _lens;
    final canShader =
        widget.live && shader != null && ui.ImageFilter.isShaderFilterSupported;
    final dpr = MediaQuery.devicePixelRatioOf(context);

    final sig = '${widget.live}|$sigma|$dpr|${widget.radius}|'
        '${widget.refractionHeight}|${widget.refractionAmount}|'
        '${widget.depthEffect}|${widget.chromatic}|'
        '${identityHashCode(shader)}';
    if (sig == _filterSig) return _filterCache;
    _filterSig = sig;

    // 折射全关且不模糊：着色器只原样透传背景，等于一次全屏拷贝。
    // 直接不建 layer，静止态零 GPU 成本。
    final idle = widget.refractionHeight <= 0 &&
        widget.depthEffect == 0 && sigma <= 0;
    if (idle) return _filterCache = null;
    if (!canShader && sigma <= 0) return _filterCache = null;

    ui.ImageFilter? lensFilter;
    if (canShader) {
      // 引擎注入 uSize（纹理像素），fragCoord 与 uSize 同单位（都是像素）。
      // Dart 侧把半径/折射量按 dpr 放大成像素，shader 里不再二次换算。
      final r = widget.radius * dpr;
      shader
        ..setFloat(2, r) ..setFloat(3, r)
        ..setFloat(4, r) ..setFloat(5, r)
        ..setFloat(6, widget.refractionHeight * dpr)
        ..setFloat(7, -widget.refractionAmount * dpr)
        ..setFloat(8, widget.depthEffect)
        ..setFloat(9, widget.chromatic ? 1 : 0);
      lensFilter = ui.ImageFilter.shader(shader);
    }

    final blurFilter = sigma > 0
        ? ui.ImageFilter.blur(
            sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.clamp)
        : null;
    if (lensFilter != null && blurFilter != null) {
      return _filterCache = ui.ImageFilter.compose(
        outer: lensFilter, inner: blurFilter);
    }
    return _filterCache = lensFilter ?? blurFilter;
  }

  @override
  Widget build(BuildContext context) {
    final filter = _buildFilter();
    final child = widget.child ?? const SizedBox.expand();

    final Color surface = filter == null
        ? Color.alphaBlend(widget.surfaceColor ?? const Color(0x00000000),
            widget.fallbackColor)
        : (widget.surfaceColor ?? const Color(0x00000000));

    final shapeLayer = Positioned.fill(
      child: IgnorePointer(
        child: ClipPath(
          clipper: _PathClipper(widget.radius, widget.pathBuilder),
          child: filter != null
              ? BackdropFilter(filter: filter, child: ColoredBox(color: surface))
              : ColoredBox(color: surface),
        ),
      ),
    );

    final hasShadow = (widget.shadowColor?.a ?? 0) > 0;
    final needOverlay =
        (widget.highlight.color.a > 0 && widget.highlight.alpha > 0) ||
        (widget.innerShadow.alpha > 0 && widget.innerShadow.radius > 0);

    return Stack(
      fit: StackFit.loose,
      clipBehavior: Clip.none, // 阴影要画到形状外面
      children: [
        shapeLayer,
        child,
        if (hasShadow)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _GlassShadowPainter(
                  radius: widget.radius,
                  pathBuilder: widget.pathBuilder,
                  color: widget.shadowColor!,
                  blur: widget.shadowBlur,
                  offset: widget.shadowOffset,
                ),
              ),
            ),
          ),
        if (needOverlay)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _GlassOverlayPainter(
                  radius: widget.radius,
                  pathBuilder: widget.pathBuilder,
                  highlight: widget.highlight,
                  innerShadow: widget.innerShadow,
                  highlightShader: _hl,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 圆角矩形路径：圆角自动收敛到短边一半以内。
Path glassShape(double radius, Path Function(Size size)? builder, Size size) {
  if (builder != null) return builder(size);
  final r = math.min(radius, math.min(size.width, size.height) / 2);
  return Path()
    ..addRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(r)));
}

class _PathClipper extends CustomClipper<Path> {
  final double radius;
  final Path Function(Size size)? builder;
  const _PathClipper(this.radius, this.builder);
  @override
  Path getClip(Size size) => glassShape(radius, builder, size);
  @override
  bool shouldReclip(_PathClipper old) =>
      old.radius != radius || old.builder != builder;
}

/// 玻璃外的投影：裁掉形状内部，只让阴影留在轮廓外圈。
class _GlassShadowPainter extends CustomPainter {
  final double radius;
  final Path Function(Size size)? pathBuilder;
  final Color color;
  final double blur;
  final Offset offset;
  const _GlassShadowPainter({
    required this.radius, required this.pathBuilder, required this.color,
    required this.blur, required this.offset,
  });
  @override
  bool shouldRepaint(covariant _GlassShadowPainter old) =>
      old.radius != radius || old.color != color ||
      old.blur != blur || old.offset != offset;
  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || color.a <= 0) return;
    final shape = glassShape(radius, pathBuilder, size);
    final outside = Path.combine(
      PathOperation.difference,
      Path()..addRect((Offset.zero & size).inflate(blur * 3 + 48)),
      shape,
    );
    canvas.save();
    canvas.clipPath(outside);
    canvas.translate(offset.dx, offset.dy);
    canvas.drawPath(shape, Paint()
      ..color = color
      ..maskFilter = ui.MaskFilter.blur(
        ui.BlurStyle.normal, blur > 0 ? blur * 0.5 : 0.5));
    canvas.restore();
  }
}

/// 玻璃上面的装饰层：轮廓高光 + 内阴影。
class _GlassOverlayPainter extends CustomPainter {
  final double radius;
  final Path Function(Size size)? pathBuilder;
  final GlassHighlight highlight;
  final GlassInnerShadow innerShadow;
  final ui.FragmentShader? highlightShader;
  const _GlassOverlayPainter({
    required this.radius, required this.pathBuilder,
    required this.highlight, required this.innerShadow,
    required this.highlightShader,
  });
  @override
  bool shouldRepaint(covariant _GlassOverlayPainter old) =>
      old.radius != radius || old.highlight != highlight ||
      old.innerShadow != innerShadow ||
      old.highlightShader != highlightShader;
  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final shape = glassShape(radius, pathBuilder, size);
    final hlShader = highlightShader;
    if (hlShader != null &&
        highlight.color.a > 0 && highlight.alpha > 0 && highlight.width > 0) {
      final rr = math.min(radius, math.min(size.width, size.height) / 2);
      final c = highlight.color;
      final a = c.a * highlight.alpha;
      // 预乘：plus 混合在预乘空间累加，未预乘会把暗部提亮成灰。
      hlShader
        ..setFloat(0, size.width) ..setFloat(1, size.height)
        ..setFloat(2, rr) ..setFloat(3, rr)
        ..setFloat(4, rr) ..setFloat(5, rr)
        ..setFloat(6, c.r * a) ..setFloat(7, c.g * a)
        ..setFloat(8, c.b * a) ..setFloat(9, a)
        ..setFloat(10, highlight.angleDegrees * math.pi / 180)
        ..setFloat(11, highlight.falloff);
      canvas.save();
      canvas.clipRect(Offset.zero & size);
      canvas.drawPath(shape, Paint()
        ..shader = hlShader
        ..style = PaintingStyle.stroke
        ..strokeWidth = highlight.width * 2
        ..blendMode = highlight.blendMode
        ..maskFilter = ui.MaskFilter.blur(
          ui.BlurStyle.normal, highlight.width * 0.5));
      canvas.restore();
    }
    if (innerShadow.alpha > 0 && innerShadow.radius > 0) {
      final outer = Path()
        ..addRect((Offset.zero & size).inflate(innerShadow.radius * 3 + 32));
      final ring = Path.combine(PathOperation.difference, outer, shape);
      canvas.save();
      canvas.clipPath(shape);
      canvas.translate(-innerShadow.offset.dx, -innerShadow.offset.dy);
      canvas.drawPath(ring, Paint()
        ..color = innerShadow.color.withValues(
          alpha: innerShadow.color.a * innerShadow.alpha)
        ..maskFilter = ui.MaskFilter.blur(
          ui.BlurStyle.normal, innerShadow.radius * 0.55));
      canvas.restore();
    }
  }
}
```

### 4.4 `lib/ui/glass/glass_dock.dart` —— Dock 主体（核心）

这是最关键的文件。为便于阅读，按「painter 几何 → State 生命周期 → build 四层 → 内部 painter」顺序给全文。

```dart
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';

import '../../core/theme.dart';
import 'glass_motion.dart';
import 'glass_surface.dart';
import 'lens.dart';

@immutable
class GlassDockItem {
  final IconData icon;
  final String label;
  const GlassDockItem({required this.icon, required this.label});
}

@immutable
class _DockGlow {
  final double progress;
  final Offset position;
  const _DockGlow(this.progress, this.position);
  static const none = _DockGlow(0, Offset.zero);
}

/// 选择器的水膜：采样「图标层抓图」，按凸透镜折射 + 7 通道色散。
class DockLensPainter extends CustomPainter {
  final ui.Image? content;      // 图标层抓图（dpr 尺寸，不含按下放大）
  final ui.FragmentShader? shader;
  final Offset center;          // 水膜中心在 dock 坐标系里的位置（逻辑，已折算 grow）
  final Offset warp;            // 局部 → 内容的缩放（选择器拉伸 ÷ 图标层放大）
  final double radius;
  final double progress;        // 0 = 静息，1 = 按住
  final double dpr;

  const DockLensPainter({
    required this.content, required this.shader, required this.center,
    required this.radius, required this.progress, required this.dpr,
    this.warp = const Offset(1, 1),
  });

  // ---- 折射参数：全部乘 pressProgress，静息必须为 0 ----
  // demo LiquidBottomTabs.kt:246: lens(10f.dp.toPx()*progress, 14f.dp.toPx()*progress)
  static double bandFor(double p) => 10 * p;      // 折射边带厚度
  static double amountFor(double p) => -14 * p;   // 边带内向位移（负 = 向内）
  static double depthFor(double p) => 0.167 * p;  // 内部放大 1/(1-0.167)=1.2
  static double chromaticFor(double p) => p <= 0.02 ? 0 : p; // 色散只在按住开
  static bool drawsAt(double p) => p > 0.02;      // 静息一格不画（互斥判据）

  static double growFor(double dockWidth, double growPx, double press) =>
      dockWidth <= 0 ? 1 : 1 + (growPx / dockWidth) * press;

  /// 屏幕坐标（放大后）→ 抓图坐标（放大前）。
  static Offset shotCenterFor({
    required Offset screenCenter, required Offset dockCenter,
    required double grow,
  }) {
    if (grow <= 0) return screenCenter;
    return dockCenter + (screenCenter - dockCenter) / grow;
  }

  /// 选择器局部 → 内容的缩放：自身拉伸 ÷ 图标层的放大。
  static Offset warpFor({
    required double scaleX, required double scaleY, required double grow,
  }) {
    if (grow <= 0) return Offset(scaleX, scaleY);
    return Offset(scaleX / grow, scaleY / grow);
  }

  /// 水滴盖住的胶囊 → 抓图坐标系里的圆角矩形（= 可见图标层要挖的洞）。
  /// 圆角必须仿射地跟着 (sx,sy) 走，否则四角差一条月牙。
  static RRect holeFor({
    required Offset dockCenter, required Offset selectorCenter,
    required double selectorWidth, required double selectorHeight,
    required double radius, required double scaleX, required double scaleY,
    required double grow,
  }) {
    final g = grow <= 0 ? 1.0 : grow;
    final c = shotCenterFor(
      screenCenter: selectorCenter, dockCenter: dockCenter, grow: g);
    final w = math.max(selectorWidth * scaleX / g, 1.0);
    final h = math.max(selectorHeight * scaleY / g, 1.0);
    final r = math.min(radius, math.min(selectorWidth, selectorHeight) / 2);
    final rx = math.min(r * scaleX.abs() / g, w / 2);
    final ry = math.min(r * scaleY.abs() / g, h / 2);
    return RRect.fromRectAndRadius(
      Rect.fromCenter(center: c, width: w, height: h),
      Radius.elliptical(rx, ry),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final img = content;
    final sh = shader;
    if (img == null || sh == null || size.isEmpty) return;
    final w = size.width, h = size.height;
    final r = math.min(radius, math.min(w, h) / 2);
    final p = progress.clamp(0.0, 1.0);
    if (!drawsAt(p)) return; // 静息一格不画，图标由真图标层提供

    sh
      ..setFloat(0, w) ..setFloat(1, h)
      ..setFloat(2, center.dx) ..setFloat(3, center.dy)
      ..setFloat(4, warp.dx) ..setFloat(5, warp.dy)
      ..setFloat(6, img.width.toDouble()) ..setFloat(7, img.height.toDouble())
      ..setFloat(8, r) ..setFloat(9, r) ..setFloat(10, r) ..setFloat(11, r)
      ..setFloat(12, bandFor(p)) ..setFloat(13, amountFor(p))
      ..setFloat(14, depthFor(p)) ..setFloat(15, chromaticFor(p))
      ..setFloat(16, dpr)
      ..setImageSampler(0, img);
    canvas.drawRect(Offset.zero & size, Paint()..shader = sh);
  }

  @override
  bool shouldRepaint(covariant DockLensPainter old) =>
      old.content != content || old.shader != shader ||
      old.center != center || old.warp != warp ||
      old.radius != radius || old.progress != progress || old.dpr != dpr;
}

class GlassDock extends StatefulWidget {
  final List<GlassDockItem> items;
  final int selected;
  final ValueChanged<int> onChanged;
  final int revision; // 外部主题/布局版本变化，触发重抓图
  const GlassDock({
    super.key, required this.items, required this.selected,
    required this.onChanged, this.revision = 0,
  });
  @override
  State<GlassDock> createState() => _GlassDockState();
}

class _GlassDockState extends State<GlassDock> with TickerProviderStateMixin {
  static const double _barHeight = 64;
  static const Color _accentLight = Color(0xFF0088FF);
  static const Color _accentDark = Color(0xFF0091FF);
  static const double _innerHeight = 56;
  static const double _pad = 4;
  static const double _growPx = 16;

  late final DampedDrag _drag = DampedDrag(
    vsync: this,
    minValue: 0,
    maxValue: (widget.items.length - 1).toDouble(),
    initialValue: widget.selected.toDouble(),
    pressedScale: 78 / 56,
    onDragStopped: () {
      // 松手一律吸附到最近整档，不能只在 target != selected 时才动。
      final target = _drag.targetValue.round().clamp(0, widget.items.length - 1);
      _drag.snapTo(target.toDouble());
      if (target != widget.selected) widget.onChanged(target);
      _panel.animateWith(SpringSimulation(
        SpringDescription.withDampingRatio(mass: 1, stiffness: 300, ratio: 0.5),
        _panel.value, 0, _panel.velocity,
      ));
    },
  );

  late final AnimationController _panel = AnimationController.unbounded(vsync: this);
  late final Listenable _paint = Listenable.merge(<Listenable>[_drag, _panel]);
  final ValueNotifier<_DockGlow> _glow = ValueNotifier(_DockGlow.none);

  final GlobalKey _iconKey = GlobalKey();
  ui.Image? _icons;
  ui.FragmentShader? _water;

  String _captureSig = '';
  bool _capturing = false;
  String _lastTriedSig = '';
  int _captureTries = 0;
  static const int _maxCaptureTries = 8;

  double _width = 0;
  double _tabWidth = 0;

  @override
  void initState() {
    super.initState();
    _drag.addListener(_onTick);
    _water = GlassShaders.newWater();
    if (!GlassShaders.isWaterReady) {
      GlassShaders.ensure().then((_) {
        if (!mounted) return;
        setState(() => _water = GlassShaders.newWater());
      });
    }
  }

  void _onTick() {
    final g = _glow.value;
    if (g.progress > 0 && _tabWidth > 0) {
      _glow.value = _DockGlow(g.progress, Offset(
        _pad + (_drag.value + 0.5) * _tabWidth + _panelOffset(_width),
        _barHeight / 2));
    }
  }

  @override
  void didUpdateWidget(covariant GlassDock old) {
    super.didUpdateWidget(old);
    if (old.selected != widget.selected) {
      _drag.animateToValue(widget.selected.toDouble());
    }
  }

  @override
  void dispose() {
    _drag.removeListener(_onTick);
    _drag.dispose();
    _panel.dispose();
    _glow.dispose();
    _icons?.dispose();
    _water?.dispose();
    super.dispose();
  }

  void _onDragStart(DragStartDetails d) { _drag.press(); _setGlow(d.localPosition); }
  void _onDragUpdate(DragUpdateDetails d, double tabWidth) {
    _drag.updateValue(_drag.targetValue + d.delta.dx / tabWidth);
    _panel.value = _panel.value + d.delta.dx;
    _setGlow(d.localPosition);
  }
  void _setGlow(Offset local) {
    if (_tabWidth <= 0) return;
    _glow.value = _DockGlow(1, Offset(
      _pad + (_drag.value + 0.5) * _tabWidth + _panelOffset(_width),
      local.dy.clamp(0.0, _barHeight)));
  }

  /// demo 的 panelOffset：4dp × sign × easeOut(|offset/width|)。
  double _panelOffset(double width) {
    if (width <= 0) return 0;
    final fraction = (_panel.value / width).clamp(-1.0, 1.0);
    final sign = fraction == 0 ? 0.0 : fraction.sign;
    return 4 * sign * Curves.easeOut.transform(fraction.abs());
  }

  /// 水滴这一帧的几何。挖洞和水膜必须用同一组数字。
  _SelectorGeo _selectorGeo(double width, double tabWidth) {
    final left = _pad + _drag.value * tabWidth;
    final panel = _panelOffset(width);
    final v = _drag.velocity / 10;
    final vx = (v * 0.75).clamp(-0.2, 0.2);
    final vy = (v * 0.25).clamp(-0.2, 0.2);
    final press = _drag.pressProgress.clamp(0.0, 1.0);
    final sx = _drag.scaleX / (1 - vx);
    final sy = _drag.scaleY * (1 - vy);
    return _SelectorGeo(
      left: left, panel: panel, press: press, scaleX: sx, scaleY: sy,
      grow: DockLensPainter.growFor(width, _growPx, press),
      width: tabWidth, height: _innerHeight,
      dockWidth: width, barHeight: _barHeight);
  }

  // ---- 图标层抓图：只在内容真变了的时候跑，拖动期间 0 次 ----
  void _scheduleCapture() {
    final sig = _liveSig();
    if (sig != _lastTriedSig) { _lastTriedSig = sig; _captureTries = 0; }
    if (_icons != null && _captureSig == sig) return;
    if (_capturing) return;
    if (_captureTries >= _maxCaptureTries) return;
    _capturing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _capture(_liveSig()));
  }

  String _liveSig() =>
      '${widget.selected}|${AppColors.isDark}|'
      '${_width.round()}|${_tabWidth.toStringAsFixed(2)}';

  Future<void> _capture(String sig) async {
    try {
      final ro = _iconKey.currentContext?.findRenderObject();
      if (ro is! RenderRepaintBoundary || !mounted) { _retryLater(); return; }
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final img = await ro.toImage(pixelRatio: dpr);
      if (!mounted) { img.dispose(); return; }
      // 抓的过程中内容又变了：作废，用最新签名重抓。
      if (sig != _liveSig()) {
        img.dispose();
        _captureTries++;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scheduleCapture();
        });
        return;
      }
      final old = _icons;
      setState(() { _icons = img; _captureSig = sig; _captureTries = 0; });
      if (old != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      }
    } catch (_) {
      _retryLater();
    } finally {
      _capturing = false;
    }
  }

  /// 抓失败：清签名 + 记次数，下一帧再来（最多 8 次，避免空转）。
  void _retryLater() {
    _captureTries++;
    _captureSig = '';
    if (_captureTries < _maxCaptureTries) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scheduleCapture();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final dark = AppColors.isDark;
    final n = widget.items.length;

    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      final tabWidth = (width - _pad * 2) / n;
      _width = width;
      _tabWidth = tabWidth;
      _scheduleCapture();

      return SizedBox(height: _barHeight, child: Stack(
        key: const ValueKey('dock-stack'),
        clipBehavior: Clip.none,
        children: [
          // ① 容器：整条随按下放大，玻璃子树只建一次。
          Positioned.fill(
            child: AnimatedBuilder(
              animation: _drag,
              child: _containerLayer(dark),
              builder: (context, child) {
                final grow = DockLensPainter.growFor(
                  width, _growPx, _drag.pressProgress.clamp(0, 1));
                return Transform.scale(
                  scaleX: grow, scaleY: grow, child: child);
              },
            ),
          ),

          // ② 图标：压在水滴底下，外层 RepaintBoundary 供折射取样。
          Positioned.fill(
            key: const ValueKey('dock-icons'),
            child: AnimatedBuilder(
              animation: _paint,
              child: RepaintBoundary(
                key: _iconKey,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: _pad),
                  child: Row(children: [
                    for (var i = 0; i < n; i++)
                      Expanded(child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (d) {
                          _drag.press();
                          _glow.value = _DockGlow(1, Offset(
                            _pad + i * tabWidth + tabWidth / 2 +
                                _panelOffset(width),
                            _barHeight / 2));
                        },
                        onTapUp: (_) { _select(i); _glow.value = _DockGlow.none; },
                        onTapCancel: () {
                          _glow.value = _DockGlow.none;
                          _drag.release();
                        },
                        child: _tabIcon(i, dark),
                      )),
                  ]),
                ),
              ),
              builder: (context, child) {
                final press = _drag.pressProgress.clamp(0.0, 1.0);
                final grow = DockLensPainter.growFor(width, _growPx, press);
                final geo = _selectorGeo(width, tabWidth);
                // 挖洞与「水膜是否绘制内容」用同一个判据；且必须已抓到图。
                final cut = _icons != null && DockLensPainter.drawsAt(press);
                final hole = cut
                    ? DockLensPainter.holeFor(
                        dockCenter: Offset(width / 2, _barHeight / 2),
                        selectorCenter: geo.center,
                        selectorWidth: tabWidth, selectorHeight: _innerHeight,
                        radius: _innerHeight / 2,
                        scaleX: geo.scaleX, scaleY: geo.scaleY, grow: grow)
                    : null;
                return Transform.scale(
                  scaleX: grow, scaleY: grow,
                  child: ClipPath(clipper: _HoleClipper(hole), child: child));
              },
            ),
          ),

          // ③ 水滴：位置只动 Transform；折射每帧只更新 uniform。
          Positioned.fill(
            key: const ValueKey('dock-lens'),
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _paint,
                builder: (context, _) {
                  final geo = _selectorGeo(width, tabWidth);
                  final sx = geo.scaleX, sy = geo.scaleY, grow = geo.grow;
                  return Transform.translate(
                    key: const ValueKey('dock-selector'),
                    offset: Offset(geo.left + geo.panel, 0),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: SizedBox(
                        width: tabWidth, height: _innerHeight,
                        child: Transform.scale(
                          scaleX: sx, scaleY: sy,
                          child: _selectorLayer(
                            dark: dark, press: geo.press,
                            center: DockLensPainter.shotCenterFor(
                              screenCenter: geo.center,
                              dockCenter: Offset(width / 2, _barHeight / 2),
                              grow: grow),
                            warp: DockLensPainter.warpFor(
                              scaleX: sx, scaleY: sy, grow: grow),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),

          // ④ 拖动手势盖在最上层（图标自己处理 tap，不冲突）。
          Positioned.fill(child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: _onDragStart,
            onHorizontalDragUpdate: (d) => _onDragUpdate(d, tabWidth),
            onHorizontalDragEnd: (_) {
              _drag.release(); _glow.value = _DockGlow.none;
            },
            onHorizontalDragCancel: () {
              _drag.release(); _glow.value = _DockGlow.none;
            },
          )),
        ],
      ));
    });
  }

  /// 容器玻璃 + 手指高光，只建一次玻璃。
  Widget _containerLayer(bool dark) {
    final containerColor = dark
        ? const Color(0xFF121212).withValues(alpha: 0.4)
        : const Color(0xFFFAFAFA).withValues(alpha: 0.4);
    return Stack(fit: StackFit.expand, children: [
      RepaintBoundary( // 隔离高光每帧重绘，避免 BackdropFilter 重采背景
        child: GlassSurface(
          radius: _barHeight / 2,
          effects: const <GlassEffect>[GlassBlur(8)],
          refractionHeight: 0, refractionAmount: 0, // 容器只磨砂，不折射
          surfaceColor: containerColor,
          fallbackColor: dark
              ? const Color(0x59121212) : const Color(0x59FAFAFA),
          highlight: GlassHighlight(
            color: Colors.white.withValues(alpha: dark ? 0.18 : 0.5),
            width: 0.5),
          child: const SizedBox.expand(),
        ),
      ),
      IgnorePointer(
        child: RepaintBoundary(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(_barHeight / 2),
            child: ValueListenableBuilder<_DockGlow>(
              valueListenable: _glow,
              builder: (context, g, _) =>
                  GlassGlow(progress: g.progress, position: g.position),
            ),
          ),
        ),
      ),
    ]);
  }

  /// 选择器 = 水膜（折射）+ 玻璃本体（表面色/投影/内阴影/轮廓光）。
  /// 这里刻意不用 GlassSurface：press 每帧变，重建整棵 widget 树太贵。
  Widget _selectorLayer({
    required bool dark, required double press,
    required Offset center, required Offset warp,
  }) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return ClipPath(
      clipper: const _CapsuleClipper(_innerHeight / 2),
      child: CustomPaint(
        painter: DockLensPainter(
          content: _icons, shader: _water, center: center, warp: warp,
          radius: _innerHeight / 2, progress: press, dpr: dpr),
        foregroundPainter: _SelectorChromePainter(
          radius: _innerHeight / 2, press: press, dark: dark),
        child: const SizedBox.expand(),
      ),
    );
  }

  Widget _tabIcon(int i, bool dark) {
    final content = dark ? Colors.white : Colors.black;
    final accent = dark ? _accentDark : _accentLight;
    final on = i == widget.selected;
    return Center(child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(widget.items[i].icon, size: 28,
          color: on ? accent : content.withValues(alpha: 0.88)),
        const SizedBox(height: 2),
        Text(widget.items[i].label, style: TextStyle(
          fontSize: 12, height: 1.1, fontWeight: FontWeight.w500,
          color: on ? accent : content.withValues(alpha: 0.7))),
      ],
    ));
  }

  void _select(int i) {
    if (i == widget.selected) { _drag.release(); return; }
    _drag.animateToValue(i.toDouble());
    widget.onChanged(i);
  }
}

class _CapsuleClipper extends CustomClipper<Path> {
  final double radius;
  const _CapsuleClipper(this.radius);
  @override
  Path getClip(Size size) {
    final r = math.min(radius, math.min(size.width, size.height) / 2);
    return Path()
      ..addRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(r)));
  }
  @override
  bool shouldReclip(_CapsuleClipper old) => old.radius != radius;
}

/// 水滴这一帧的几何快照。挖洞和水膜折射都从这里取同一组数字。
@immutable
class _SelectorGeo {
  final double left, panel, press, scaleX, scaleY, grow;
  final double width, height, dockWidth, barHeight;
  const _SelectorGeo({
    required this.left, required this.panel, required this.press,
    required this.scaleX, required this.scaleY, required this.grow,
    required this.width, required this.height,
    required this.dockWidth, required this.barHeight,
  });
  /// 水滴中心（dock 坐标系，已含 grow）。竖直必须居中：SizedBox(56) 顶端
  /// 对齐时中心在 28，dock 中心在 32，差这 4 就是挖洞错位的量。
  Offset get center => Offset(left + panel + width / 2, barHeight / 2);
  Offset get dockCenter => Offset(dockWidth / 2, barHeight / 2);
}

/// 在图标层上挖掉水滴覆盖的那块，只保留洞外的图标。
class _HoleClipper extends CustomClipper<Path> {
  final RRect? hole;
  const _HoleClipper(this.hole);
  @override
  Path getClip(Size size) {
    final keep = Path()..addRect(Offset.zero & size);
    final h = hole;
    if (h == null) return keep;
    return Path.combine(PathOperation.difference, keep, Path()..addRRect(h));
  }
  @override
  bool shouldReclip(_HoleClipper old) => old.hole != hole;
}

/// 选择器玻璃本体：表面色 + 投影 + 内阴影 + 轮廓光。每帧随 press 变。
class _SelectorChromePainter extends CustomPainter {
  final double radius;
  final double press;
  final bool dark;
  const _SelectorChromePainter({
    required this.radius, required this.press, required this.dark,
  });
  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final p = press.clamp(0.0, 1.0);
    final r = math.min(radius, math.min(size.width, size.height) / 2);
    final shape = Path()
      ..addRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(r)));

    // ① 外投影：按住才明显。
    final shadowAlpha = 0.18 * p;
    if (shadowAlpha > 0.003) {
      final outside = Path.combine(
        PathOperation.difference,
        Path()..addRect((Offset.zero & size).inflate(72)),
        shape);
      canvas.save();
      canvas.clipPath(outside);
      canvas.translate(0, 6);
      canvas.drawPath(shape, Paint()
        ..color = Colors.black.withValues(alpha: shadowAlpha)
        ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, 8));
      canvas.restore();
    }

    // ② 表面色：静息 10%，按住 3%（玻璃被按薄，透光更强）。
    final base = dark
        ? Colors.white.withValues(alpha: 0.10)
        : Colors.black.withValues(alpha: 0.10);
    final surface = Color.lerp(base, Colors.black.withValues(alpha: 0.03), p)!;
    canvas.drawPath(shape, Paint()..color = surface);

    // ③ 内阴影：只在内侧留一圈暗边，按住才出现。
    if (p > 0.003) {
      final ring = Path.combine(
        PathOperation.difference,
        Path()..addRect((Offset.zero & size).inflate(8 * p * 3 + 32)),
        shape);
      canvas.save();
      canvas.clipPath(shape);
      canvas.drawPath(ring, Paint()
        ..color = Colors.black.withValues(alpha: p)
        ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, 8 * p * 0.55));
      canvas.restore();
    }

    // ④ 轮廓光：45° 1dp 描边，plus 叠加。静息 0.45、按住 1.0。
    final hlAlpha = 0.45 + 0.55 * p;
    if (hlAlpha > 0.01) {
      canvas.drawPath(shape, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.white.withValues(alpha: 0.5 * hlAlpha)
        ..blendMode = BlendMode.plus
        ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, 0.25));
    }
  }
  @override
  bool shouldRepaint(_SelectorChromePainter old) =>
      old.press != press || old.dark != dark || old.radius != radius;
}
```

---

## 5. 接入方式（页面里怎么用）

`lib/ui/shell.dart` 的接法——Dock 浮在最上层，下面是贯穿整屏的内容，Dock 不做占位：

```dart
@override
Widget build(BuildContext context) {
  final safeBottom = MediaQuery.paddingOf(context).bottom;
  return Scaffold(
    backgroundColor: Colors.transparent,
    body: Stack(children: [
      // ① 底色 + 内容：整屏，不留栏位。
      Positioned.fill(child: DecoratedBox(
        decoration: BoxDecoration(gradient: LinearGradient(
          begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [AppColors.bg, AppColors.bgEnd])))),
      Positioned.fill(child: Offstage(/* 你的页面内容 IndexedStack */)),
      // ② Dock 浮在最上面，左右留白、底部 SafeArea+8。
      Positioned(
        left: 16, right: 16, bottom: 8 + safeBottom,
        child: Center(child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400), // Layout.dockMaxWidth
          child: GlassDock(
            items: const [
              GlassDockItem(icon: Icons.auto_stories_outlined, label: '书架'),
              GlassDockItem(icon: Icons.search_rounded, label: '找书'),
              GlassDockItem(icon: Icons.grid_view_rounded, label: '漫画'),
              GlassDockItem(icon: Icons.person_outline_rounded, label: '我的'),
            ],
            selected: _index,
            revision: _index,
            onChanged: (i) => setState(() => _index = i),
          ),
        )),
      ),
    ]),
  );
}
```

配套：预热着色器（`initState` 里 `GlassShaders.ensure()`）；页面内容区底部要留 `MediaQuery.paddingOf(context).bottom + 64` 的内边距，否则最后一行被 Dock 盖住。平板不拉宽 Dock——定宽 400 后居中，手机上等于满宽。

---

## 6. 踩坑清单（按重要性排序）

1. **选择器绝不用 `ImageFilter.shader`**：那条路径的纹理原点由引擎裁剪决定，Dart 拿不到 → 水滴里显示的是「选中项上面那一格」，且无解。改用 `Paint.shader` + Dart 显式抓图 + 显式 `uCenter`，坐标才可控。
2. **折射参数必须乘 pressProgress**：`bandFor=10p`、`amountFor=-14p`、`depthFor=0.167p`，静息全 0。早期用常数 `6+4p`（静息 6dp 非零），静息态选择器把抓图放大重画一遍，与底下真图标错开 → 一拖就露「两层重影」。demo `LiquidBottomTabs.kt:246` 就是 `× progress`。
3. **静息/按住互斥 + 挖洞**：`drawsAt(p)=p>0.02`。静息水膜一格不画，图标由真图标层提供；按住时图标层按 `holeFor` 挖洞，水膜画回折射结果。`ClipPath` 必须挂在 `RepaintBoundary` **外面**——抓图取 boundary 自己的 layer，不含祖先裁剪，这样抓到的仍是完整图标。且挖洞要加 `_icons != null` 条件，抓图失败时挖洞等于把图标抹掉。
4. **抓图必须可重试**：只有真拿到图才写 `_captureSig`；失败一律 `_retryLater()`（清签名 + `_captureTries++` + 下一帧，上限 8）。首帧常拿不到 `RenderRepaintBoundary` 或 layer 未建，直接 return 且写死签名会导致整个生命周期一次都不抓 → 水膜永远空白。抓图期间内容变了要按「抓那一刻」的签名落库。
5. **光晕不许 `clipRect(Rect.fromCircle())`**：圆的外接框是方形，会把均匀 `White(0.08)` plus 裁成硬边白框 =「光晕变矩形」。画满整块，靠外层 `ClipRRect(胶囊)` 收边。painter 里 `progress<=0 return`。
6. **两条着色器坐标系不同**：`Paint.shader` 的 `FlutterFragCoord()` 是**逻辑**坐标（glass_water）；`ImageFilter.shader` 的是**纹理像素**（glass_realtime）。别塞 `uScale` 做二次换算——water 里的 `uScale`(槽16) 是 dpr，用来把逻辑坐标换成抓图像素，不是给 realtime 用的。
7. **色散矩阵 alpha 行恒为 1**（预乘空间累加，改成 1/3 会把 RGB 压成灰）；色散要位移封顶 ≤4px；只在按住开。
8. **高光是 Stroke 不是填充**；颜色要预乘（`c.r*a`）再传，否则暗部提亮成灰。
9. **`DampedDrag.release()` 必须直接回弹**：等弹簧收敛会永久卡 pending，之后所有 release 被吞。松手吸附 `snapTo` 必须无条件调用，不能依赖 `onChanged`（停在两格中间 round 回原项时不会触发 → 选择器卡在中间）。
10. **拖动跟手用直接赋值**：`updateValue` 里 `_value.value = target`，不要用弹簧追（永远慢半步 =「黏」）。弹簧只用于松手吸附。
11. **选择器层不用 `GlassSurface`**：press 每帧变，重建整棵 widget 树 + ClipPath + 一堆 Paint 太贵，GC 一抖就顿。拆成 `_SelectorChromePainter`（纯几何）+ `DockLensPainter`（每帧只 setFloat）+ 常驻 ClipPath。
12. **容器层套 `RepaintBoundary`**：下面是 `BackdropFilter`，没有独立图层时，每帧变的高光会让父 Stack 整块重绘 → BackdropFilter 每帧重采背景。隔离后高光只重绘自己。
13. **容器 blur 固定 sigma 8，选择器背后不加 blur**：选择器若挂 `BackdropFilter`，每帧就着新位置重采整块背景 = 全屏级离屏 pass（拖动卡顿主因）；且 sigma 3×dpr3=9 物理像素直接把图标糊掉。模糊是平移不变算子，差几像素看不出来——让水面自己折射就行。
14. **`_panelOffset` 与 `center` 的 4dp**：水滴 `SizedBox(56)` 顶端对齐 dock(64)，中心在 28 而 dock 中心 32。挖洞/折射的 `center` 必须用 `barHeight/2`(32) 统一，否则差 4dp 露月牙。
15. **图标层整体放大与抓图坐标**：按下时图标层和容器一起 `Transform.scale(grow)`，但抓图是放大前的。`shotCenterFor` 把屏幕中心按 grow 折回抓图坐标，`warpFor` 用 `拉伸÷grow`。两者都不做就会被算两次。
16. **所有装饰层包 `IgnorePointer`**：水滴、高光、磨砂、阴影都不能吃点击；图标命中区用 `GestureDetector(behavior: opaque)` 置顶，拖动手势用 `translucent` 盖最上层但不与图标 tap 冲突。
17. **uniform 顺序是硬契约**：改 GLSL 声明顺序必须同步 Dart `setFloat` 下标；`ImageFilter.shader` 的槽位错在 release 直接崩（越界）。
18. **测试里别对抓到的 `ui.Image` 调 `toByteData()`**：CPU 光栅化会挂死；用纯 `dart:ui` 离屏画验证。

---

## 7. 参数速查表

| 参数 | 值 | 位置 |
|---|---|---|
| 容器高度 / 内高 / 边距 | 64 / 56 / 4 dp | `_barHeight`/`_innerHeight`/`_pad` |
| 选中色（浅/深） | `#0088FF` / `#0091FF` | `_accentLight`/`_accentDark` |
| 容器放大 | +16dp/宽度 | `_growPx` |
| 容器模糊 | blur 8 | `effects: [GlassBlur(8)]` |
| 容器表面色 | 40% `#FAFAFA`(浅) / `#121212`(深) | `_containerLayer` |
| 折射边带 / 内向位移 / 内部放大 | 10p / -14p / 0.167p | `bandFor`/`amountFor`/`depthFor` |
| 水膜圆角 | 28（内高/2） | `_innerHeight/2` |
| 轮廓光 | 1dp, plus, 0.45→1.0 | `_SelectorChromePainter` |
| 手指高光 | 径向 1.5×短边, 0.08+0.15 plus | `GlassGlowPainter` |
| 按下缩放 | 78/56 ≈ 1.393 | `pressedScale` |
| 松手吸附弹簧 | ratio 0.95, stiffness 480 | `snapTo` |
| 弹簧（press/scale） | 1/1000、0.6/250、0.7/250 | `press()`/`_finishRelease()` |
| 抓图重试上限 | 8 次 | `_maxCaptureTries` |
| 平板最大宽度 | 400 dp | `Layout.dockMaxWidth` |

---

## 8. 验证建议

移植后至少验证这几条（原项目有对应测试可照抄）：

- **水膜定位**：把每格涂成纯色，真跑 `DockLensPainter`，断言水膜中心像素 = 该格颜色，不是邻格（`dock_water_test.dart`）。
- **静息互斥**：press=0 时水膜不画任何像素（`drawsAt(0)==false`）。
- **按住有折射**：press=1 时靠边像素与源图分家（黑白条纹场景）。
- **挖洞对齐**：`holeFor` 的结果与水滴屏幕位置重合；sx≠sy 时四角是椭圆角。
- **坐标换算**：`shotCenterFor` 按 grow 折回；`warpFor` 同时抵消拉伸与放大。
- **数学**：SDF 内外符号、中心零位移、circleMap 端点、色散四角极值、高光法线最强。
- **交互**：4 图标存在、点按切换生效、装饰层不拦截点击、点击当前项不重复触发。

---

## 9. 常见「症状 → 病因」速查

| 症状 | 病因 |
|---|---|
| 水滴里显示的是选中项上面那一格 | 用了 `ImageFilter.shader`，纹理原点由引擎决定 → 改 `Paint.shader`+抓图（坑1） |
| 一拖动就看到两层重影图标 | 折射参数静息非零 + 没挖洞（坑2、3） |
| 按住时图标被挖掉但整格透明 | 挖洞了但水膜没画（`drawsAt` 假 / `_icons==null` 仍挖）（坑3） |
| 水膜里永远空白、没有折射 | 抓图首帧失败却写死签名，不再重试（坑4） |
| 光晕变成硬边方块 | `clipRect(圆形外接框)`（坑5） |
| 四角彩虹拖成长条 / RGB 发灰 | 色散位移未封顶 / alpha 分母被改（坑7） |
| 图标在水里偏移 | 没按 grow 折回采样中心 / warp 重复折算（坑15） |
| 拖动手感「黏」 | 用弹簧追目标值而非直接赋值（坑10） |
| 松手卡在两格中间 | `snapTo` 依赖了 `onChanged`（坑9） |
| 拖动掉帧 | 选择器挂了 BackdropFilter / 每帧重建 GlassSurface（坑11、13） |
| 底部变灰空胶囊、点击失效 | 给栏套了多重 saveLayer 的玻璃（`IosGlass` 类）→ 用拆分层的本实现 |

