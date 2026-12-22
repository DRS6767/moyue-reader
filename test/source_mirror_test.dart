/// 书源镜像选择：host 重写与模型选项的离线单测。
///
/// 纯函数与模型，不依赖网络、不依赖 Flutter binding。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_repo.dart';

BookSource _src(String url, List<String> mirrors) => BookSource(
      name: '测试源',
      url: url,
      searchUrl: '/search?key={{key}}',
      mirrorUrls: mirrors,
    );

void main() {
  group('BookSource 镜像选项', () {
    test('无镜像时 hostOptions 只有主域名，effectiveUrl 是主域名', () {
      final s = _src('https://www.example.com', const []);
      expect(s.hostOptions, ['https://www.example.com']);
      expect(s.effectiveUrl, 'https://www.example.com');
      expect(s.hasMirrors, isFalse);
    });

    test('hostOptions 主域名永远排第一，重复镜像被去重', () {
      final s = _src('https://www.example.com', [
        'https://m.example.com',
        'https://www.example.com',
        'https://wap.example.com',
      ]);
      expect(s.hostOptions, [
        'https://www.example.com',
        'https://m.example.com',
        'https://wap.example.com',
      ]);
      expect(s.hasMirrors, isTrue);
    });

    test('selectedMirror 非法（不在 hostOptions）时回落到主域名', () {
      final s = _src('https://www.example.com', ['https://m.example.com']);
      s.selectedMirror = 'https://evil.com';
      expect(s.effectiveUrl, 'https://www.example.com');
      s.selectedMirror = 'https://m.example.com';
      expect(s.effectiveUrl, 'https://m.example.com');
    });

    test('fromJson / toJson 保留镜像与选中项', () {
      final s = _src('https://www.example.com', ['https://m.example.com']);
      s.selectedMirror = 'https://m.example.com';
      final j = s.toJson();
      expect(j['mirrorUrls'], ['https://m.example.com']);
      expect(j['selectedMirror'], 'https://m.example.com');
      final back = BookSource.fromJson(j);
      expect(back.mirrorUrls, ['https://m.example.com']);
      expect(back.selectedMirror, 'https://m.example.com');
      expect(back.effectiveUrl, 'https://m.example.com');
    });

    test('没有选中项时 toJson 不写 selectedMirror', () {
      final s = _src('https://www.example.com', ['https://m.example.com']);
      expect(s.toJson().containsKey('selectedMirror'), isFalse);
    });
  });

  group('SourceRepo.applyMirror host 重写', () {
    final s = _src('https://m.ciyuanji.com', ['https://www.ciyuanji.com']);

    test('主域名 URL 在选中镜像时重写到镜像', () {
      s.selectedMirror = 'https://www.ciyuanji.com';
      expect(
        SourceRepo.applyMirror('https://m.ciyuanji.com/book/1.html', s),
        'https://www.ciyuanji.com/book/1.html',
      );
    });

    test('镜像 URL 在选中主域名时重写回主域名（旧搜索结果不失效）', () {
      s.selectedMirror = null;
      expect(
        SourceRepo.applyMirror('https://www.ciyuanji.com/book/1.html', s),
        'https://m.ciyuanji.com/book/1.html',
      );
    });

    test('query 与 fragment 原样保留', () {
      s.selectedMirror = 'https://www.ciyuanji.com';
      expect(
        SourceRepo.applyMirror(
          'https://m.ciyuanji.com/search?q=abc#top',
          s,
        ),
        'https://www.ciyuanji.com/search?q=abc#top',
      );
    });

    test('端口随选中域名变化（本地调试源）', () {
      final local = _src('http://127.0.0.1:8000', ['http://127.0.0.1:9000']);
      local.selectedMirror = 'http://127.0.0.1:9000';
      expect(
        SourceRepo.applyMirror('http://127.0.0.1:8000/book/1', local),
        'http://127.0.0.1:9000/book/1',
      );
    });

    test('不在域名族里的外链 CDN 一律不动', () {
      s.selectedMirror = 'https://www.ciyuanji.com';
      expect(
        SourceRepo.applyMirror('https://cdn.example.com/img/1.jpg', s),
        'https://cdn.example.com/img/1.jpg',
      );
    });

    test('同后缀不同域（ciyuanji.com.evil.com）不误伤', () {
      s.selectedMirror = 'https://www.ciyuanji.com';
      expect(
        SourceRepo.applyMirror('https://m.ciyuanji.com.evil.com/x', s),
        'https://m.ciyuanji.com.evil.com/x',
      );
    });

    test('相对路径与非 http scheme 原样返回', () {
      s.selectedMirror = 'https://www.ciyuanji.com';
      expect(SourceRepo.applyMirror('/book/1.html', s), '/book/1.html');
      expect(SourceRepo.applyMirror('manga:local/1', s), 'manga:local/1');
    });

    test('无镜像的源不改变任何 URL', () {
      final plain = _src('https://www.example.com', const []);
      expect(
        SourceRepo.applyMirror('https://www.example.com/a', plain),
        'https://www.example.com/a',
      );
    });
  });
}
