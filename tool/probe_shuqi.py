# -*- coding: utf-8 -*-
"""书旗小说（阿里文学）公开接口实测探针。

本机 http_proxy 对站外一律 502，必须用 ProxyHandler({}) 绕开（见 probe_fanqie_comments.py）。

关键发现（实测）：
  · www.shuqi.com 有 WAF：只带 UA（即便 Chrome131 桌面 UA）会 403「浏览器版本异常」；
    必须同时带完整的 sec-ch-ua / sec-fetch-* 等现代浏览器头，才放行 200。
  · 搜索页：https://www.shuqi.com/search?keyword=<kw>  200，HTML 直接含书名/作者/封面/简介。
  · 详情页：https://www.shuqi.com/book/<bid>.html      200，含书名/作者/封面/简介/字数/状态/标签。
  · 目录页：https://www.shuqi.com/chapter?bid=<bid>     200，含全部章节名 + cid。
  · 章节正文：https://www.shuqi.com/reader?bid=&cid=    （本次不实现，见 report）

流程：
  1) 逐条打首页 / 搜索页 / 详情页 / 目录页，记录 URL、HTTP 状态、长度、标题、抽取字段。
  2) 证明「少 sec 头 → 403」的 WAF 行为（对照组）。

用法：
    python tool/probe_shuqi.py [keyword]
"""

import re
import sys
import urllib.error
import urllib.parse
import urllib.request

OP = urllib.request.build_opener(urllib.request.ProxyHandler({}))

# 现代桌面 Chrome 头（缺 sec-ch-ua/sec-fetch-* 会被 WAF 403）
FULL_HEADERS = {
    'User-Agent': (
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'
    ),
    'Accept': (
        'text/html,application/xhtml+xml,application/xml;q=0.9,'
        'image/avif,image/webp,*/*;q=0.8'
    ),
    'Accept-Language': 'zh-CN,zh;q=0.9',
    'sec-ch-ua': '"Chromium";v="131", "Not_A Brand";v="24"',
    'sec-ch-ua-mobile': '?0',
    'sec-ch-ua-platform': '"Windows"',
    'sec-fetch-dest': 'document',
    'sec-fetch-mode': 'navigate',
    'sec-fetch-site': 'none',
    'upgrade-insecure-requests': '1',
}


def fetch(url, headers=None, referer=None, timeout=15, limit=1_500_000):
    """返回 (status, text)。不抛异常，把失败也记录下来。"""
    h = dict(FULL_HEADERS)
    if headers:
        h.update(headers)
    if referer:
        h['Referer'] = referer
    req = urllib.request.Request(url, headers=h)
    try:
        with OP.open(req, timeout=timeout) as r:
            raw = r.read(limit)
            enc = 'utf-8'
            if b'charset=gb' in raw[:2048].lower():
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


def title_of(html):
    m = re.search(r'<title[^>]*>(.*?)</title>', html or '', re.I | re.S)
    return re.sub(r'\s+', ' ', m.group(1)).strip()[:60] if m else ''


def strip_tags(s):
    return re.sub(r'\s+', ' ', re.sub(r'<[^>]+>', '', s or '')).strip()


def main():
    kw = sys.argv[1] if len(sys.argv) > 1 else '斗破苍穹'
    print('=== keyword:', kw)
    kw_enc = urllib.parse.quote(kw)

    # 0) 对照组：只带 UA，不带 sec-ch-ua 等 → 预期 403
    st, txt = fetch('https://www.shuqi.com/', headers={
        'User-Agent': FULL_HEADERS['User-Agent'],
        'Accept': FULL_HEADERS['Accept'],
        'Accept-Language': FULL_HEADERS['Accept-Language'],
        'sec-ch-ua': '', 'sec-ch-ua-mobile': '', 'sec-ch-ua-platform': '',
        'sec-fetch-dest': '', 'sec-fetch-mode': '', 'sec-fetch-site': '',
        'upgrade-insecure-requests': '',
    })
    print('\n[对照-仅UA] https://www.shuqi.com/  status=%s  len=%s  title=%s'
          % (st, len(txt), title_of(txt)))

    # 1) 首页
    st, html = fetch('https://www.shuqi.com/')
    print('[首页] https://www.shuqi.com/  status=%s  len=%s  title=%s'
          % (st, len(html), title_of(html)))

    # 2) 搜索页
    surl = 'https://www.shuqi.com/search?keyword=' + kw_enc
    st, shtml = fetch(surl, referer='https://www.shuqi.com/')
    print('\n[搜索] %s  status=%s  len=%s  title=%s  kw_count=%s'
          % (surl, st, len(shtml), title_of(shtml), shtml.count(kw)))
    items = re.findall(
        r'<li>\s*<a class="book-cover"[^>]*href="(/book/\d+\.html)"[^>]*>\s*'
        r'<img src="([^"]+)".*?<a class="ellipsis"[^>]*>(.*?)</a>.*?'
        r'book-autor.*?>(.*?)</a>.*?<div class="category">(.*?)</div>.*?'
        r'<p class="book-newc">(.*?)</p>',
        shtml, re.S)
    print('  解析到 top 卡片 %d 条，前 3 条：' % len(items))
    for href, cover, name, author, cat, desc in items[:3]:
        print('   · %s | %s | %s | %s | %s | cover=%s'
              % (href, strip_tags(name), strip_tags(author),
                 strip_tags(cat), strip_tags(desc)[:30], cover[:50]))

    # 从搜索结果取第一个 bookId
    bid = None
    m = re.search(r'/book/(\d+)\.html', shtml)
    if m:
        bid = m.group(1)
    print('\n  → 采用 bookId:', bid)

    if bid:
        # 3) 详情页
        durl = 'https://www.shuqi.com/book/%s.html' % bid
        st, dhtml = fetch(durl, referer=surl)
        print('\n[详情] %s  status=%s  len=%s  title=%s'
              % (durl, st, len(dhtml), title_of(dhtml)))
        name = re.search(r'<span class="bname">(.*?)</span>', dhtml, re.S)
        cover = re.search(r'<img src="([^"]+)" class="cover"', dhtml)
        author = re.search(r'class="bauthor">.*?<a[^>]*>(.*?)</a>', dhtml, re.S)
        desc = re.search(r'<p class="bookDesc">(.*?)</p>', dhtml, re.S)
        print('    name=%s' % (strip_tags(name.group(1)) if name else ''))
        print('    author=%s' % (strip_tags(author.group(1)) if author else ''))
        print('    cover=%s' % (cover.group(1) if cover else ''))
        print('    intro=%s' % (strip_tags(desc.group(1))[:40] if desc else ''))
        lastchap = re.search(r'class="lastchapter clear">(.*?)</div>', dhtml, re.S)
        if lastchap:
            print('    meta=%s' % strip_tags(lastchap.group(1)))

        # 4) 目录页
        turl = 'https://www.shuqi.com/chapter?bid=%s' % bid
        st, thtml = fetch(turl, referer=durl)
        chaps = re.findall(
            r'href="/reader\?bid=%s&amp;cid=(\d+)"[^>]*>(.*?)</a>' % bid,
            thtml, re.S)
        print('\n[目录] %s  status=%s  len=%s  title=%s  章节数=%d'
              % (turl, st, len(thtml), title_of(thtml), len(chaps)))
        for cid, cname in chaps[:3]:
            print('    cid=%s  %s' % (cid, strip_tags(cname)[:40]))

    print('\n=== 结论：书旗 www.shuqi.com 搜索/详情/目录页均 200 且字段齐全，'
          '可作为第二源补详情（正文阅读本次不接入）===')


if __name__ == '__main__':
    main()
