import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/listen_book_page.dart';

void main() {
  group('听书控制条状态', () {
    test('第一章禁用上一章，后续章节可用', () {
      expect(listenCanGoPrevious(-1), isFalse);
      expect(listenCanGoPrevious(0), isFalse);
      expect(listenCanGoPrevious(1), isTrue);
    });

    test('最后一章禁用下一章，未选章时也禁用', () {
      expect(listenCanGoNext(-1, 3), isFalse);
      expect(listenCanGoNext(0, 3), isTrue);
      expect(listenCanGoNext(1, 3), isTrue);
      expect(listenCanGoNext(2, 3), isFalse);
      expect(listenCanGoNext(3, 3), isFalse);
    });

    test('音轨尚未载入时禁用快进快退', () {
      expect(listenCanSeek(-1, const Duration(seconds: 10)), isFalse);
      expect(listenCanSeek(0, Duration.zero), isFalse);
      expect(listenCanSeek(0, const Duration(seconds: 10)), isTrue);
    });
  });
}
