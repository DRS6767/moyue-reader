import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/core/tts.dart';
import 'package:moyue_reader/ui/listen_panel.dart';

// 只实现面板读取的状态和本测试用到的操作。预置音色、无封面，不启动音频服务。
class _PanelTts extends Fake with ChangeNotifier implements TtsService {
  @override
  SpeechSource get source => SpeechSource.system;
  @override
  List<TtsVoice> voices = const [TtsVoice('local', '本地音色', 'zh-CN')];
  @override
  String get bookId => 'book';
  @override
  int activeChapterIndex = 4;
  @override
  String get chapterName => '雨夜回到小镇以后才收到那封寄往遥远北方的没有署名的长信';
  @override
  Uri? get cover => null;
  @override
  bool playing = false;
  @override
  bool get stopped => false;
  @override
  bool get building => false;
  @override
  String? get lastError => null;
  @override
  String? get sourceIssue => null;
  @override
  bool get suggestSystemVoice => false;
  @override
  Duration get duration => const Duration(minutes: 10);
  @override
  Duration position = Duration.zero;
  @override
  int get totalSegments => 120;
  @override
  int get activeSegment => 0;
  @override
  bool get planEstimate => false;
  @override
  double rate = 1;
  @override
  int sleepMinutes = 0;

  final jumps = <int>[];
  final seeks = <Duration>[];

  @override
  Future<void> togglePlay() async {
    playing = !playing;
    notifyListeners();
  }

  @override
  Future<void> seekBy(int seconds) async => jumps.add(seconds);

  // 请求和播放器位置回报分开，模拟目标音频尚未装载的间隙。
  @override
  Future<void> seekTo(Duration d) async => seeks.add(d);

  void reportPosition(Duration value) {
    position = value;
    notifyListeners();
  }

  @override
  Future<void> skipToNext() async {
    activeChapterIndex++;
    reportPosition(Duration.zero);
  }

  void pickRate(double value) {
    rate = value;
    notifyListeners();
  }

  void pickSleep(int value) {
    sleepMinutes = value;
    notifyListeners();
  }
}

Future<void> _pumpPanel(
  WidgetTester tester,
  _PanelTts tts, {
  String bookId = 'book',
  VoidCallback? onStart,
  VoidCallback? onStop,
  VoidCallback? onClose,
}) async {
  addTearDown(tts.dispose);
  addTearDown(tester.view.reset);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 568);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(2),
          disableAnimations: true,
        ),
        child: child!,
      ),
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: ListenPanel(
            tts: tts,
            bookId: bookId,
            chapterIndex: 4,
            chapterNo: '5',
            chapterName: '阅读页的章节',
            listening: false,
            sleepMinutes: 0,
            prefetch: false,
            onToggle: onStart ?? () => fail('当前章节应由已有会话接管'),
            onStop: onStop,
            onClose: onClose,
            onRate: tts.pickRate,
            onSleep: tts.pickSleep,
            onVoice: (_) {},
            onPitch: (_) {},
            onSource: (_) {},
            onPrefetch: (_) {},
            onLangAdaptive: (_) {},
            onOpenStudio: () {},
            onDownload: () {},
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

// 屏外按钮可能尚未进入读屏树，先按控件声明的标签定位，再滚到可点击处。
Finder _button(String label) => find.byWidgetPredicate(
  (w) => w is Semantics && w.properties.label == label,
  description: '听书按钮「$label」',
);

Future<void> _tap(WidgetTester tester, String label) async {
  final button = _button(label);
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  expect(button.hitTestable(), findsOneWidget);
  await tester.tap(button);
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets('320dp、双倍字体：长章名不挤掉控制键，切章和快捷入口分行', (tester) async {
    final tts = _PanelTts();
    final actions = <String>[];
    await _pumpPanel(
      tester,
      tts,
      onStop: () => actions.add('stop'),
      onClose: () => actions.add('close'),
    );

    expect(find.text(tts.chapterName), findsOneWidget);
    Rect rect(String label) => tester.getRect(_button(label));
    final play = rect('继续朗读');
    expect(rect('快退 15 秒').right, lessThanOrEqualTo(play.left));
    expect(rect('快进 15 秒').left, greaterThanOrEqualTo(play.right));
    for (final label in ['上一章', '下一章']) {
      expect(rect(label).top, greaterThanOrEqualTo(play.bottom));
      expect(
        rect(label).shortestSide,
        greaterThanOrEqualTo(Ios27Sizes.touchTarget),
      );
    }
    expect(rect('定时').top, greaterThanOrEqualTo(rect('倍速').bottom));
    expect(rect('更多').top, greaterThanOrEqualTo(rect('音色').bottom));

    await _tap(tester, '继续朗读');
    expect(find.text('正在朗读'), findsOneWidget);
    await _tap(tester, '快退 15 秒');
    await _tap(tester, '快进 15 秒');
    expect(tts.jumps, [-15, 15]);
    await _tap(tester, '暂停朗读');
    expect(find.text('已暂停'), findsOneWidget);
    await _tap(tester, '停止朗读');
    await _tap(tester, '收起听书面板');
    expect(actions, ['stop', 'close']);
  });

  testWidgets('其他书正在朗读时只启动本章，不接管旧会话', (tester) async {
    final tts = _PanelTts()..playing = true;
    var starts = 0;
    await _pumpPanel(tester, tts, bookId: 'other', onStart: () => starts++);

    expect(find.text('阅读页的章节'), findsOneWidget);
    expect(find.byType(Slider), findsNothing);
    expect(
      tester.widget<Semantics>(_button('下一章')).properties.enabled,
      isFalse,
    );
    await _tap(tester, '播放本章');
    expect(starts, 1);
    expect(tts.playing, isTrue);
  });

  testWidgets('点进度条后旧位置回报不回弹，切章清空待跳位置并跟随新章', (tester) async {
    final tts = _PanelTts();
    await _pumpPanel(tester, tts);
    final slider = find.byType(Slider);
    await tester.ensureVisible(slider);
    await tester.pumpAndSettle();
    await tester.tap(slider);
    await tester.pumpAndSettle();
    final target = tts.seeks.single.inMilliseconds;
    expect(target, closeTo(tts.duration.inMilliseconds / 2, 1));

    tts.reportPosition(const Duration(seconds: 2));
    await tester.pump();
    expect(tester.widget<Slider>(slider).value, closeTo(target, 1));
    await _tap(tester, '下一章');
    expect(find.text('第 6 章 · 系统语音'), findsOneWidget);
    expect(tester.widget<Slider>(slider).value, 0);
    expect(_button('继续朗读'), findsOneWidget);
  });

  testWidgets('大字快捷入口互斥展开，倍速保留精度，定时可滚到末档、微调和取消', (tester) async {
    final tts = _PanelTts();
    await _pumpPanel(tester, tts);
    await _tap(tester, '倍速');
    expect(find.text('播放倍速'), findsOneWidget);
    await _tap(tester, '1.25 倍速');
    expect(tts.rate, 1.25);
    expect(tester.widget<Semantics>(_button('倍速')).properties.value, '1.25 倍');

    await _tap(tester, '定时');
    expect(find.text('播放倍速'), findsNothing);
    expect(find.text('定时关闭'), findsOneWidget);
    await _tap(tester, '5 小时');
    expect(tts.sleepMinutes, 300);
    await _tap(tester, '增加 1 分钟');
    expect(find.text('5 小时 1 分钟后停止'), findsOneWidget);
    await _tap(tester, '取消定时关闭');
    expect(tts.sleepMinutes, 0);
    expect(_button('取消定时关闭'), findsNothing);
  });
}
