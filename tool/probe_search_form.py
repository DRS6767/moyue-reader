"""找站点首页上真正的搜索表单 action / 参数名。

为什么不能只看 searchUrl：杰奇系（jieqi）的搜索入口常常是
`/modules/article/search.php?searchkey=`，但有的站改成了
`/s.php?q=`、`/search/?keyword=`，或者干脆把表单做成 GET 到 `index.php`。
把首页的 <form> 抠出来，比猜参数名可靠。
"""
import re
import ssl
import sys
import urllib.request
from urllib.parse import urljoin

HOSTS = [
    'http://www.b520.cc',
    'http://www.shumil.co',
    'https://www.qb5.la',
    'https://www.qingdixs.com',
]

UA = ('Mozilla/5.0 (Linux; Android 13; SM-S9080) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/125.0.0.0 Mobile Safari/537.36')

ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
# 本机有代理时会挂 Tunnel failed，这里显式直连
opener = urllib.request.build_opener(
    urllib.request.ProxyHandler({}),
    urllib.request.HTTPSHandler(context=ctx),
)

FORM = re.compile(r'<form[^>]*>', re.I)
INPUT = re.compile(r'<input[^>]*>', re.I)


def attrs(tag):
    # 注意正则里有三个捕获组（名字、引号、值），别当成两个解包
    return {
        k.lower(): v
        for k, _q, v in re.findall(r'([\w:-]+)\s*=\s*(["\'])(.*?)\2', tag, re.S)
    }


def probe(base):
    print('=' * 60)
    print(base)
    try:
        req = urllib.request.Request(base + '/', headers={'User-Agent': UA})
        with opener.open(req, timeout=15) as r:
            html = r.read().decode('utf-8', 'replace')
            final = r.geturl()
    except Exception as e:
        print('  拉首页失败:', type(e).__name__, e)
        return
    print('  落地:', final, '| 长度', len(html))

    forms = FORM.findall(html)
    if not forms:
        print('  首页没有 <form> —— 搜索是 JS 拼的或者根本没有')
        # 退一步：找搜索字样的链接
        for m in re.finditer(r'<a[^>]*href="([^"]*(?:search|so\.php|s\.php)[^"]*)"', html, re.I):
            print('  搜索链接:', m.group(1)[:100])
        return

    for f in forms:
        a = attrs(f)
        if 'search' not in (a.get('action', '') + str(a.get('id', '')) + str(a.get('class', ''))).lower() \
           and not re.search(r'搜', f):
            continue
        print('  form action=', a.get('action'), 'method=', a.get('method'), 'id=', a.get('id'))
        # 抓这个 form 内部的 input（粗略：form 起点往后 800 字符）
        at = html.find(f)
        chunk = html[at:at + 800]
        for i in INPUT.findall(chunk):
            ia = attrs(i)
            print('    input name=%r type=%r value=%r' % (
                ia.get('name'), ia.get('type'), ia.get('value')))
        if a.get('action'):
            print('    -> 绝对地址:', urljoin(final, a.get('action')))


for h in HOSTS:
    probe(h)