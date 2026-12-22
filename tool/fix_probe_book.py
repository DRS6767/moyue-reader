# -*- coding: utf-8 -*-
"""抓每个源的书页，存 dump，并打印目录容器候选。"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from net_get import get  # noqa
import lxml.html as LH

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'fixdump')

BOOKS = {
    'www.16kbook.net': ('http://www.16kbook.net/0/107/', 'http://www.16kbook.net/'),
    'm.shuhuanghuang.com': ('http://m.shuhuanghuang.org/book/213632.html', 'http://m.shuhuanghuang.com/'),
    'm.zhongtianwen.cn': ('https://m.zhongtianwen.cn/XiuMingZhiHuan48115512/', 'https://m.zhongtianwen.cn/'),
    'wap.ddsk.la': ('http://wap.ddsk.la/30_30635/all.html', 'http://wap.ddsk.la/'),
    'm.xiaxs.la': ('http://m.xiaxs.la/soft/2/2023/20230310187234.html', 'http://m.xiaxs.la/'),
    'www.xqiushu.com': ('http://www.xqiushu.com/t/8079/', 'http://www.xqiushu.com/'),
    'www.xuankuge.com': ('http://www.xuankuge.com/files/article/html/164/164568/', 'http://www.xuankuge.com/'),
    'www.xuanhuange.net': ('http://www.xuanhuange.net/files/article/html/164/164568/', 'http://www.xuanhuange.net/'),
    'www.xxsy.net': ('https://www.xxsy.net/book/19944656301643404', 'https://www.xxsy.net/'),
}


def probe(host, url, ref):
    try:
        h = get(url, referer=ref, timeout=20)
    except Exception as e:
        print('==', host, 'FAIL', type(e).__name__, str(e)[:100])
        return
    p = os.path.join(OUT, host + '_book.html')
    open(p, 'w', encoding='utf-8').write(h)
    r = LH.fromstring(h)
    print('==', host, 'len', len(h), 'final_url_hint', url)
    for sel in ['#list', '#chapterlist', '#readerlist', '.chapter-list', 'ul.chapter', '.block-list', '.book_con_list', '.lb_mulu', '#newlist', '#chapterlist p', 'li a']:
        try:
            n = len(r.cssselect(sel))
            if n:
                print('   ', repr(sel), n)
        except Exception:
            pass
    # first chapter-ish links
    a = r.cssselect('a')
    got = 0
    for x in a:
        hr = x.get('href') or ''
        tx = x.text_content().strip()
        if any(k in tx for k in ('第', '章', '节', '开始', '阅读')) and hr and not hr.startswith('javascript'):
            print('    A', tx[:20], '->', hr[:60])
            got += 1
            if got >= 4:
                break


if __name__ == '__main__':
    for host, (u, ref) in BOOKS.items():
        probe(host, u, ref)