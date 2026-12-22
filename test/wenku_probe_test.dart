// 文库线路探测的纯函数与保鲜期（v1.26.37）。
//
// 探测本身要真发请求、而且是串行走常驻 WebView，测不了；这里钉的是两件
// 能离线判断的事：
//   1. `looksLoginable` 的判据 —— 它决定「哪个镜像算通」，判错就会把
//      「本站已关闭」的公告页当成好线路，之后每次取正文都失败；
//   2. 保鲜期常量 —— 它决定用户重复点「检测线路」要不要再等一轮。
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/wenku/wenku_repository.dart';
import 'package:moyue_reader/wenku/wenku_rules.dart';

void main() {
  group('looksLoginable：真登录页 vs 关闭公告页', () {
    test('带密码输入框的表单页判为可登录', () {
      const html = '<form name="frmlogin" method="post">'
          '<input type="text" name="username">'
          '<input type="password" name="password">'
          '<input type="submit" value="登录"></form>';
      expect(WenkuRepository.looksLoginable(html), isTrue);
    });

    test('三种判据各自单独成立', () {
      expect(WenkuRepository.looksLoginable('<input type="password">'), isTrue);
      expect(WenkuRepository.looksLoginable('<form name="frmlogin">'), isTrue);
      expect(WenkuRepository.looksLoginable('<input name="password">'), isTrue);
    });

    test('「本站正式关闭」公告页不算可登录', () {
      // 死镜像首页往往几千字，只看体积必然误判——这条是当初踩出来的。
      final html = '<html><body><div class="notice">'
          '本站正式关闭，感谢各位多年的陪伴。如需继续阅读请移步其他站点。'
          '${'　' * 460}</div></body></html>';
      expect(html.length, greaterThan(500), reason: '构造前提：页面体积足够大');
      expect(WenkuRepository.looksLoginable(html), isFalse);
    });

    test('空响应与纯错误页都不算', () {
      expect(WenkuRepository.looksLoginable(''), isFalse);
      expect(WenkuRepository.looksLoginable('<h1>502 Bad Gateway</h1>'), isFalse);
      expect(WenkuRepository.looksLoginable('Cloudflare Ray ID: abc123'), isFalse);
    });

    test('大小写敏感：Password 大写不误判', () {
      // 站点模板是固定的，过宽的大小写匹配反而会把「Password」这类
      // 无关文案当成表单。这条钉住不要随手改成 toLowerCase 包含判断。
      expect(WenkuRepository.looksLoginable('Please enter your Password'), isFalse);
    });
  });

  group('探测预算常量', () {
    test('单候选超时 7 秒：四个候选最坏 28 秒而不是两分钟', () {
      expect(WenkuRepository.probeTimeout, const Duration(seconds: 7));
      final worst =
          WenkuRepository.probeTimeout * (WenkuRules.mirrors.length + 1);
      expect(worst.inSeconds, lessThan(40));
    });

    test('保鲜期 10 分钟', () {
      expect(WenkuRepository.probeTtl, const Duration(minutes: 10));
    });

    test('保鲜期短于「用户会不会忘记结果」的量级', () {
      // 太长（比如 1 小时）会让线路换域名后一直用旧地址；
      // 太短（比如 1 分钟）等于每次点检测都重探。
      expect(WenkuRepository.probeTtl.inMinutes, inInclusiveRange(5, 30));
    });
  });
}