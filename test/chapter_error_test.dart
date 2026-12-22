import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/chapter_error.dart';

/// 下载循环怎么区分「值得重试」和「再试也没用」。
///
/// 事实依据：504 本 748 章的书，付费章全在锁章页被拒。旧逻辑对每章失败一律
/// 重试 3 次 —— 748 × 3 = 2244 次往返，跑完界面只写「已缓存 63 章」，
/// 用户既不知道是没登录还是没买，也白等了整整一轮。
///
/// 权限问题是**按账号**算的：重试一万次结果一样。所以这类异常带 `fatal`，
/// 下载循环见到即整本停。这里锁定那个语义，防止将来被「统一改成重试」冲掉。
void main() {
  test('付费章未购买是不可恢复的：不该重试，该整本停', () {
    const e = ChapterAccessException(
      '这一章是付费章：先在书源列表点「登录」',
      blocker: ChapterBlocker.purchase,
    );
    expect(e.fatal, isTrue);
  });

  test('站点要求登录同样是不可恢复的', () {
    const e = ChapterAccessException(
      '站点要求登录才能打开这一章',
      blocker: ChapterBlocker.login,
    );
    expect(e.fatal, isTrue);
  });

  test('风控页（出错啦）按可重试处理：那是会话状态，不是权限', () {
    const e = ChapterAccessException(
      '菠萝包正文页返回「出错啦」',
      blocker: ChapterBlocker.blocked,
    );
    expect(e.fatal, isFalse);
  });

  test('默认不带 blocker 的异常仍然走原路：重试 3 次', () {
    const e = ChapterAccessException('网络超时');
    expect(e.blocker, ChapterBlocker.none);
    expect(e.fatal, isFalse);
  });

  test('toString 就是给用户看的那句话，不带 Exception: 前缀', () {
    const e = ChapterAccessException('这一章需要购买');
    expect('$e', '这一章需要购买');
    expect(e.toString().startsWith('Exception: '), isFalse);
  });

  test('我就是 Exception，下载循环里 catch (e) 的 is 判断能命中', () {
    const Object e = ChapterAccessException('x', blocker: ChapterBlocker.login);
    expect(e is ChapterAccessException, isTrue);
    expect(e is Exception, isTrue);
  });
}