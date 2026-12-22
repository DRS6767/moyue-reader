"""在真实书页上逐条验证 FictionDown 写的 XPath 选择器。

用 lxml 的 xpath（与 htmlquery 同一套语法），回答「它写的选择器现在还命中吗」。
"""
import re

import net_get as N
from lxml import etree

CASES = [
    (
        'b520.cc',
        'http://www.b520.cc/130_130510/',
        {
            '书名': '//*[@id="info"]/h1',
            '简介': '//*[@id="intro"]/p',
            '作者': '//*[@id="info"]/p[1]',
            '目录': '//*[@id="list"]/dl/dd/a',
            '封面': '//*[@id="fmimg"]/img',
        },
    ),
    (
        'qb5.la',
        'https://www.qb5.la/book_10908/',
        {
            '书名': '//*[@id="info"]/h1',
            '简介': '//*[@id="intro"]',
            '作者': '//*[@id="info"]/h1/small/a',
            '目录': '//div[@class="zjbox"]/dl[@class="zjlist"]/dd/a',
            '封面': '//*[@id="picbox"]/div/img',
        },
    ),
]

for name, url, sels in CASES:
    print('=' * 20, name, url)
    try:
        h = N.get(url, timeout=15, limit=400000)
    except Exception as e:
        print('  ERR', type(e).__name__, str(e)[:50])
        continue
    print('  bytes', len(h))
    try:
        doc = etree.HTML(h)
    except Exception as e:
        print('  parse ERR', e)
        continue
    for label, xp in sels.items():
        try:
            r = doc.xpath(xp)
        except Exception as e:
            print(f'  {label:6s} XPath ERR {e}')
            continue
        texts = []
        for x in r[:3]:
            t = x if isinstance(x, str) else ''.join(x.itertext())
            t = re.sub(r'\s+', ' ', t).strip()
            if t:
                texts.append(t[:36])
        print(f'  {label:6s} {len(r):4d} | {texts}')