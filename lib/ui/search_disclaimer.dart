/// 搜索前的免责声明提示（整个应用只弹一次）。
///
/// 用户口径：「搜索前添加免责声明小提示，搜索内容跟发布者无关，有问题让他自己
/// 找书源本身的问题去；应用下载首次搜索后只会弹一次，后面不会弹出」。
///
/// 存成一个独立的小文件而不是塞进 `state.json`：它是「这个安装有没有做过初次
/// 告知」，跟书架/阅读进度无关，也不该被频繁重写的 state.json 带着走。
/// 删掉应用数据 = 重新安装 = 重新弹一次，符合「应用下载首次」的字面意思。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/atomic_io.dart';
import '../core/theme.dart';
import 'ios27/components.dart' show showIosDialog;
import 'ios27/icons.dart';

class SearchDisclaimer {
  SearchDisclaimer._();
  static final SearchDisclaimer instance = SearchDisclaimer._();

  File? _file;
  bool _shown = false;

  bool get shown => _shown;

  Future<void> init(Directory baseDir) async {
    _file = File('${baseDir.path}/search_disclaimer.json');
    // 每次 init 都从文件重算，不保留上一次调用的内存值：
    // 同一进程里换数据目录（测试、切换用户）时状态必须跟着走。
    _shown = false;
    try {
      if (await _file!.exists()) {
        final j = jsonDecode(await _file!.readAsString());
        if (j is Map) _shown = j['shown'] == true;
      }
    } catch (_) {
      // 文件坏了就当作没弹过：宁可再提示一次，也不要静默跳过初次告知。
      _shown = false;
    }
  }

  /// 落盘「已经提示过」。**在弹窗之前**调用：用户中途杀进程也别再弹第二次。
  Future<void> markShown() async {
    if (_shown) return;
    _shown = true;
    final f = _file;
    if (f == null) return;
    try {
      await atomicWriteString(f, jsonEncode({'shown': true}));
    } catch (_) {}
  }

  /// 仅供测试模拟全新安装；生产代码不调用。
  void resetForTest() {
    _file = null;
    _shown = false;
  }
}

/// 首次搜索前弹一次免责声明；已弹过就直接返回。
///
/// 四个搜索入口（找书 / 文献库 / 漫画书城 / 轻小说文库）都走这里，共用同一
/// 个标记 —— 用户说的是「应用下载首次搜索」，不是「每个页面各弹一次」。
Future<void> ensureSearchDisclaimer(BuildContext context) async {
  if (SearchDisclaimer.instance.shown) return;
  await SearchDisclaimer.instance.markShown();
  if (!context.mounted) return;
  await showIosDialog<void>(
    context: context,
    title: '关于搜索结果',
    message:
        '搜索结果来自第三方书源，本应用只负责展示，不对内容负责。\n\n'
        '如果搜不到、内容不全或有其它问题，请直接找对应书源本身处理。',
    content: Builder(
      builder: (c) {
        ThemeScope.watch(c);
        return Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Row(
            children: [
              Icon(
                IosIcons.info_outline_rounded,
                size: 13,
                color: AppColors.inkFaint,
              ),
              const SizedBox(width: 5),
              Text(
                '这个提示只出现一次',
                style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
              ),
            ],
          ),
        );
      },
    ),
    actionsBuilder: (dctx) {
      ThemeScope.watch(dctx);
      return [
        TextButton(
          onPressed: () => Navigator.of(dctx).pop(),
          child: Text('知道了', style: TextStyle(color: AppColors.accent)),
        ),
      ];
    },
  );
}
