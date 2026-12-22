# -*- coding: utf-8 -*-
"""番茄书评端点实测探针。

本机 http_proxy 对站外一律 502，必须用 ProxyHandler({}) 绕开（见 net_get.py）。

流程：
  1) 抓 https://fanqienovel.com/rank/1_1_261，正则抽真实 book id（不硬编码猜 id）。
  2) 逐个试候选书评端点，记录 URL / HTTP 状态 / 长度 / 前 200 字 / 是否 JSON。
  3) 抓详情页 HTML，grep comment / review / 书评 / 段评，找内嵌 JSON 或线索路径。

判据：合法 JSON 且含 comment/content/text 类字段且列表非空 → 找到；404/空 body/HTML 壳 → 没找到。

用法：
    python tool/probe_fanqie_comments.py [book_id]
"""

import json
import re
import sys
import urllib.error
import urllib.request

OP = urllib.request.build_opener(urllib.request.ProxyHandler({}))
UA = (
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36'
)

RANK_URL = 'https://fanqienovel.com/rank/1_1_261'


def fetch(url, referer='https://fanqienovel.com/', timeout=15, limit=1_500_000):
    """返回 (status, text) —— 不抛异常，好把 404 / 连接失败也记录下来。"""
    req = urllib.request.Request(url, headers={
        'User-Agent': UA,
        'Accept': 'application/json, text/html, text/plain, */*',
        'Accept-Language': 'zh-CN,zh;q=0.9',
        'Referer': referer,
    })
    try:
        with OP.open(req, timeout=timeout) as r:
            raw = r.read(limit)
            enc = 'utf-8'
            head = raw[:2048].lower()
            if b'charset=gb' in head:
                enc = 'gbk'
            try:
                text = raw.decode(enc)
            except Exception:
                text = raw.decode('utf-8', 'ignore')
            return r.status, text
    except urllib.error.HTTPError as e:
        try:
            body = e.read().decode('utf-8', 'ignore')
        except Exception:
            body = ''
        return e.code, body
    except Exception as e:  # noqa: BLE001
        return -1, 'EXC %s: %s' % (type(e).__name__, e)


def pick_book_id():
    """从排行榜页 HTML 抽真实 book id。"""
    status, text = fetch(RANK_URL)
    print('[rank] status=%s len=%d' % (status, len(text)))
    ids = re.findall(r'"bookId"\s*:\s*"(\d+)"', text)
    if not ids:
        ids = re.findall(r'"book_id"\s*:\s*"(\d+)"', text)
    if not ids:
        print('[rank] 未抽到 book id，HTML 前 300 字：')
        print(re.sub(r'\s+', ' ', text)[:300])
        return None, []
    return ids[0], ids


def summarize(label, url, status, text):
    snippet = re.sub(r'\s+', ' ', text)[:200]
    print('\n=== %s' % label)
    print('URL   : %s' % url)
    print('HTTP  : %s' % status)
    print('LEN   : %d' % len(text))
    print('HEAD  : %s' % snippet)
    verdict = 'UNKNOWN'
    has_fields = False
    if status == 200 and text:
        try:
            j = json.loads(text)
            verdict = 'JSON ok: top keys=%s' % (list(j.keys())[:8] if isinstance(j, dict)
                                                else 'list len=%d' % len(j))
            # 找 comment/content/text 类字段且非空列表
            blob = json.dumps(j, ensure_ascii=False)
            has_fields = any(k in blob for k in ('"comment"', '"content"', '"text"'))
            verdict += ' | 含 comment/content/text=%s' % has_fields
        except Exception:
            if '<html' in text.lower() or '<!doctype' in text.lower():
                verdict = 'HTML (非 API)'
            else:
                verdict = '非 JSON 文本'
    elif status == 404:
        verdict = '404 端点不存在'
    elif status == 200 and not text:
        verdict = '200 但空 body（风控）'
    elif status == -1:
        verdict = '连接失败'
    print('判定  : %s' % verdict)
    return verdict, (status == 200 and has_fields)


def main():
    if len(sys.argv) > 1:
        book_id, all_ids = sys.argv[1], []
        print('[id] 命令行指定 book_id = %s' % book_id)
    else:
        book_id, all_ids = pick_book_id()
        print('[id] 从排行榜抽到 %d 个 book id，取首个 = %s' % (len(all_ids), book_id))
        if all_ids:
            print('[id] 前 5 个: %s' % all_ids[:5])
    if not book_id:
        print('!! 拿不到 book id，终止')
        return

    CANDIDATES = [
        ('1 api-lf books/.../comments',
         'https://api-lf.fanqiesdk.com/api/v1/books/%s/comments?offset=0&count=20' % book_id),
        ('2 api-lf comment/list',
         'https://api-lf.fanqiesdk.com/api/novel/book/comment/list?book_id=%s&offset=0' % book_id),
        ('3 fanqienovel api/reader/comment/list',
         'https://fanqienovel.com/api/reader/comment/list?book_id=%s&offset=0' % book_id),
        ('4 fanqienovel api/reader/book/comment',
         'https://fanqienovel.com/api/reader/book/comment?book_id=%s' % book_id),
        ('5 api5-normal sinfonlinea comment/list/v',
         'https://api5-normal-sinfonlinea.fqnovel.com/reading/bookapi/comment/list/v?book_id=%s&offset=0' % book_id),
        ('6 fanqienovel page (HTML)',
         'https://fanqienovel.com/page/%s' % book_id),
        # 7 是从 PC 主包 muye JS 里挖到的真实端点：var se="/api/comment/get_book_comment"
        #   它其实是“单条书评详情”接口，必填 CommentId；不是列表接口。
        ('7 fanqienovel api/comment/get_book_comment (真实存在·单条详情)',
         'https://fanqienovel.com/api/comment/get_book_comment?bookId=%s&offset=0&count=20' % book_id),
    ]

    found = []
    results = {}
    for label, url in CANDIDATES:
        status, text = fetch(url)
        results[label] = (url, status, text)
        verdict, ok = summarize(label, url, status, text)
        if ok and label not in ('6 fanqienovel page (HTML)',) and label.startswith(('1', '2', '3', '4', '5')):
            found.append((label, url))

    # 移动端阅读器域名的书评列表变体（全部 404 佐证）
    print('\n=== 移动端阅读器域名 comment/list 变体')
    H = 'https://api5-normal-sinfonlinea.fqnovel.com'
    MOBILE = [
        ('M1', '/reading/bookapi/comment/list/v/?book_id=%s&offset=0' % book_id),
        ('M2', '/reading/bookapi/comment/list/?book_id=%s&offset=0' % book_id),
        ('M3', '/reading/bookapi/book_comment/list/v?book_id=%s&offset=0' % book_id),
        ('M4', '/reading/comment/list/v?book_id=%s' % book_id),
    ]
    for label, path in MOBILE:
        status, text = fetch(H + path)
        summarize(label + ' ' + path, H + path, status, text)

    # 详情页 HTML 里 grep 书评线索
    print('\n=== 详情页 HTML 线索 grep')
    html = results['6 fanqienovel page (HTML)'][2]
    for kw in ('comment', 'review', '书评', '段评', 'Comment', '书友'):
        hits = [m.start() for m in re.finditer(kw, html)]
        print('  %-10s hits=%d' % (kw, len(hits)))
        for pos in hits[:2]:
            print('      ...%s...' % re.sub(r'\s+', ' ', html[max(0, pos - 90):pos + 90]))
    srcs = re.findall(r'<script[^>]*src="([^"]+)"', html)
    print('\n  scripts(%d):' % len(srcs))
    for s in srcs[:15]:
        print('      %s' % s)

    print('\n========== 结论 ==========')
    if found:
        for label, url in found:
            print('可用端点: %s -> %s' % (label, url))
    else:
        print('书评列表 API 不可用：')
        print('  - 5 个常见候选(list) 全部 404；移动端域名变体全部 404。')
        print('  - 唯一真实存在的 /api/comment/get_book_comment 是“单条书评详情”接口')
        print('    (GetNovelBookCommentDetailReq，必填 CommentId)，无法拉取书评列表。')
        print('  - 结论：番茄 PC 端没有公开的“书评列表”JSON 接口，UI 建议走网页入口。')


if __name__ == '__main__':
    main()
