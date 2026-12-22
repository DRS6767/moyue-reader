# -*- coding: utf-8 -*-
"""番茄书评：找能匿名拿到的结构化评论接口。

上一轮结论是「PC 端没有书评 JSON 接口」，但那个结论基于两个错误前提：
  1. 只试了 /api/comment/list?bookId= 这一类 REST 形态；
  2. 没看懂 book 页 SSR 里内嵌的请求日志。

SSR 日志里明确写着内部路由 `/comment/{bookId}-{commentId}`、
RPC 方法 `GetNovelBookCommentDetailReq(BookId, CommentId, Platform, UserId, ...)`，
且返回 code=2053「参数错误」（因为 CommentId 传了 0）。
所以真接口是「路径段带 bookId-commentId」的形态，不是 query 形态。

本脚本要回答三件事：
  A. web 路由 /comment/{id}-0 是否可达、返回什么
  B. book 页 SSR 里是否带评论列表（comments 字段）
  C. App 端 api5-normal-*.fqnovel.com 的 novel/book/comment/list 是否匿名可用

用法: python tool/probe_fq_comment_api.py [bookId]
"""
import json
import re
import sys
import urllib.error
import urllib.request

OP = urllib.request.build_opener(urllib.request.ProxyHandler({}))
UA_PC = ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
         '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36')
UA_APP = 'com.dragon.read/6.5.0 (Linux; U; Android 13; zh_CN; Pixel 6; Build/TQ3A.230901.001)'


def fetch(url, referer='https://fanqienovel.com/', ua=UA_PC, timeout=15):
    req = urllib.request.Request(url, headers={
        'User-Agent': ua,
        'Accept': 'application/json, text/html, */*',
        'Accept-Language': 'zh-CN,zh;q=0.9',
        'Referer': referer,
    })
    try:
        with OP.open(req, timeout=timeout) as r:
            raw = r.read(2_000_000)
            return r.status, raw.decode('utf-8', 'ignore'), r.geturl()
    except urllib.error.HTTPError as e:
        try:
            body = e.read().decode('utf-8', 'ignore')
        except Exception:
            body = ''
        return e.code, body, url
    except Exception as e:  # noqa: BLE001
        return -1, 'EXC %s: %s' % (type(e).__name__, e), url


def ssr_comment_state(html):
    """从 SSR 里抠 comment slice，返回 (是否成功, 摘要)。"""
    i = html.find('"comment":{"data"')
    if i < 0:
        return None
    seg = html[i:i + 600]
    code = re.search(r'"code":(-?\d+)', seg)
    msg = re.search(r'"message":"([^"]{0,60})', seg)
    j = html.find('"comments":', i)
    cmts = html[j:j + 120] if j > 0 else ''
    nonempty = not cmts.startswith('"comments":[]')
    return {
        'code': code.group(1) if code else '?',
        'msg': msg.group(1) if msg else '',
        'commentsField': cmts[:100],
        'commentsNonEmpty': nonempty,
    }


def try_urls(book_id):
    tests = [
        ('web 书评详情路由', 'https://fanqienovel.com/comment/%s-0' % book_id),
        ('web 书评详情路由(带 page/)', 'https://fanqienovel.com/page/comment/%s-0' % book_id),
        ('web book 页 SSR', 'https://fanqienovel.com/page/%s' % book_id),
        ('web 书评 tab', 'https://fanqienovel.com/page/%s?tab=comment' % book_id),
    ]
    for label, url in tests:
        st, body, final = fetch(url)
        info = ssr_comment_state(body) if 'text/html' in body[:200] or '<html' in body.lower() else None
        print('\n=== %s' % label)
        print('  URL   : %s' % url)
        print('  HTTP  : %s  len=%d  final=%s' % (st, len(body), final))
        if info:
            print('  SSR   : code=%s msg=%s commentsNonEmpty=%s' %
                  (info['code'], info['msg'], info['commentsNonEmpty']))
            print('  字段  : %s' % info['commentsField'])
        else:
            print('  body  : %s' % re.sub(r'\s+', ' ', body)[:160])


APP_TESTS = [
    ('app 书评列表 v1', 'https://api5-normal-lf.fqnovel.com/novel/book/comment/list/v1/'),
    ('app 书评列表(短域)', 'https://novel.snssdk.com/novel/book/comment/list/v1/'),
    ('app 书评列表(fqnovel)', 'https://api5-normal-lq.fqnovel.com/novel/book/comment/list/v1/'),
    ('app 书评列表 v2', 'https://api5-normal-lf.fqnovel.com/novel/book/comment/list/v2/'),
    ('app 段评列表', 'https://api5-normal-lf.fqnovel.com/novel/chapter/comment/list/v1/'),
]
COMMON = ('&count=20&offset=0&aid=1967&app_name=novelapp&device_platform=android'
          '&version_code=650&os_version=13&channel=0&iid=0&device_id=0&tab=all')


def try_app(book_id):
    for label, base in APP_TESTS:
        for key in ('book_id', 'bookId', 'item_id'):
            url = '%s?%s=%s%s' % (base, key, book_id, COMMON)
            st, body, _ = fetch(url, referer='https://api5-normal-lf.fqnovel.com/',
                                ua=UA_APP)
            mark = ''
            if st == 200:
                try:
                    j = json.loads(body)
                    if isinstance(j, dict):
                        mark = 'JSON keys=%s' % list(j.keys())[:6]
                        d = j.get('data')
                        if isinstance(d, dict) and d:
                            mark += ' data=%s' % list(d.keys())[:8]
                        elif isinstance(d, list):
                            mark += ' data=list(%d)' % len(d)
                except Exception:
                    mark = 'NON-JSON %s' % re.sub(r'\s+', ' ', body)[:80]
            print('  %-4s %-22s %-9s len=%-6d %s' % (st, label, key, len(body), mark))
            if st == 200 and '"data"' in body and body.strip().startswith('{'):
                print('       BODY: %s' % re.sub(r'\s+', ' ', body)[:400])
                return True
    return False


if __name__ == '__main__':
    bid = sys.argv[1] if len(sys.argv) > 1 else '7143038691944959011'
    print('book id =', bid)
    try_urls(bid)
    print('\n=== App 端接口')
    ok = try_app(bid)
    print('\nAPP_HIT=%s' % ok)
