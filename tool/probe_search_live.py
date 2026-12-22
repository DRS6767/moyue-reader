"""实测这两个站的搜索入口到底能不能搜到书。

shumil.co:  GET  https://m.shumil.co/search/?searchkey=<key>
qingdixs.com: POST https://www.qingdixs.com/search.html  body: s=<key>
"""
import re
import ssl
import urllib.parse
import urllib.request

UA = ('Mozilla/5.0 (Linux; Android 13; SM-S9080) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/125.0.0.0 Mobile Safari/537.36')

ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
opener = urllib.request.build_opener(
    urllib.request.ProxyHandler({}),
    urllib.request.HTTPSHandler(context=ctx),
)

KEY = '斗破苍穹'


def get(url):
    req = urllib.request.Request(url, headers={'User-Agent': UA})
    with opener.open(req, timeout=20) as r:
        return r.read().decode('utf-8', 'replace'), r.geturl()


def post(url, data):
    body = urllib.parse.urlencode(data).encode()
    req = urllib.request.Request(
        url, data=body,
        headers={'User-Agent': UA,
                 'Content-Type': 'application/x-www-form-urlencoded'})
    with opener.open(req, timeout=20) as r:
        return r.read().decode('utf-8', 'replace'), r.geturl()


def show(tag, html, final):
    print('---', tag, '| 落地', final, '| 长度', len(html))
    hit = KEY in html
    print('    出现关键词:', hit)
    # 找书页链接：/book/123/ 或 /novel/xxx
    links = re.findall(r'href="(/(?:book|novel|xiaoshuo)/[^"]{1,60})"', html)
    uniq = []
    for l in links:
        if l not in uniq:
            uniq.append(l)
    print('    书页链接 %d 条，前 6：%s' % (len(uniq), uniq[:6]))
    if hit:
        at = html.find(KEY)
        print('    关键词上下文:', re.sub(r'\s+', ' ', html[max(0, at - 80):at + 80]))


print('======== shumil ========')
for url in [
    'https://m.shumil.co/search/?searchkey=' + urllib.parse.quote(KEY),
    'https://www.shumil.co/search/?searchkey=' + urllib.parse.quote(KEY),
]:
    try:
        h, f = get(url)
        show(url, h, f)
    except Exception as e:
        print('---', url, '失败:', type(e).__name__, e)

print()
print('======== qingdixs ========')
try:
    h, f = post('https://www.qingdixs.com/search.html', {'s': KEY})
    show('POST search.html', h, f)
except Exception as e:
    print('--- POST 失败:', type(e).__name__, e)
    try:
        h, f = get('https://www.qingdixs.com/search.html?s=' + urllib.parse.quote(KEY))
        show('GET search.html', h, f)
    except Exception as e2:
        print('--- GET 也失败:', type(e2).__name__, e2)