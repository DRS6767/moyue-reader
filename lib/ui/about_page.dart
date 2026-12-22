/// 关于：来源致谢、技术与借鉴、责任边界、反馈方式。
///
/// 从「我的 → 关于」进来，压栈的是本页而不是弹窗：这块内容要讲清
/// ① 基于什么改的 ② 借鉴了谁 ③ 谁对它负责，三条都不是一句提示框
/// 能装下的。iOS 系统「设置 → 通用 → 关于」也是独立一页，不做浮层。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import '../core/version.dart';
import 'ios27/components.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'motion/stagger.dart';
import 'widgets.dart';

/// 源码与反馈入口。集中在这里，改的时候只动一处。
const String kRepoUrl = 'https://github.com/DRS6767/moyue-reader';

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 60.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      // 二级页必须自带底：Cupertino 转场时下层 tab 的内容会从缝隙透上来。
      background: AppColors.bg,
      contentMaxWidth: Layout.listMaxWidth,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(NavBack.leading, 4, 20, 8),
        child: Row(
          children: [
            const NavBack(),
            Text('关于', style: T.display),
          ],
        ),
      ),
      content: ListView(
        padding: EdgeInsets.only(
          top: topInset + 10,
          bottom: PageChrome.bottomInsetOf(context) + 28,
        ),
        children: [
          // 【v1.32.0 错峰入场】标识卡先落位，下面六个分组依次跟上。
          StaggerItem(index: 0, group: 'about-banner', child: _banner()),
          _group('这是什么', 0, const [
            _Para(
              '一个**只在本地运行**的阅读器：小说、轻小说文库、漫画、学术文献'
              '一个应用读完。无账号、无云端书架，离线也能看已下载章节。',
            ),
            _Para(
              '本应用**不生产内容**。可搜到的书全部来自指向第三方站点的书源；'
              '站点能否访问、上面有什么，均不由本应用决定。',
            ),
          ]),
          _group('界面与技术', 1, const [
            _Bullet(
              title: 'RiseDiary',
              body: '配色与圆角分档（10 / 12 / 14 / 24 / 28 / 32）。',
            ),
            _Bullet(
              title: 'AndroidLiquidGlass',
              body:
                  'Dock 液态玻璃：折射、色散、边缘高光与水滴选择器的物理参数，'
                  '着色器按同一套公式重写为 GLSL。',
            ),
            _Bullet(title: 'Backdrop Catalog', body: '玻璃材质的蒙色、模糊强度与默认壁纸。'),
          ]),
          _group('书源与规则', 2, const [
            _Bullet(
              title: 'Legado（阅读）',
              body:
                  '书源规则的语法与语义（CSS / JSONPath / `@js:` / `{{ }}`），'
                  '可直接导入现成的 Legado 书源包。',
            ),
            _Bullet(title: '异次元', body: '漫画图源的规则格式；加密源（`:_H006_`）缺私钥，标注「不可用」。'),
            _Bullet(title: 'freeok/so-novel', body: '内置小说源中的人工精选源。'),
            _Bullet(
              title: '文献',
              body:
                  '古登堡（Gutendex）、Standard Ebooks、arXiv、Crossref，'
                  '以及 Library Genesis、Sci-Hub 的公开入口。',
            ),
          ]),
          _group('责任边界', 3, const [
            _Bullet(
              title: '不托管 · 不运营',
              body:
                  '应用内不含任何书的全文，内容均在你打开时从第三方站点临时取回、'
                  '存在本机；无服务器、无账号、不收费、不分发。',
            ),
            _Bullet(
              title: '不背书',
              body:
                  '书源来自公开源包与人工整理，不代表认可其中任何站点或其合法性；'
                  '侵权主张应向**该站点**提出。',
            ),
            _Bullet(
              title: '不代管',
              body:
                  '第三方站点的可用性、内容准确性、安全性不受本应用控制；'
                  '带 JS 规则的书源在隔离脚本引擎中执行，但不构成安全保证。',
            ),
            _Para('仅限非商用，遵循 CC BY-NC 4.0 + NO CLAUDE License；转载请注明作者并保留许可声明。'),
          ]),
          _group('致谢', 4, const [
            _Para(
              '感谢 RiseDiary、AndroidLiquidGlass、Legado、异次元、freeok/so-novel，'
              '以及古登堡计划与 arXiv 等公开知识基础设施。',
            ),
          ]),
          _group('反馈', 5, const [
            _RepoRow(),
            _Para('报问题请带上：机型与系统版本、应用版本号、出错步骤；有条件附截图。'),
          ]),
          const SizedBox(height: 26),
          Center(
            child: Column(
              children: [
                Text(
                  '耄耋阅读 $kAppVersion',
                  style: T.caption.copyWith(color: AppColors.inkFaint),
                ),
                const SizedBox(height: 4),
                Text(
                  '本地阅读 · 离线可读',
                  style: Ios27Type.micro.copyWith(color: AppColors.inkFaint),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 顶部标识卡：应用名 + 一句话定位 + 版本。
  Widget _banner() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
      child: Row(
        children: [
          Container(
            width: 62,
            height: 62,
            alignment: Alignment.center,
            decoration: ShapeDecoration(
              shape: Ios27Radii.shape(18),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[
                  AppColors.accent,
                  AppColors.accent.withValues(alpha: 0.72),
                ],
              ),
              shadows: Ios27Shadow.forSurface(AppColors.isDark),
            ),
            child: const Icon(
              IosIcons.auto_stories_rounded,
              size: 30,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('耄耋阅读', style: T.title),
                const SizedBox(height: 3),
                Text(
                  '小说 · 轻小说 · 漫画 · 文献',
                  style: T.caption.copyWith(color: AppColors.inkSoft),
                ),
                const SizedBox(height: 2),
                Text(
                  '版本 $kAppVersion',
                  style: Ios27Type.micro.copyWith(color: AppColors.inkFaint),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _group(String title, int index, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(top: 22),
    child: IosGroup(
      header: title,
      staggerIndex: index + 1,
      staggerGroup: 'about',
      children: [_Body(children)],
    ),
  );
}

/// 一组正文：多条段落之间留 12，条目自己带标题行。
class _Body extends StatelessWidget {
  final List<Widget> children;
  const _Body(this.children);

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// 正文段落。`**…**` 里的一段按强调色加重（见 [_Rich]）。
class _Para extends StatelessWidget {
  final String text;
  const _Para(this.text);

  @override
  Widget build(BuildContext context) => _Rich(
    text,
    style: TextStyle(
      fontSize: 13.5,
      height: 1.78,
      color: AppColors.inkSoft,
      fontFamily: Ios27Type.fontFamily,
    ),
  );
}

/// 「小标题 + 说明」的条目，比纯段落更好扫读。
class _Bullet extends StatelessWidget {
  final String title;
  final String body;
  const _Bullet({required this.title, required this.body});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 5,
              height: 5,
              margin: const EdgeInsets.only(top: 6, right: 8),
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.6),
                shape: BoxShape.circle,
              ),
            ),
            Flexible(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.3,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                  fontFamily: Ios27Type.fontFamily,
                ),
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(left: 13, top: 4),
          child: _Para(body),
        ),
      ],
    );
  }
}

/// 极简行内强调：只认 `**粗体**` 与 `` `代码` ``，不做通用 Markdown。
///
/// 引一个 Markdown 包只为了两行强调不值得；这里的分段逻辑是纯函数式的，
/// 不会因为文案里出现星号而漏字。
class _Rich extends StatelessWidget {
  final String text;
  final TextStyle style;
  const _Rich(this.text, {required this.style});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final spans = <TextSpan>[];
    var i = 0;
    final accent = style.copyWith(
      fontWeight: FontWeight.w600,
      color: AppColors.ink,
    );
    final mono = style.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
      color: AppColors.ink,
    );
    while (i < text.length) {
      final bold = text.indexOf('**', i);
      final code = text.indexOf('`', i);
      int start;
      String marker;
      if (bold >= 0 && (code < 0 || bold < code)) {
        start = bold;
        marker = '**';
      } else if (code >= 0) {
        start = code;
        marker = '`';
      } else {
        spans.add(TextSpan(text: text.substring(i)));
        break;
      }
      if (start > i) spans.add(TextSpan(text: text.substring(i, start)));
      final end = text.indexOf(marker, start + marker.length);
      if (end < 0) {
        // 未闭合：原样吐出剩下的，不吞字
        spans.add(TextSpan(text: text.substring(start)));
        break;
      }
      final inner = text.substring(start + marker.length, end);
      spans.add(TextSpan(text: inner, style: marker == '**' ? accent : mono));
      i = end + marker.length;
    }
    return Text.rich(TextSpan(children: spans), style: style);
  }
}

/// GitHub 仓库/反馈地址一行：点一下复制链接。
class _RepoRow extends StatelessWidget {
  const _RepoRow();

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Para('GitHub 仓库（源码 / 问题反馈）：'),
        const SizedBox(height: 10),
        Pressable(
          onTap: () async {
            await Clipboard.setData(const ClipboardData(text: kRepoUrl));
            if (context.mounted) {
              ScaffoldMessenger.of(context)
                ..clearSnackBars()
                ..showSnackBar(
                  const SnackBar(
                    content: Text('已复制 GitHub 链接'),
                    duration: Duration(seconds: 2),
                  ),
                );
            }
          },
          scale: 0.98,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: ShapeDecoration(
              color: AppColors.surfaceAlt,
              shape: Ios27Radii.shape(Ios27Radii.sm),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    kRepoUrl,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text('点击复制', style: T.caption),
                const SizedBox(width: 6),
                Icon(
                  IosIcons.copy_rounded,
                  size: 15,
                  color: AppColors.inkFaint,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
