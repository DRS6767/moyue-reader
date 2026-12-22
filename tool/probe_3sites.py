"""验证 FictionDown 三个存活站的选择器在真页面上还能不能用。

只回答「它代码里写的 XPath 现在还命中吗」，不做移植。
"""
import re

import net_get as N

CASES = [
    (
        'qb5.la',
        'https://www.qb5.la/modules/article/search.php?searchtype=all&searchkey=%B9%EE%C3%D8&sbt=%CB%D1%CB%F7',
        'https://www.qb5.la/',
    ),
    (
        'b520.cc',
        'http://www.b520.cc/modules/article/search.php?searchkey=%B9%EE%C3%D8',
        'http://www.b520.cc/',
    ),
    ('shumil.co', None, 'http://www.shumil.co/'),
]


def has(html, pattern):
    return bool(re.search(pattern, html, re.S))


for name, search_url, home in CASES:
    print('=' * 20, name)
    try:
        h = N.get(home, timeout=15, limit=400000)
        print('home', len(h))
        # 首页里找一条书页链接
        links = re.findall(r'href=["\']([^"\']*(?:book_|/\d+_\d+)[^"\']*)["\']', h)
        print('booklinks', len(links), links[:3])
    except Exception as e:
        print('home ERR', type(e).__name__)
        continue

    if search_url:
        try:
            s = N.get(search_url, timeout=15, limit=400000)
            print('search', len(s))
        except Exception as e:
            print('search ERR', type(e).__name__, str(e)[:40])