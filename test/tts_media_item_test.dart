/// 媒体通知（MediaSession 元数据）的离线回归测试。
///
/// 只测 [TtsChapterData.toMediaItem] 这个纯函数，不启动 audio_service 前台服务、
/// 不联网、不需要模拟器。覆盖「调速 / 调音色 / 拖进度」重新 publish 时
/// 通知栏标题被刷成空白或占位值的历史 bug。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/tts_events.dart';

void main() {
  group('媒体通知元数据', () {
    test('正常装载：标题用真实章节名，副标题用书名', () {
      const data = TtsChapterData(
        chapterIndex: 7,
        chapterName: '第八章 雪夜',
        segments: ['下雪了。', '他推开门。'],
        bookName: '某某小说',
      );
      final item = data.toMediaItem('', fallbackTitle: '');
      expect(item.title, '第八章 雪夜');
      expect(item.album, '某某小说');
      expect(item.artist, '某某小说');
      expect(item.id, 'chapter-7');
    });

    test('调速/调音色后不带名字重新装载：回退到上一次的真实章节名', () {
      // TtsService.resumeFrom 会复用 handler 缓存的名字；
      // 即便调用方只给了空串，也不能让通知栏标题变空。
      const data = TtsChapterData(
        chapterIndex: 7,
        chapterName: '',
        segments: ['下雪了。'],
        bookName: '',
      );
      final item = data.toMediaItem(
        '某某小说',
        fallbackTitle: '第八章 雪夜',
      );
      expect(item.title, '第八章 雪夜');
      expect(item.album, '某某小说');
    });

    test('从未拿到过章节名：退化为「第 N 章」而不是空白', () {
      const data = TtsChapterData(
        chapterIndex: 0,
        chapterName: '',
        segments: ['正文。'],
      );
      final item = data.toMediaItem('墨阅');
      expect(item.title, '第 1 章');
      expect(item.album, '墨阅');
    });

    test('封面 Uri 原样带进 MediaItem', () {
      final uri = Uri.parse('https://img.example.com/cover.jpg');
      final item = TtsChapterData(
        chapterIndex: 2,
        chapterName: '第三章',
        segments: const ['正文。'],
        bookName: '书名',
        coverUri: uri,
      ).toMediaItem('书名');
      expect(item.artUri, uri);
    });
  });
}
