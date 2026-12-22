/// 番茄书评解析的契约测试。
///
/// 三条硬要求，逐条钉在这里：
///   ① **精度**：18 位雪花 id 进 Dart 必须一位不差（Dart 的 int 是 64 位）。
///      真实响应里 `comment_id` 是 `…0014000` —— 那是**服务端**用 float64
///      编码 JSON 数字时就截断了（同一份 body 的 URL 字符串里 id 是精确的），
///      所以这里只手写 18 位数字验证解析无损，不假装样本是真值；
///   ② **容错**：任何脏数据都返回 `null` / 空列表，绝不抛异常 ——
///      书评是锦上添花，一条脏 JSON 不能把详情页炸掉；
///   ③ **链接解析**：用户从 App 里复制出来的是一整段中文分享文案，不是干净
///      的 URL，`parseReviewLink` 必须能从里面抠出 `(bookId, commentId)`。
///
/// fixture 来源：`tool/_fq_comment_sample.json` 的**逐字节副本**（同一次实网
/// 请求，`bookId=7186323174714248248&commentId=7467582440170013464`）。测试不跨
/// 目录读 `tool/`，那份文件将来被清理也不会让测试变红。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/fanqie_review.dart';

String _fixture() => File(
  'test/fixtures/fq_comment_sample.json',
).readAsStringSync();

void main() {
  group('真实响应（fixture）', () {
    late FqReviewBundle bundle;

    setUpAll(() {
      final b = FqReviewBundle.tryParse(_fixture());
      expect(b, isNotNull, reason: 'code=0 的真实响应必须解析出来');
      bundle = b!;
    });

    test('整体：1 条主书评、楼中楼空、书非空', () {
      expect(bundle.comments.length, 1);
      expect(bundle.replies, isEmpty);
      expect(bundle.novel, isNotNull);
      expect(bundle.otherCommentCount, 0);
    });

    test('作者：昵称与「楼主」徽章', () {
      final u = bundle.comments.first.user;
      expect(u.nickName, '朝云大圣');
      expect(u.label, '楼主');
      expect(u.avatar, startsWith('https://'));
      expect(u.userId, 2505120060025740);
    });

    test('互动与评分：15 赞 / 10 分满分 / 阅读 52770 秒', () {
      final c = bundle.comments.first;
      expect(c.diggCount, 15);
      expect(c.replyCount, 0);
      expect(c.score, 10);
      expect(c.readDuration, 52770);
      // 52770 / 3600 = 14.65 → 番茄显示「阅读14小时后点评」
      expect(c.readHours, 14);
      expect(c.imageUrls, isEmpty);
      // 样本正文 968 字（含换行），属于「一屏放不下」的长评。
      expect(c.text.length, greaterThan(900), reason: '样本是一条近千字长评');
      expect(c.text, contains('救赎与成长'));
    });

    test('时间戳是**秒级**：1738683787 → 2025-02-04', () {
      final d = bundle.comments.first.date;
      expect(d, isNotNull);
      expect(d!.year, 2025);
      expect(d.month, 2);
      expect(d.day, 4);
    });

    test('书：标题/作者/评分 8.5/已完结/标签', () {
      final n = bundle.novel!;
      expect(n.title, '就算是假千金也要勇敢摆烂');
      expect(n.authorName, '纪扶染');
      expect(n.score, 8.5);
      expect(n.finishStatus, '已完结');
      expect(n.readCount, 107038);
      expect(n.wordCount, 659512);
      expect(n.dimList, isNotEmpty);
      expect(n.dimList, contains('现代言情'));
      expect(n.coverUrl, startsWith('https://'));
    });

    test('雪花 id：**服务端**已按 double 序列化，我们照收到的位数收（不补零不猜）', () {
      // 实测：请求 `commentId=7467582440170013464`，服务端回来的 JSON 数字是
      // `7467582440170014000`（尾数被 float64 截断，18 位只剩 15 位有效）。
      // 同一份 body 里的 URL 字符串 `…/page/7186323174714248248` 又是精确的 ——
      // 所以丢精度的是**它的 JSON number 编码**，不是我们的解析（见下一条用例：
      // 手写 18 位数字进 Dart，能一位不差地读出来）。
      final raw = _fixture();
      expect(raw, contains('"comment_id":7467582440170014000'));
      expect(raw, contains('/page/7186323174714248248'));

      expect(bundle.comments.first.commentId, 7467582440170014000);
      expect(bundle.novel!.bookId, 7186323174714248000);
    });
  });

  group('精度：int 接得住雪花 id', () {
    test('手写 18 位 id 原样保留，且大于 JS 的安全整数', () {
      const body =
          '{"code":0,"data":{"comments":[{"info":{"comment_id":7467582440170013464,'
          '"score":9,"text":"x"},"user":{"nick_name":"n"}}]}}';
      final b = FqReviewBundle.tryParse(body);
      expect(b, isNotNull);
      expect(b!.comments.single.commentId, 7467582440170013464);
      expect(b.comments.single.commentId > 9007199254740991, isTrue);
    });

    test('字符串形态的数字也能收（后端有的字段是字符串）', () {
      const body =
          '{"code":0,"data":{"comments":[{"info":{"comment_id":"7467582440170013464",'
          '"digg_count":"12","score":"8.5"}}]}}';
      final c = FqReviewBundle.tryParse(body)!.comments.single;
      expect(c.commentId, 7467582440170013464);
      expect(c.diggCount, 12);
      expect(c.score, 8.5);
    });
  });

  group('容错：不抛异常', () {
    test('空串 → null', () {
      expect(FqReviewBundle.tryParse(''), isNull);
      expect(FqReviewBundle.tryParse('   \n '), isNull);
    });

    test('非 JSON → null', () {
      expect(FqReviewBundle.tryParse('<html>502 Bad Gateway</html>'), isNull);
    });

    test('顶层是数组 → null', () {
      expect(FqReviewBundle.tryParse('[1,2,3]'), isNull);
    });

    test('code != 0 → null', () {
      expect(
        FqReviewBundle.tryParse('{"code":10001,"message":"err","data":null}'),
        isNull,
      );
    });

    test('code == 0 但 data 为 null → null', () {
      expect(FqReviewBundle.tryParse('{"code":0,"data":null}'), isNull);
    });

    test('comments 缺失 → 空列表（不是 null）', () {
      final b = FqReviewBundle.tryParse('{"code":0,"data":{}}');
      expect(b, isNotNull);
      expect(b!.comments, isEmpty);
      expect(b.replies, isEmpty);
      expect(b.novel, isNull);
      expect(b.otherCommentCount, 0);
    });

    test('info 缺失 / user 为 null / text 为 null → 默认值', () {
      const body =
          '{"code":0,"data":{"comments":[{"info":{},"user":null},'
          '{"info":{"text":null},"user":{"nick_name":null}}]}}';
      final b = FqReviewBundle.tryParse(body)!;
      expect(b.comments.length, 2);
      for (final c in b.comments) {
        expect(c.commentId, 0);
        expect(c.text, '');
        expect(c.score, 0);
        expect(c.user.nickName, '');
        expect(c.user.label, '');
        expect(c.imageUrls, isEmpty);
        expect(c.date, isNull);
        expect(c.hasText, isFalse);
      }
      // 头像占位要有个字可显示，不能是空串。
      expect(b.comments.first.user.initial, '读');
    });

    test('comments 里混着非对象元素 → 跳过，不崩', () {
      const body =
          '{"code":0,"data":{"comments":[1,"x",null,{"info":{"text":"留我"}}]}}';
      final b = FqReviewBundle.tryParse(body)!;
      expect(b.comments.length, 1);
      expect(b.comments.single.text, '留我');
    });

    test('novel 为 null → bundle.novel 为 null，评论仍可读', () {
      const body =
          '{"code":0,"data":{"novel":null,"comments":[{"info":{"text":"a"}}]}}';
      final b = FqReviewBundle.tryParse(body)!;
      expect(b.novel, isNull);
      expect(b.comments.single.text, 'a');
    });

    test('novel 是「全空对象」→ 当没有书（不画空书卡）', () {
      final b = FqReviewBundle.tryParse('{"code":0,"data":{"novel":{}}}')!;
      expect(b.novel, isNull);
    });

    test('楼中楼：字段宽松也能解析，缺字段给默认值', () {
      const body =
          '{"code":0,"data":{"replies":['
          '{"info":{"text":"同意","comment_id":11},"user":{"nick_name":"A","label":"首评"}},'
          '{"text":"平铺形状"}'
          ']}}';
      final b = FqReviewBundle.tryParse(body)!;
      expect(b.replies.length, 2);
      expect(b.replies.first.nickName, 'A');
      expect(b.replies.first.label, '首评');
      expect(b.replies.first.text, '同意');
      expect(b.replies.last.nickName, '');
      expect(b.replies.last.text, '平铺形状');
    });

    test('多评：others 从第 2 条开始，otherCommentCount 只算其余', () {
      const body =
          '{"code":0,"data":{"comments":['
          '{"info":{"text":"主"}},{"info":{"text":"一"}},{"info":{"text":"二"}}'
          ']}}';
      final b = FqReviewBundle.tryParse(body)!;
      expect(b.comments.length, 3);
      expect(b.otherCommentCount, 2);
      expect(b.others.map((c) => c.text), ['一', '二']);
    });
  });

  group('parseReviewLink：从分享文案里抠 id', () {
    const book = 7186323174714248248;
    const comment = 7467582440170013464;

    test('纯 https URL', () {
      final hit = parseReviewLink(
        'https://fanqienovel.com/comment/$book-$comment',
      );
      expect(hit, isNotNull);
      expect(hit!.bookId, book);
      expect(hit.commentId, comment);
    });

    test('带 ?share_token=… 查询串', () {
      final hit = parseReviewLink(
        'https://fanqienovel.com/comment/$book-$comment?share_token=abc123',
      );
      expect(hit?.commentId, comment);
    });

    test('前后包一堆中文的分享文案', () {
      const share =
          '【就算是假千金也要勇敢摆烂】这本书太顶了，快来看书评！'
          ' https://fanqienovel.com/comment/$book-$comment?share_token=xyz '
          '—— 来自番茄小说 App';
      final hit = parseReviewLink(share);
      expect(hit?.bookId, book);
      expect(hit?.commentId, comment);
    });

    test('http:// （没有 s）', () {
      final hit = parseReviewLink(
        'http://fanqienovel.com/comment/$book-$comment',
      );
      expect(hit?.bookId, book);
    });

    test('www. 前缀', () {
      final hit = parseReviewLink(
        'https://www.fanqienovel.com/comment/$book-$comment',
      );
      expect(hit?.commentId, comment);
    });

    test('非书评链接一律 null', () {
      expect(parseReviewLink(''), isNull);
      expect(parseReviewLink('随便一段中文'), isNull);
      // 书籍详情页没有书评 id
      expect(parseReviewLink('https://fanqienovel.com/page/7186323174714248248'), isNull);
      // id 不是数字
      expect(parseReviewLink('https://fanqienovel.com/comment/abc-1'), isNull);
      // 只有一段 id（缺 commentId）
      expect(parseReviewLink('https://fanqienovel.com/comment/7186323174714248248'), isNull);
      // 全零不认
      expect(parseReviewLink('https://fanqienovel.com/comment/0-0'), isNull);
    });

    test('超长数字串不溢出（返回 null，不抛）', () {
      expect(
        parseReviewLink(
          'https://fanqienovel.com/comment/99999999999999999999999-1',
        ),
        isNull,
      );
    });
  });
}
