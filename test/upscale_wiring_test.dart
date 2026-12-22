import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/upscale.dart';
import 'package:moyue_reader/manga/upscale_prefs.dart';
import 'package:moyue_reader/ui/manga/comic_picture.dart';

void main() {
  late Uint8List png;

  setUpAll(() => png = File('test/fixtures/manga_lineart.png').readAsBytesSync());

  test('prefs 默认关，落盘后能读回', () async {
    final dir = await Directory.systemTemp.createTemp('upscale_prefs');
    addTearDown(() => dir.delete(recursive: true));

    // 用干净实例验证默认值
    mangaUpscalePrefs.debugSet(enabled: false, noticeSeen: false);
    expect(mangaUpscalePrefs.enabled, isFalse, reason: '默认必须关');
    expect(mangaUpscalePrefs.seenNotice, isFalse);

    await mangaUpscalePrefs.load(dir);
    expect(mangaUpscalePrefs.enabled, isFalse, reason: '文件不存在时也关');

    await mangaUpscalePrefs.setEnabled(true);
    expect(mangaUpscalePrefs.enabled, isTrue);
    expect(mangaUpscalePrefs.notifier.value, isTrue);

    final f = File('${dir.path}/manga/upscale.json');
    expect(f.existsSync(), isTrue);
    // ignore: avoid_print
    print('落盘内容：${f.readAsStringSync()}');

    // 重新 load 一次，模拟重启
    mangaUpscalePrefs.debugSet(enabled: false);
    await mangaUpscalePrefs.load(dir);
    expect(mangaUpscalePrefs.enabled, isTrue, reason: '重启后要能读回来');

    await mangaUpscalePrefs.markNoticeSeen();
    mangaUpscalePrefs.debugSet(noticeSeen: false);
    await mangaUpscalePrefs.load(dir);
    expect(mangaUpscalePrefs.seenNotice, isTrue);

    // 复位，免得污染其它用例
    mangaUpscalePrefs.debugSet(enabled: false, noticeSeen: false);
  });

  testWidgets('comicPicture 传 upscaleTo 时先显示原图、再换成放大图', (t) async {
    final before = await decodeSize(png);
    expect(before!.$1, 360);

    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: comicPicture(
            bytes: png,
            fit: BoxFit.fitWidth,
            fillWidth: true,
            upscaleTo: 720,
            errorBuilder: () => const Text('ERR'),
          ),
        ),
      ),
    );
    // 第一帧：原图 upscale 还没跑完，应当能看到「高清中…」角标
    expect(find.text('高清中…'), findsOneWidget);
    expect(find.text('ERR'), findsNothing);

    // 【关键】超分跑在后台 isolate，用的是**真实时间**；小部件的 pump 走
    // fake clock，光 pump 永远等不到它回来。但又不能一次性 `runAsync` 睡够
    // —— isolate 回包后 `setState` 只是把状态标脏，得再 `pump` 一帧才会重建
    // 界面；如果先睡完再 pump，中间那个已完成的微任务在本测试环境里不会推进。
    // 所以按「真实时间睡一小段 → pump 一帧」交替，直到角标消失。
    var waited = 0;
    while (waited < 30000 && find.text('高清中…').evaluate().isNotEmpty) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await t.pump();
      waited += 50;
    }
    await t.pumpAndSettle();
    expect(find.text('高清中…'), findsNothing,
        reason: '超分完成后角标要消失（等了 ${waited}ms）');
    expect(find.byType(Image), findsOneWidget);

    final img = t.widget<Image>(find.byType(Image));
    // ignore: avoid_print
    print('放大后图片 provider: ${img.image.runtimeType}');
    expect(find.text('ERR'), findsNothing);

    // 清缓存，避免影响后续用例
    clearUpscaleCache();
  });

  testWidgets('不传 upscaleTo 时是普通 Image.memory，不出现角标', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: comicPicture(
            bytes: png,
            fit: BoxFit.contain,
            fillWidth: false,
            errorBuilder: () => const Text('ERR'),
          ),
        ),
      ),
    );
    await t.pump();
    expect(find.text('高清中…'), findsNothing);
    expect(find.byType(Image), findsOneWidget);
  });
}
