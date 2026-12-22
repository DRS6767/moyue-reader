"""找青帝文学（原 qb5.la）真实的搜索入口。

它不是杰奇系默认的 /modules/article/search.php 了吗，需要实测几个常见形态。
"""
import net_get as N
from urllib.parse import quote

BASE = 'https://www.qingdixs.com'
Q = '诡秘'
Q8 = quote(Q)
QGBK = quote(Q.encode('gbk'))

CANDIDATES = [
    f'{BASE}/modules/article/search.php?searchtype=all&searchkey={QGBK}&sbt=%CB%D1%CB%F7',
    f'{BASE}/modules/article/search.php?searchkey={Q8}',
    f'{BASE}/search.php?keyword={Q8}',
    f'{BASE}/search/?keyword={Q8}',
    f'{BASE}/s/{Q8}',
    f'{BASE}/search/{Q8}/',
    f'{BASE}/?s={Q8}',
]

for u in CANDIDATES:
    try:
        h = N.get(u, timeout=12, limit=400000)
        hit = Q in h
        print(f'{len(h):7d} {"HIT " if hit else "    "} {u}')
    except Exception as e:
        print(f'   ERR {type(e).__name__:18s} {u}')