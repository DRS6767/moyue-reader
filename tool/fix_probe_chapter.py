# -*- coding: utf-8 -*-
"""抓每源的第一章正文，dump，并分析 candidate 容器。"""
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from net_get import get  # noqa
import lxml.html as LH
import fixlib

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'fixdump')

# host -> (book_url, ref, 章节列表选择器取第一个章节)
CFG = {
    'www.16kbook.net': ('http://www.16kbook.net/0/107/', 'http://www.16kbook.net/', '.row li a'),
    'm.shuhuanghuang.com': ('http://m.shuhuanghuang.org/book/213632.html', 'http://m.shuhuanghuang.com/', '.block-list ul li a'),
    'm.zhongtianwen.cn': ('https://m.zhongtianwen.cn/XiuMingZhiHuan48115512/', 'https://m.zhongtianwen.cn/', '#chapterlist p a'),
    'wap.ddsk.la': ('http://wap.ddsk.la/30_30635/all.html', 'http://wap.ddsk.la/', '#chapterlist p a'),
    'm.xiaxs.la': ('http://m.xiaxs.la/soft/2/2023/20230310187234.html', 'http://m.xiaxs.la/', 'ul.chapter li a'),
    'www.xqiushu.com': ('http://www.xqiushu.com/t/8079/', 'http://www.xqiushu.com/', '.book_con_list ul li a'),
    'www.xuankuge.com': ('http://www.xuankuge.com/files/article/html/164/164568/', 'http://www.xuankuge.com/', '#readerlist li a'),
    'www.xuanhuange.net': ('http://www.xuanhuange.net/files/article/html/164/164568/', 'http://www.xuanhuange.net/', '#readerlist li a'),
    'www.xxsy.net': ('https://www.xxsy.net/book/19944656301643404', 'https://www.xxsy.net/', None),
}


def base_of(u):
    m = re.match(r'(https?://[^/]+)', u)
    return m.group(1) if m else u


def run():
    for host, (book, ref, sel) in CFG.items():
        html = open(os.path.join(OUT, host + '_book.html'), encoding='utf-8').read()
        r = LH.fromstring(html)
        first = None
        if sel:
            nodes = r.cssselect(sel)
            # 第一个看起来像章节的（不是 开始阅读/最新章节）
            for a in nodes:
                tx = a.text_content().strip()
                hr = a.get('href') or ''
                if hr and not hr.startswith('javascript') and ('章' in tx or '节' in tx):
                    first = (tx, hr)
                    break
            if first is None and nodes:
                first = (nodes[0].text_content().strip(), nodes[0].get('href'))
        else:
            # xxsy: 开始阅读
            for a in r.cssselect('a'):
                if '开始阅读' in a.text_content():
                    first = ('开始阅读', a.get('href'))
                    break
        if not first:
            print('==', host, 'NO FIRST CHAPTER FOUND'); continue
        churl = first[1]
        if churl.startswith('/'):
            churl = base_of(book) + churl
        try:
            ch = get(churl, referer=book, timeout=20)
        except Exception as e:
            print('==', host, 'CH FAIL', type(e).__name__, str(e)[:100], churl); continue
        open(os.path.join(OUT, host + '.html'), 'w', encoding='utf-8').write(ch)
        cr = LH.fromstring(ch)
        # candidate 容器
        cands = []
        for sel2 in ['#content', '#chaptercontent', '#nr1', '#nr', '.content', '.font_max', '#txt',
                     '#booktxt', '.read-content', '#article', '.article-content', '.showtxt', '#booktext',
                     '.text', '#chapter_content', '.chapter-content', 'article', '.neirong']:
            try:
                ns = cr.cssselect(sel2)
            except Exception:
                ns = []
            for n in ns:
                txt = re.sub(r'<[^>]+>', '', n.text_content())
                if len(txt.strip()) > 100:
                    cands.append((sel2, len(txt.strip()), n.tag))
        print('==', host, 'chapter=', first[0][:24], 'url=', churl[:70], 'len=', len(ch), 'cands=', cands[:8])


if __name__ == '__main__':
    run()