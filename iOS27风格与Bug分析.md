# iOS 27 风格评估 + Bug 分析

> 分析时间：2026-12-05 01:30
> 分析对象：`D:\NovelApp` @ `0eb8918`（v1.26.39+208）
> 结论：**代码层面已经是很地道的 iOS 27 / Liquid Glass 实现**；真正让它"看起来不像"的是**字体字重缺失**和**两处视觉细节**，不是设计系统本身。
> 本文件只做分析，**未改动任何代码**。分析期间的临时文件已全部删除，`git status` 干净、HEAD 未动。

---

## 一、评估方法

1. 通读设计令牌 `lib/core/ios27.dart`（517 行）与组件库 `lib/ui/ios27/components.dart`（1262 行）。
2. 全项目扫描违规：硬编码图标 / 颜色 / 圆角 / 阴影 / 字号。
3. 写临时截图探针，把组件库真实渲染成 PNG（加载真实 HarmonyOS Sans 字体 + 真实 `AppTheme.build()`，浅色 + 暗色各一张），**看图判断**而不是靠读代码猜。
4. 探针用完即删，未进仓库。

---

## 二、像 iOS 27 的部分（做得对的）

| 维度 | 结论 | 依据 |
|---|---|---|
| **连续曲率 squircle** | 真做了，不是噱头 | `AppleSquircleBorder` 用 n=5 超椭圆，4 段角弧 × 13 点采样；全项目 `Ios27Radii.shape/clipper` **143 处** vs 裸 `BorderRadius.circular` 57 处 |
| **圆角档位** | 对齐 Apple 规范 | 图标 8 / 标签单元 16 / 卡片 26 / 菜单 34 / 弹层 38 / Dock 32 / 底部 44，图标容器按短边 ×0.2237 |
| **配色** | 低饱和系统色，无品牌色 | 分组灰 `#F2F2F7` + 纯白卡片 + 系统蓝 `#0088FF`；暗色黑蓝 + 低饱和蓝 |
| **液态玻璃** | 有折射、不是一层 `BackdropFilter` 糊弄 | `IosGlass` 在 Shell 内走 `GlassSurface` 从**共享背景快照采样**做真折射（`GlassVibrancy` + `GlassBlur` + `refractionHeight/Amount`），外加迎光高光边 + 背光冷色反光 + 内阴影 |
| **动效** | 用弹簧，不是线性 | `SpringDescription.withDampingRatio(mass:1, stiffness:438.65, ratio:0.8)`，可按压组件支持中途反向（从当前屏幕值与速度接着跑） |
| **排版体系** | 11 个语义字阶成套 | Large 34/41、Title2 22/28、Title3 20/25、Headline 17/22、Body 17/22、Footnote 13/18、Caption 11/13，字距行距都按 Apple 数值 |
| **安卓手感** | 专门处理过 | `Ios27ScrollBehavior` 去掉发光水波、改 `BouncingScrollPhysics` |
| **触觉** | 克制 | `IosHaptics` 只在"因果明确"处触发（切换 / 确认） |

**一句话**：设计系统这一层是专业水准，比多数"仿 iOS"项目扎实。

---

## 三、Bug 与缺陷（按严重度排序）

### ✅ P0 · 字体字重缺失 → 标题是"合成假粗体"（v1.26.41 已修）

> **已修复**：`pubspec` 现在声明 `400 Regular / 500 Medium / 600 Medium / 700 Bold`
> 三条真实文件四条登记（华为没有 SemiBold，Medium 兼 600，否则 w600 会退到 Bold）。
> 字体子集同时从 7859 扩到 12206 码点，覆盖繁体字形。详见 `Glasmio-重构说明.md` 2.113。
> 下面的原始分析保留，作为这一类问题的判定依据。

**现象**：截图里大标题"探索"、分组标题"外观"、单元格标题"深色外观"的笔画**糊成一团、发虚**，不是真粗体的清晰笔画。

**根因**：`pubspec.yaml` 只声明了一个字重：

```yaml
fonts:
  - family: HarmonyOS Sans SC
    fonts:
      - asset: assets/fonts/HarmonyOS_Sans_SC_Regular.ttf
        weight: 400
```

但 `lib/core/ios27.dart` 的 9 个字阶里有 **6 个用了更重的字重**：

| 字阶 | 声明字重 | 实际字体 |
|---|---|---|
| `largeTitle` | w700 | Regular 400 → **合成** |
| `title` | w700 | Regular 400 → **合成** |
| `section` | w600 | Regular 400 → **合成** |
| `headline` | w600 | Regular 400 → **合成** |
| `label` | w600 | Regular 400 → **合成** |
| `button` | w500 | Regular 400 → **合成** |
| `body` / `caption` / `micro` | w400 | 正常 |

Flutter 找不到对应字重时会用 Regular **算法加粗**（Android 上是横向拉伸/描边），结果是笔画粘连、边缘发虚、字距被撑开。

**影响面**：几乎全屏——所有标题、按钮文字、分组标题、导航标题。这是**"不像 iOS"的头号原因**：iOS 的 SF Pro 有真 Semibold/Bold，字形干净利落；假粗体一眼就露怯。

**修法**：补齐 Medium(500) / SemiBold(600) / Bold(700) 三个字重文件并在 `pubspec.yaml` 声明；或退而求其次，把 6 个字阶的字重降到 w400（会变平，但比假粗体干净）。

---

### 🟠 P1 · 8.3MB 死字体占仓库

`assets/fonts/HarmonyOS_Sans_SC_Light.ttf`（8,336,364 B）**被 git 追踪**（见 `git ls-files assets/fonts/`），但 `pubspec.yaml` 从未声明它 → 不进 APK，纯占仓库体积。上一版已做过字体子集化（`assets/fonts/HarmonyOS_Sans_SC_Regular.ttf` 仅 1.9MB），这个 Light 是子集化前的遗留。

**修法**：删除，或补上 `weight: 300` 声明后真正用起来（正好能解决 P0 的一部分）。

---

### 🟠 P1 · `Ios27Shadow.soft` 暗色模式下是**白色阴影**

```dart
static BoxShadow soft(bool dark) => BoxShadow(
  color: dark ? const Color(0x04FFFFFF) : const Color(0x03000000),  // ← 暗色用白
  blurRadius: 4,
  offset: const Offset(0, 8),
);
```

暗色下往上投一层 4% 的**白**光，方向还是向下偏移 8dp。物理上不成立（阴影不会比背景亮），暗色卡片底部会出现一圈不该有的亮边。同文件的 `floating()` 是对的（暗色用黑 `0x0A000000`），只有 `soft()` 反了。

**修法**：`soft` 暗色改为黑（可略提高 alpha 补偿暗色下不可见）。

---

### 🟡 P2 · `lib/assistant/` 整条线绕开令牌体系 —— AI 聊聊页最不像 iOS

这是"两套设计系统并存"的后果。违规密度：

| 文件 | 裸 `BorderRadius.circular` | 备注 |
|---|---|---|
| `lib/assistant/ui/chat_page.dart` | **19** | AI 聊聊主页面 |
| `lib/assistant/ui/embedded/inline_ai_sheet.dart` | 6 | |
| `lib/assistant/ui/widgets/assistant_widgets.dart` | 5 | |
| `lib/assistant/ui/settings_page.dart` | 5 | |
| `lib/assistant/ui/render/markdown_view.dart` | 4 | |
| `lib/assistant/ui/render/mermaid_block.dart` | 3 | |
| `lib/assistant/ui/artifacts_page.dart` | 3 | |

**关键点**：这些 `BorderRadius.circular` 里大部分**数值是对的**（`Ios27Radii.lg` / `.sm` / `.md` / `.pill`），但走的是 `BorderRadius` 而不是 `Ios27Radii.shape()` —— **数值对齐了，形状没对齐**。`BorderRadius.circular` 是普通圆弧（n=2），`Ios27Radii.shape` 是超椭圆（n=5）。圆弧与直线的衔接处曲率突变，squircle 不会，这就是 Apple "那个度数"的来源。

所以 AI 聊聊页的气泡、输入框、工具卡片，圆角看着"差不多"但就是差一口气。另有 3 处 `circular(4)` / `circular(6)` / `circular(2)` 是完全脱离档位的野值。

**修法**：批量把 `BorderRadius.circular(Ios27Radii.x)` 换成 `Ios27Radii.shape(Ios27Radii.x)`（`ShapeDecoration` 直接吃；`BoxDecoration` 需要改成 `ShapeDecoration`）；野值归到最近档位。

---

### 🟡 P2 · 硬编码 Material 图标

`lib/ui/shell.dart`（8 处）与 `lib/ui/android/material_search.dart`（9 处）直接用 `Icons.*`（Material 图标），其余全项目走 `IosIcons`（Cupertino）。Dock 和搜索框混进 Material 线性图标，线宽与圆头风格和 Cupertino 不一致。

（`lib/ui/ios27/icons.dart` 里的 103 处是 `IosIcons` 对 `cupertino.CupertinoIcons` 的**映射表本身**，正常。）

---

### 🟡 P2 · 硬编码颜色

| 文件 | 处数 | 说明 |
|---|---|---|
| `lib/ui/comic_page.dart` | 26 | 漫画阅读器，全屏黑底场景，多为合理 |
| `lib/ui/pdf_page.dart` | 11 | 同上 |
| `lib/ui/glass/*` | 约 21 | 第二套玻璃实现的内部常量 |
| `lib/ui/shelf_page.dart` | 7 + 18 处裸 `Color(0x` | 书架页 |
| `lib/core/theme.dart` | 7 | 主题内部 |

阅读器/漫画/PDF 的全屏黑是**内容场景**（图片背景），可以例外；但 `shelf_page.dart` 的 18 处裸 `Color(0x` 与 7 处 `Colors.*` 应该归到 `AppColors`。

---

### ⚪ P3 · `IosPill` 选中态带彩色光晕

```dart
shadows: active ? [BoxShadow(
  color: AppColors.accent.withValues(alpha: 0.18),
  blurRadius: 10, offset: const Offset(0, 4),
)] : ...
```

iOS 不用彩色投影做选中强调。截图中"全部"胶囊下方有一圈蓝雾，略显廉价。同文件注释还专门写了"不再走 IosGlass 的折射、内阴影和高光（那层会让胶囊看起来像一颗厚玻璃）"——思路是对的，但留下的这层彩色光晕和那个判断标准不一致。

---

### ⚪ P3 · `_pathCache` 是"超过 32 就全清"

```dart
if (_pathCache.length > 32) _pathCache.clear();
```

不是 LRU。书架格子尺寸全场相同、命中率接近 100% 时没问题；但一旦有**动画中的尺寸变化**（比如封面 Hero 过渡、可折叠头部），每帧一个新 rect 会持续把缓存顶满并整体清空，退化成每帧重算 52 次 `pow`。改成 LRU 或按半径分桶可解。

---

## 四、总体判断

**"像不像 iOS 27"**：

- **设计系统层面：像，而且做得很细** —— squircle、液态玻璃折射、弹簧动效、系统色板、11 级字阶、安卓滚动手感，该有的都有，不是贴皮。
- **实际观感层面：差一口气**，原因不在设计系统，在三处落地：
  1. **字重缺失导致全屏假粗体**（P0，影响最大，几乎每个标题）
  2. **AI 聊聊整条线用圆弧而非 squircle**（P2，数值对形状错）
  3. **暗色阴影颜色反了**（P1，暗色下卡片有亮边）

**修复优先级建议**：

1. 补字重（P0）—— 单独这一条就能让全屏观感提升一档
2. 修 `Ios27Shadow.soft` 暗色（P1）—— 一行改动
3. 删 8.3MB 死字体（P1）—— 一行改动
4. `lib/assistant/` 批量换 squircle（P2）—— 机械替换，风险低
5. `shell.dart` / `material_search.dart` 换 Cupertino 图标（P2）
6. `shelf_page.dart` 颜色归令牌（P2）
7. `IosPill` 去彩色光晕、`_pathCache` 改 LRU（P3）

---

## 五、本次分析未改动任何代码

- 分析期间新建的 `test/_shot_gallery_test.dart`、`test/_shot_dark_test.dart` 与截图目录 `D:\Temp\shots\` **已全部删除**。
- `git status --short --untracked-files=all` 输出为空；HEAD 仍为 `0eb8918`；版本仍为 `1.26.39+208`。
- 未修改 `pubspec.yaml`、`lib/`、`test/` 下任何已追踪文件。
