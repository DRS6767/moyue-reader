import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/reader_page.dart';

void main() {
  test('平板默认双页，手机默认单页', () {
    expect(
      readerTwoPageEnabled(tablet: true, pageMode: 1, twoPage: null),
      isTrue,
    );
    expect(
      readerTwoPageEnabled(tablet: false, pageMode: 1, twoPage: null),
      isFalse,
    );
  });

  test('手机也能主动打开双页', () {
    expect(
      readerTwoPageEnabled(tablet: false, pageMode: 1, twoPage: true),
      isTrue,
    );
    expect(
      readerTwoPageEnabled(tablet: false, pageMode: 4, twoPage: true),
      isTrue,
    );
  });

  test('用户选过单页后，平板也按单页排', () {
    expect(
      readerTwoPageEnabled(tablet: true, pageMode: 1, twoPage: false),
      isFalse,
    );
  });

  test('上下滚动模式没有页，不能双页', () {
    expect(
      readerTwoPageEnabled(tablet: true, pageMode: 0, twoPage: true),
      isFalse,
    );
  });

  test('卷曲 / 覆盖翻页在平板同样可以双页', () {
    for (final mode in [1, 2, 3, 4]) {
      expect(
        readerTwoPageEnabled(tablet: true, pageMode: mode, twoPage: null),
        isTrue,
        reason: 'pageMode=$mode',
      );
    }
  });
}
