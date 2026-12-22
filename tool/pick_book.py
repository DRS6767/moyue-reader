# -*- coding: utf-8 -*-
"""挑试金石：同一批付费书在几个站上谁收录得多，用它当验收集更硬。"""
import re
import urllib.parse

import net_get as N

SITES = [
    ('txtshuku', 'http://www.txtshuku.info/search.php?searchkey=%s'),
    ('qiushu', 'http://www.qiushu.info/modules/article/search.php?searchkey=%s'),
    ('xguaguaxs', 'http://www.xguaguaxs.com/?s=%s'),
    ('biqugere', 'http://www.biqugere.net/modules/article/search.php?searchkey=%s'),
    ('bequ6', 'http://www.bequ6.info/search.php?searchkey=%s'),
]
BOOKS = ['宿命之环', '赤心巡天', '深空彼岸', '万古神帝', '诡秘之主',
         '大奉打更人', '道诡异仙', '光阴之外']


def main():
    for name, tpl in SITES:
        row = []
        for b in BOOKS:
            try:
                h = N.get(tpl % urllib.parse.quote(b))
            except Exception:
                row.append('E' + b)
                continue
            hit = re.sub(r'\s+', '', b) in re.sub(r'\s+', '', h)
            row.append(('Y' if hit else '.') + b)
        print('%-11s %s' % (name, ' '.join(row)), flush=True)


if __name__ == '__main__':
    main()