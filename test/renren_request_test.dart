import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/renren_request.dart';

void main() {
  test('书荒互助列表项：字段映射与状态文案', () {
    final p = RequestPost.fromMap({
      'id': 259,
      'uid': 37327,
      'nickname': '苔旧巷',
      'avatar': 'https://img.myrrcdn.com/avatar/Noavatar.jpg',
      'is_vip': false,
      'book_name': '碧蓝航线，请指挥官狠狠操控我',
      'author': '',
      'content': '刺猬猫',
      'images': ['https://img.myrrcdn.com/request/a.jpg'],
      'status': 0,
      'reply': '',
      'reply_time': '',
      'likes': 5,
      'liked': 0,
      'addtime': '12-09 09:36',
    });
    expect(p.id, 259);
    expect(p.nickname, '苔旧巷');
    expect(p.isVip, isFalse);
    expect(p.statusLabel, '求书中');
    expect(p.solved, isFalse);
    expect(p.likes, 5);
    expect(p.liked, isFalse);
    expect(p.images, ['https://img.myrrcdn.com/request/a.jpg']);
    expect(p.replies, isEmpty);
    expect(p.addtime, '12-09 09:36');
  });

  test('书荒互助详情：回复数组与已找到状态', () {
    final p = RequestPost.fromMap({
      'id': 46,
      'book_name': '灵异？和我的计时器闪光说去吧',
      'author': '爱你的抛瓦',
      'status': 1,
      'reply': '已更新',
      'reply_time': '2026-11-30 02:56',
      'likes': 3,
      'liked': 1,
      'images': <Object?>[],
      'replies': [
        {
          'uid': 40154,
          'nickname': '北天真',
          'avatar': 'https://img.myrrcdn.com/avatar/Noavatar.jpg',
          'is_vip': true,
          'content': '怎么点赞',
          'addtime': '12-05 10:24',
        },
      ],
    });
    expect(p.solved, isTrue);
    expect(p.statusLabel, '已更新');
    expect(p.liked, isTrue);
    expect(p.replies.length, 1);
    expect(p.replies.first.nickname, '北天真');
    expect(p.replies.first.content, '怎么点赞');
    expect(p.replies.first.isVip, isTrue);
    expect(p.reply, '已更新');
  });

  test('images 兼容逗号串，缺字段不炸', () {
    final p = RequestPost.fromMap({
      'book_name': '只有书名',
      'images': 'https://a.jpg, https://b.jpg',
    });
    expect(p.id, 0);
    expect(p.images, ['https://a.jpg', 'https://b.jpg']);
    expect(p.statusLabel, '求书中');
    expect(p.replies, isEmpty);
    expect(p.liked, isFalse);
  });

  test('copyWith 保留其余字段，只改点赞/回复', () {
    final p = RequestPost.fromMap({
      'id': 46,
      'book_name': '灵异？和我的计时器闪光说去吧',
      'author': '爱你的抛瓦',
      'status': 1,
      'likes': 3,
      'liked': 0,
      'replies': [],
    });
    final q = p.copyWith(likes: 4, liked: true, reply: '已收录');
    expect(q.likes, 4);
    expect(q.liked, isTrue);
    expect(q.reply, '已收录');
    expect(q.bookName, p.bookName);
    expect(q.author, p.author);
    expect(q.replies.length, 0);
    expect(q.id, 46);
  });
}
