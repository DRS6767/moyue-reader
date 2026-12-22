import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/audio_source.dart';

void main() {
  group('looksLikeAudioUrl', () {
    test('直链扩展名', () {
      expect(looksLikeAudioUrl('https://cdn.x.com/a/b.mp3'), isTrue);
      expect(looksLikeAudioUrl('https://cdn.x.com/a/b.M4A'), isTrue);
      expect(looksLikeAudioUrl('https://cdn.x.com/a/b.m3u8'), isTrue);
      expect(looksLikeAudioUrl('https://cdn.x.com/a/b.mp3?token=abc'), isTrue);
      expect(looksLikeAudioUrl('/audio/x.flac'), isTrue);
    });

    test('网页路径里有 mp3 字样不算直链', () {
      expect(looksLikeAudioUrl('https://x.com/mp3/123.html'), isFalse);
      expect(looksLikeAudioUrl('https://x.com/play?id=9527'), isFalse);
      expect(looksLikeAudioUrl(''), isFalse);
    });
  });

  group('extractFromHtml', () {
    // 九酷音乐那条源的原样规则：body 为空 = 直接在整页上跑正则。
    const rule = r'##mp3:"([^"]+)"\}##$1###';
    // 站点把播放配置写成 JS 字面量（九酷就是这样）
    const html = '<html><script>var cfg={mp3:"https://cdn.9ku.com/1.mp3"}</script></html>';

    test('body 为空时按整页正则取地址', () async {
      final out = await AudioResolver.extractFromHtml(rule, html, 'https://m.9ku.com');
      expect(out, 'https://cdn.9ku.com/1.mp3');
    });

    test('CSS 规则取属性', () async {
      const page = '<div class="player"><audio data-url="/x/y.mp3" src="/x/z.mp3"></audio></div>';
      final out = await AudioResolver.extractFromHtml(
        '.player audio@data-url',
        page,
        'https://a.com/play/1',
      );
      expect(out, '/x/y.mp3');
    });

    test('规则写坏不抛，交给兜底', () async {
      final out = await AudioResolver.extractFromHtml(
        r'##([##$1###',
        html,
        'https://a.com',
      );
      expect(out, isEmpty);
    });

    test('规则空串', () async {
      final out = await AudioResolver.extractFromHtml('', html, 'https://a.com');
      expect(out, isEmpty);
    });
  });

  group('scanHtml 兜底', () {
    test('播放器脚本里的 mp3 变量', () {
      final out = AudioResolver.scanHtml(
        '<script>player.setup({mp3:"https://cdn.x.com/a.mp3"});</script>',
      );
      expect(out, 'https://cdn.x.com/a.mp3');
    });

    test('audio 标签（source 子节点优先）', () {
      final out = AudioResolver.scanHtml(
        '<audio controls><source src="https://cdn.x.com/b.m4a" type="audio/mp4"></audio>',
      );
      expect(out, 'https://cdn.x.com/b.m4a');
    });

    test('裸的相对地址 + data-src', () {
      final out = AudioResolver.scanHtml('<div data-src="/static/c.ogg"></div>');
      expect(out, '/static/c.ogg');
    });

    test('没有任何音频地址', () {
      expect(AudioResolver.scanHtml('<html><body>没有播放器</body></html>'), isEmpty);
    });
  });
}
