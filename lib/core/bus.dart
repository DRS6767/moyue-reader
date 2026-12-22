/// 全局 UI 通道：根导航与全局提示。
///
/// 朗读是前台服务，事件可能在任何界面（甚至界面已销毁）发生；
/// 挂在 MaterialApp.builder 层的听书悬浮控件也在 Navigator 之外。
/// 因此这里放两个全局 key，由 main.dart 挂到 MaterialApp 上：
/// - [rootNavKey]：悬浮控件点进「听书页面」时 push 阅读页用；
/// - [rootMessengerKey]：后台朗读的提示（合成失败、定时结束……）在任何界面都能弹出。
library;

import 'package:flutter/material.dart';

/// 根 Navigator：悬浮控件在 Navigator 之外，push 页面必须走它。
final GlobalKey<NavigatorState> rootNavKey = GlobalKey<NavigatorState>();

/// 全局路由观察者（v1.26.3）。
///
/// 阅读页订阅它：被别的页盖住时交回顶部条色、盖住的页退出后再上报纸张底色。
/// 挂在 `MaterialApp.navigatorObservers` 上；订阅的页面必须实现 `RouteAware`
/// 并在 dispose 里 `unsubscribe`。
final RouteObserver<ModalRoute<void>> appRouteObserver =
    RouteObserver<ModalRoute<void>>();

/// 根 ScaffoldMessenger：全局 SnackBar。
final GlobalKey<ScaffoldMessengerState> rootMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

/// 阅读页是否处于「沉浸式阅读」（工具栏已自动隐藏）。
///
/// 悬浮听书条挂在 MaterialApp.builder 层，拿不到阅读页的私有 `_bars`，
/// 所以由阅读页把状态写在这里，悬浮条据此隐藏自己——沉浸阅读时页面上
/// 不该有任何浮层挡住正文。
final ValueNotifier<bool> immersiveReading = ValueNotifier<bool>(false);

/// 搜索 tab 当前是否在台前（v1.26.33）。
///
/// 四个 tab 是常驻 PageView，搜索页的输入框焦点会一直活着：用户切到别的
/// 功能时，隐藏的输入框仍持有焦点，系统软键盘被反复拉起盖住别的页面。
/// Shell 在切页时把这里置 true/false，搜索页监听它，切走即 `unfocus` 收键盘。
final ValueNotifier<bool> searchPageActive = ValueNotifier<bool>(false);

/// 设置 tab 当前是否被选中（性能卡 A3）。
///
/// 设置页同样常驻 PageView，并且监听全局 `app`：阅读进度、搜索、下载的
/// 每一次通知都会让它扫一遍磁盘去数「下载」占用。Shell 在切页时更新这里，
/// 设置页据此判断自己在不在台前——不在就只记脏标记，回来再补一次。
final ValueNotifier<bool> settingsPageActive = ValueNotifier<bool>(false);

/// 全局 toast（SnackBar）。
void toast(String message) {
  final m = rootMessengerKey.currentState;
  if (m == null) return;
  m
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
}
