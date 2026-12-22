/// 人人书库「书荒互助」：读者发帖求书，书友在下面回帖。
///
/// 数据来自公开接口（不需要登录）：
///   GET /v1/request/list?tab=new|hot|all&page=1   每页 20 条
///   GET /v1/request/detail?id=                   带 replies 回复列表
/// status 0 = 还要求书，1 = 已有更新 / 已找到；reply 是站方或楼主的一句话回复。
library;

import 'renren_api.dart';

bool _truthy(Object? v) => v == true || v == 1;

class RequestReply {
  const RequestReply({
    required this.nickname,
    required this.avatar,
    required this.content,
    required this.addtime,
    required this.isVip,
  });

  final String nickname;
  final String avatar;
  final String content;
  final String addtime;
  final bool isVip;

  factory RequestReply.fromMap(Map<String, dynamic> j) => RequestReply(
        nickname: (j['nickname'] ?? '').toString(),
        avatar: (j['avatar'] ?? '').toString(),
        content: (j['content'] ?? '').toString(),
        addtime: (j['addtime'] ?? '').toString(),
        isVip: _truthy(j['is_vip']),
      );
}

class RequestPost {
  const RequestPost({
    required this.id,
    required this.uid,
    required this.nickname,
    required this.avatar,
    required this.isVip,
    required this.bookName,
    required this.author,
    required this.content,
    required this.addtime,
    required this.reply,
    required this.replyTime,
    required this.status,
    required this.likes,
    required this.liked,
    required this.images,
    required this.replies,
  });

  final int id;
  final int uid;
  final String nickname;
  final String avatar;
  final bool isVip;
  final String bookName;
  final String author;
  final String content;
  final String addtime;

  /// 站方/楼主的一句话回复（列表里就有）。
  final String reply;
  final String replyTime;
  final int status;
  final int likes;
  final bool liked;
  final List<String> images;

  /// 只在 detail 接口里有；列表页恒为空。
  final List<RequestReply> replies;

  bool get solved => status != 0;
  String get statusLabel => solved ? '已更新' : '求书中';

  RequestPost copyWith({int? likes, bool? liked, List<RequestReply>? replies, String? reply}) {
    return RequestPost(
      id: id,
      uid: uid,
      nickname: nickname,
      avatar: avatar,
      isVip: isVip,
      bookName: bookName,
      author: author,
      content: content,
      addtime: addtime,
      reply: reply ?? this.reply,
      replyTime: replyTime,
      status: status,
      likes: likes ?? this.likes,
      liked: liked ?? this.liked,
      images: images,
      replies: replies ?? this.replies,
    );
  }

  factory RequestPost.fromMap(Map<String, dynamic> j) {
    final imgs = <String>[];
    final rawImgs = j['images'];
    if (rawImgs is List) {
      for (final e in rawImgs) {
        final s = e.toString().trim();
        if (s.isNotEmpty) imgs.add(s);
      }
    } else if (rawImgs is String && rawImgs.trim().isNotEmpty) {
      for (final s in rawImgs.split(',')) {
        if (s.trim().isNotEmpty) imgs.add(s.trim());
      }
    }
    final rps = <RequestReply>[];
    final rawReplies = j['replies'];
    if (rawReplies is List) {
      for (final e in rawReplies) {
        if (e is Map) {
          rps.add(RequestReply.fromMap(Map<String, dynamic>.from(e)));
        }
      }
    }
    return RequestPost(
      id: (j['id'] as num?)?.toInt() ?? 0,
      uid: (j['uid'] as num?)?.toInt() ?? 0,
      nickname: (j['nickname'] ?? '').toString(),
      avatar: (j['avatar'] ?? '').toString(),
      isVip: _truthy(j['is_vip']),
      bookName: (j['book_name'] ?? '').toString(),
      author: (j['author'] ?? '').toString(),
      content: (j['content'] ?? '').toString(),
      addtime: (j['addtime'] ?? '').toString(),
      reply: (j['reply'] ?? '').toString(),
      replyTime: (j['reply_time'] ?? '').toString(),
      status: (j['status'] as num?)?.toInt() ?? 0,
      likes: (j['likes'] as num?)?.toInt() ?? 0,
      liked: _truthy(j['liked']),
      images: imgs,
      replies: rps,
    );
  }
}

class RequestPage {
  const RequestPage({
    required this.list,
    required this.total,
    required this.page,
    required this.size,
  });

  final List<RequestPost> list;
  final int total;
  final int page;
  final int size;
}

class RenrenRequestApi {
  RenrenRequestApi._();

  static final RenrenRequestApi instance = RenrenRequestApi._();

  Future<RequestPage> list({String tab = 'new', int page = 1}) async {
    final j = await RenrenApi.instance.raw(
      '/v1/request/list',
      query: {'tab': tab, 'page': page},
    );
    final data = j['data'];
    if (data is! Map) {
      return RequestPage(list: const [], total: 0, page: page, size: 20);
    }
    final items = <RequestPost>[];
    final raw = data['list'];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) {
          items.add(RequestPost.fromMap(Map<String, dynamic>.from(e)));
        }
      }
    }
    return RequestPage(
      list: items,
      total: (data['total'] as num?)?.toInt() ?? items.length,
      page: (data['page'] as num?)?.toInt() ?? page,
      size: (data['size'] as num?)?.toInt() ?? 20,
    );
  }

  Future<RequestPage> mine({int page = 1}) async {
    final j = await RenrenApi.instance.requestMine(page: page);
    final data = j['data'];
    if (data is! Map) {
      return RequestPage(list: const [], total: 0, page: page, size: 20);
    }
    final items = <RequestPost>[];
    final raw = data['list'];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) items.add(RequestPost.fromMap(Map<String, dynamic>.from(e)));
      }
    }
    return RequestPage(
      list: items,
      total: (data['total'] as num?)?.toInt() ?? items.length,
      page: (data['page'] as num?)?.toInt() ?? page,
      size: (data['size'] as num?)?.toInt() ?? 20,
    );
  }

  Future<Map<String, dynamic>> add({
    required String bookName,
    String author = '',
    String content = '',
    List<String> images = const <String>[],
  }) => RenrenApi.instance.requestAdd(
    bookName: bookName,
    author: author,
    content: content,
    images: images,
  );

  Future<Map<String, dynamic>> like(int id) => RenrenApi.instance.requestLike(id);

  Future<Map<String, dynamic>> reply(int id, String content) =>
      RenrenApi.instance.requestReply(id, content);

  Future<RequestPost?> detail(int id) async {
    final j = await RenrenApi.instance.raw(
      '/v1/request/detail',
      query: {'id': id},
    );
    final data = j['data'];
    if (data is! Map) return null;
    return RequestPost.fromMap(Map<String, dynamic>.from(data));
  }
}
