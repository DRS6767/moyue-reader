# -*- coding: utf-8 -*-
"""第一步：对每个空正文源跑一次搜索，存搜索结果 HTML。"""
import json
import os
import re
import sys
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from net_get import get  # noqa

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'fixdump')
os.makedirs(OUT, exist_ok=True)
KEY = '宿命之环'

GETS = {
    'www.16kbook.net': 'http://www.16kbook.net/search.php?q={k}&p=1',
    'www.xxsy.net': 'https://www.xxsy.net/search/{k}',
    'm.shuhuanghuang.com': 'http://m.shuhuanghuang.com/search/?keywords={k}',
    'm.zhongtianwen.cn': 'https://m.zhongtianwen.cn/xiaoshuosousuo/jieguo.html?searchkey={k}',
    'wap.ddsk.la': 'http://wap.ddsk.la/s.php?keyword={k}&t=1',
    'm.xiaxs.la': 'http://m.xiaxs.la/search.php?keyword={k}',
    'www.xqiushu.com': 'http://www.xqiushu.com/search.php?searchkey={k}&submit=',
    'www.xuankuge.com': 'http://www.xuankuge.com/modules/article/search.php?s=7673184438602983814&s={k}&searchtype=articlename',
    'www.xuanhuange.net': 'http://www.xuanhuange.net/modules/article/search.php?s=7673184438602983814&s={k}&searchtype=articlename',
}

POSTS = {
    'www.360tingshu.cc': ('https://www.360tingshu.cc/search.html', 's={k}', 'https://www.360tingshu.cc/'),
    'm.ibbxs.com': ('https://m.ibbxs.com/s.php', 'type=articlename&s={k}', 'https://m.ibbxs.com/'),
    'm.xyuzhaiwu3.com': ('https://m.xyuzhaiwu3.com/s.php', 'type=articlename&s={k}', 'https://m.xyuzhaiwu3.com/'),
    'm.u9mm.com': ('https://m.u9mm.com/s.php', 'type=articlename&s={k}', 'https://m.u9mm.com/'),
    'm.xyuzhaiwu5.com': ('https://m.xyuzhaiwu5.com/s.php', 'type=articlename&s={k}', 'https://m.xyuzhaiwu5.com/'),
}


def links(html):
    out = []
    for m in re.finditer(r'<a[^>]+href=["\']([^"\']+)["\'][^>]*>(.*?)</a>', html, re.S | re.I):
        t = re.sub(r'<[^>]+>', '', m.group(2)).strip()
        if KEY in t or '宿命' in t:
            out.append((m.group(1), t[:60]))
    return out[:8]


def run():
    for host, tpl in GETS.items():
        url = tpl.replace('{k}', urllib.parse.quote(KEY))
        try:
            html = get(url, timeout=18, referer='https://' + host + '/')
            p = os.path.join(OUT, host + '_search.html')
            open(p, 'w', encoding='utf-8').write(html)
            print('==', host, 'GET ok', len(html), '->', links(html)[:3])
        except Exception as e:
            print('==', host, 'GET FAIL', type(e).__name__, str(e)[:120])
    for host, (url, body_tpl, ref) in POSTS.items():
        body = body_tpl.replace('{k}', urllib.parse.quote(KEY)).encode()
        try:
            html = get(url, data=body, timeout=18, referer=ref)
            p = os.path.join(OUT, host + '_search.html')
            open(p, 'w', encoding='utf-8').write(html)
            print('==', host, 'POST ok', len(html), '->', links(html)[:3])
        except Exception as e:
            print('==', host, 'POST FAIL', type(e).__name__, str(e)[:120])


if __name__ == '__main__':
    run()