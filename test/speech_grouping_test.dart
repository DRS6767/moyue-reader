import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/serial_queue.dart';
import 'package:moyue_reader/tts/split.dart';

void main() {
  group('speechRanges / splitForSpeech（多句合并语段）', () {
    test('短文本整段返回，不再一句一段', () {
      const text = '第一句。第二句！第三句？';
      final segs = splitForSpeech(text);
      expect(segs, [text]);
      expect(speechRanges(text), [(0, text.length)]);
    });

    test('对话密集文本：多句合并，段数远少于句子数', () {
      final text = List.generate(30, (i) => '「第${i + 1}句话。」他答道。').join();
      final segs = splitForSpeech(text);
      // 30 组对话、约 90 个句末标点；合并后只剩少量语段
      expect(segs.length, lessThan(6));
      for (final s in segs) {
        expect(s.length, lessThanOrEqualTo(kSpeechMaxChars + 2));
      }
      // 拼回去不能丢正文（只丢首尾空白）
      expect(
        segs.join().replaceAll(RegExp(r'\s'), ''),
        text.replaceAll(RegExp(r'\s'), ''),
      );
    });

    test('超长无标点文本按 180 字硬切', () {
      final segs = splitForSpeech('啊' * 1350);
      expect(segs.length, 8);
      expect(segs.first.length, 180);
      expect(segs.last.length, 90);
    });

    test('累计到下限后遇句末才切，段长落在 100~180', () {
      final a = '甲' * 110, b = '乙' * 110, c = '丙' * 40;
      final text = '$a。$b。$c。';
      final segs = splitForSpeech(text);
      expect(segs.length, 3);
      expect(segs[0], '$a。');
      expect(segs[1], '$b。');
      expect(segs[2], '$c。');
    });

    test('硬上限前优先挑最后一个句末，不把句子劈成两半', () {
      // 170 字无标点后接一个句号，再接长串：应在句号处切而不是硬切 180
      final a = '甲' * 170;
      final text = '$a。${'乙' * 200}。';
      final segs = splitForSpeech(text);
      expect(segs.first, '$a。');
      expect(segs.first.length, 171);
    });

    test('收尾引号跟着上一语段，下一段不以引号开头', () {
      final a = '甲' * 110;
      final text = '$a。」${'乙' * 110}。';
      final segs = splitForSpeech(text);
      expect(segs[0].endsWith('。」'), isTrue);
      expect(segs[1].startsWith('」'), isFalse);
    });

    test('到下限后保留完整对白、连续标点和嵌套引号，位置对应原文', () {
      final first = '${'风' * 98}「等等……你听见『回来？！』」';
      const second = '“听见了。”';
      final text = '  $first\n $second  ';
      expect(splitForSpeech(text), [first, second]);
      expect(speechRanges(text), [
        (2, 2 + first.length),
        (4 + first.length, text.length - 2),
      ]);
    });

    test('短对白跨上限时退到开引号前，不拆对白', () {
      final lead = '风' * 22;
      const quote = '“你听！外面好像有人。”';
      final text = '$lead$quote';
      expect(speechRanges(text, minimum: 20, maximum: 30), [
        (0, lead.length),
        (lead.length, text.length),
      ]);
    });

    test('长句优先在逗号或双破折号停，不在顿号、时间和千分位停', () {
      for (final pause in ['，', '——']) {
        final lead = '${'甲' * 110}$pause';
        final rest = '清晨、傍晚分别在08:30和18:30清点1,200件${'乙' * 80}。';
        expect(splitForSpeech('$lead$rest'), [lead, rest]);
      }
    });

    test('硬边界不超长、不拆句尾标点或 UTF-16 代理对', () {
      final lead = '甲' * 179;
      for (final tail in ['啊？！”', '𠮷']) {
        final text = '$lead$tail';
        expect(splitForSpeech(text), [lead, tail]);
        expect(speechRanges(text), [(0, 179), (179, text.length)]);
      }
    });

    test('切换语种时复合标点与闭引号仍属于原句', () {
      expect(splitForSpeech('他说。 “Wait?!”然后转身。'), ['他说。', '“Wait?!”', '然后转身。']);
    });

    test('空白不产生空段，区间与文本严格一一对应', () {
      const text = '  \n  第一句。  \n\n  第二句！  ';
      final ranges = speechRanges(text);
      final segs = splitForSpeech(text);
      expect(ranges.length, segs.length);
      for (var i = 0; i < ranges.length; i++) {
        expect(text.substring(ranges[i].$1, ranges[i].$2), segs[i]);
        expect(segs[i].trim(), isNotEmpty);
      }
    });

    test('空文本 / 全空白', () {
      expect(splitForSpeech(''), isEmpty);
      expect(speechRanges('   \n  '), isEmpty);
      expect(splitForSpeech('   \n  '), isEmpty);
    });

    test('自定义上下限仍保证不越界', () {
      final segs = [
        for (final r in speechRanges('甲' * 500, minimum: 30, maximum: 50))
          '甲' * (r.$2 - r.$1),
      ];
      expect(segs, List.filled(10, '甲' * 50));
    });
  });

  group('speechRanges 语种切分（整句换音色）', () {
    test('中英混排：英文整句独立成段，前后中文不混进去', () {
      final zh1 = '他推开那扇门，外面是一片漆黑的风雨。' * 4;
      final en =
          'She opened the door and looked outside. The street was empty.';
      final zh2 = '他愣在门口，久久没有说话。' * 4;
      final segs = splitForSpeech('$zh1$en$zh2');
      expect(segs.length, 3);
      expect(segs[0], zh1);
      expect(segs[1], en);
      expect(segs[2], zh2);
    });

    test('连续英文句按字数合并，不退化成一句一段', () {
      final sentence =
          'He walked down the old street and looked at the windows.';
      final en = List.generate(6, (_) => sentence).join(' ');
      final segs = splitForSpeech(en);
      // 6 句合并成 2~3 段，而不是 6 段
      expect(segs.length, greaterThan(1));
      expect(segs.length, lessThanOrEqualTo(3));
      expect(segs.every((s) => s.endsWith('.')), isTrue);
      expect(segs.every((s) => s.contains(sentence.trim())), isTrue);
    });

    test('日文 / 韩文整句也能单独切出来', () {
      final ja = '彼は窓を開けて外を見た。' * 8;
      final ko = '그가 창문을 열고 밖을 보았다. ' * 6;
      final segs = splitForSpeech('$ja$ko');
      expect(segs.length, 2);
      expect(segs[0], ja);
      expect(segs[1].trim(), ko.trim());
    });

    test('小数与缩写不被误当句末切开', () {
      final text = '他说价格是3.14美元。Mr. Smith walked in and sat down.';
      final segs = splitForSpeech(text);
      expect(segs.any((s) => s == 'Mr.'), isFalse);
      expect(segs.join().contains('3.14'), isTrue);
    });

    test('区间与文本仍严格一一对应', () {
      final text = '中文段落。' * 20 + 'English sentence here. ' + '中文收尾。' * 20;
      final ranges = speechRanges(text);
      for (final r in ranges) {
        expect(text.substring(r.$1, r.$2).trim(), isNotEmpty);
      }
      expect(
        ranges.any((r) => text.substring(r.$1, r.$2).contains('English')),
        isTrue,
      );
    });
  });

  group('SerialTaskQueue（系统 TTS 串行化）', () {
    test('并发提交严格一个接一个，不重叠', () async {
      final queue = SerialTaskQueue();
      final log = <String>[];
      Future<int> job(int id) => queue.run(() async {
        log.add('start$id');
        await Future<void>.delayed(const Duration(milliseconds: 15));
        log.add('end$id');
        return id;
      });

      final results = await Future.wait([job(1), job(2), job(3)]);
      expect(results, [1, 2, 3]);
      expect(log, ['start1', 'end1', 'start2', 'end2', 'start3', 'end3']);
    });

    test('前一个任务失败不会截断队列，也不污染后续结果', () async {
      final queue = SerialTaskQueue();
      final first = queue.run<int>(() async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        throw StateError('TTS_BUSY');
      });
      final second = queue.run(() async => 42);
      await expectLater(first, throwsA(isA<StateError>()));
      expect(await second, 42);
      expect(await queue.run(() async => 'ok'), 'ok');
    });
  });

  group('纯符号跳过 / 章节标题朗读', () {
    test('isSpeakable：任意语种字母可读，纯符号与空白不可读', () {
      expect(isSpeakable('第1章 山雨欲来'), isTrue);
      // 整章英文/日文/韩文必须能读，否则「这一章没有可朗读的内容」
      expect(isSpeakable('Hello world'), isTrue);
      expect(isSpeakable('こんにちは世界'), isTrue);
      expect(isSpeakable('안녕하세요 세계'), isTrue);
      expect(isSpeakable('Привет мир'), isTrue);
      expect(isSpeakable('……'), isFalse);
      expect(isSpeakable('————'), isFalse);
      expect(isSpeakable('◆◆◆ ***'), isFalse);
      expect(isSpeakable('   '), isFalse);
      expect(isSpeakable('12345'), isFalse);
    });

    test('纯英文整章产出朗读段，不再报「没有可朗读的内容」', () {
      final text = List.generate(
        12,
        (i) =>
            'Chapter $i. He opened the door and looked outside. '
            'Nothing was there, but the wind kept blowing through the '
            'old house on the hill.',
      ).join('\n');
      final segs = splitForSpeech(text);
      expect(segs, isNotEmpty);
      expect(
        segs.join().replaceAll(RegExp(r'\s'), ''),
        text.replaceAll(RegExp(r'\s'), ''),
      );
    });

    test('英文标题作为首段插入', () {
      final out = withSpokenTitle(['He opened the door.'], 'Chapter One');
      expect(out.first, 'Chapter One');
      expect(out.length, 2);
    });

    test('纯符号行不产生朗读段（高亮同步跳过）', () {
      expect(splitForSpeech('……'), isEmpty);
      expect(splitForSpeech('———'), isEmpty);
      expect(splitForSpeech('◆ ◆ ◆'), isEmpty);
      expect(speechRanges('……'), isEmpty);
    });

    test('正文按行切分时，纯符号行被丢弃，中文行保留', () {
      // 真实调用是 chapterSpeechSegments 逐行 splitForSpeech，
      // 所以「……」独占一行时整行被跳过。
      final lines = ['他笑了。', '……', '她没有说话。'];
      final segs = lines.expand(splitForSpeech).toList();
      expect(segs, contains('他笑了。'));
      expect(segs, contains('她没有说话。'));
      expect(segs.any((s) => s.contains('…')), isFalse);
      expect(segs.length, 2);
    });

    test('标题正文不含时作为首段插入', () {
      final segs = ['他走进屋里，四下张望。'];
      final out = withSpokenTitle(segs, '第3章 夜访');
      expect(out.first, '第3章 夜访');
      expect(out.length, segs.length + 1);
    });

    test('正文首行已是标题时不重复插入', () {
      final segs = ['第3章 夜访', '他走进屋里。'];
      final out = withSpokenTitle(segs, '第3章 夜访');
      expect(out, equals(segs));
    });

    test('容忍空格与标点差异，仍判为已含标题', () {
      final segs = ['第 3 章，夜访……'];
      final out = withSpokenTitle(segs, '第3章 夜访');
      expect(out, equals(segs));
    });

    test('空标题 / 纯符号标题不插入', () {
      expect(withSpokenTitle(['正文'], ''), equals(['正文']));
      expect(withSpokenTitle(['正文'], '……'), equals(['正文']));
    });
  });

  group('firstLineIsTitle（界面与听书共用的判据）', () {
    // 阅读页要在正文顶上画章名，但如果正文首行已经写着同一行，就不能再画。
    // 听书用 withSpokenTitle 判同一件事 —— 两条判据必须同源。
    test('首行就是章名 → 不再重复渲染', () {
      expect(firstLineIsTitle(['第3章 夜访', '他走进屋里。'], '第3章 夜访'), isTrue);
    });

    test('首行不是章名 → 渲染标题块', () {
      expect(firstLineIsTitle(['他走进屋里。'], '第3章 夜访'), isFalse);
    });

    test('只从首行判断，正文后面提到章名不算', () {
      expect(firstLineIsTitle(['他想起第3章 夜访那一夜。'], '第3章 夜访'), isTrue);
      // 第一行不含、第二行含：标题块仍要画
      expect(firstLineIsTitle(['他走进屋里。', '第3章 夜访'], '第3章 夜访'), isFalse);
    });

    test('容忍空格 / 标点差异', () {
      expect(firstLineIsTitle(['第 3 章，夜访……'], '第3章 夜访'), isTrue);
    });

    test('空正文 / 空标题 / 纯符号标题一律不判为已含', () {
      expect(firstLineIsTitle(const [], '第3章 夜访'), isFalse);
      expect(firstLineIsTitle(['第3章 夜访'], ''), isFalse);
      expect(firstLineIsTitle(['正文'], '……'), isFalse);
    });

    // 这条是「两套判据必须一致」的守门测试：同一组输入，withSpokenTitle
    // 判「已含」时 firstLineIsTitle 也必须判 true，反之亦然。
    //
    // 只对**能朗读的标题**比对：纯符号标题（「……」）withSpokenTitle 根本
    // 不插入，那是「没法念」而不是「正文里已经有」，两条路径在这里
    // 本来就该分叉，不能拿来做一致性断言。
    test('与 withSpokenTitle 判定完全一致', () {
      final cases = <(List<String>, String)>[
        (['第3章 夜访', '正文'], '第3章 夜访'),
        (['正文'], '第3章 夜访'),
        (['第 3 章，夜访……'], '第3章 夜访'),
        (['第一章 开始'], '第1章 开始'),
        (['他想起第3章 夜访那一夜。'], '第3章 夜访'),
      ];
      for (final (lines, title) in cases) {
        expect(isSpeakable(title), isTrue);
        final segs = lines.expand(splitForSpeech).toList();
        final prefixed = withSpokenTitle(segs, title).length > segs.length;
        expect(
          firstLineIsTitle(lines, title),
          !prefixed,
          reason: '「$title」/ 首行「${lines.first}」两套判据不一致',
        );
      }
    });

    // 纯符号标题：两条路径都「当作没有可用标题」——听书不念，界面也不画。
    test('纯符号标题：听书不插入、界面也不渲染标题块', () {
      expect(withSpokenTitle(['正文'], '……'), equals(['正文']));
      expect(firstLineIsTitle(['正文'], '……'), isFalse);
      // 界面侧靠 _chapterTitle 判空来跳过标题块，判据就是 spokenKey
      expect(spokenKey('……'), isEmpty);
    });
  });
}
