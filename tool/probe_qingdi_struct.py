"""青帝文学（qb5.la 改名后的 qingdixs.com）页面结构摸底。

已确认：POST /search.html  body `s=<key>`  → 结果页含 `<a href="/books/<id>/" class="list">`
现在要摸：
  1) 结果页里书名/作者/书页地址怎么取
  2) 书页 /books/<id>/ 的简介、封面、状态、字数
  3) 目录页在哪（/books/<id>/ 本身带目录？还是 /books/<id>/index.html）
  4) 正文页地址形态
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

BASE = 'https://www.qingdixs.com'


def post(url, data):
    body = urllib.parse.urlencode(data).encode()
    req = urllib.request.Request(
        url, data=body,
        headers={'User-Agent': UA,
                 'Content-Type': 'application/x-www-form-urlencoded',
                 'Referer': BASE + '/'})
    with opener.open(req, timeout=25) as r:
        return r.read().decode('utf-8', 'replace'), r.geturl()


def get(url):
    req = urllib.request.Request(url, headers={'User-Agent': UA,
                                              'Referer': BASE + '/'})
    with opener.open(req, timeout=25) as r:
        return r.read().decode('utf-8', 'replace'), r.geturl()


print('==== 1) 搜索结果页结构 ====')
html, final = post(BASE + '/search.html', {'s': '斗破苍穹'})
print('落地', final, '| 长度', len(html))

# 结果条目：<a href="/books/43218/" title="斗破苍穹之无上之境" class="list">
ITEM = re.compile(
    r'<a[^>]*href="(/books/(?P<id>\d+)/)"[^>]*title="(?P<name>[^"]*)"[^>]*>',
    re.I)
items = []
for m in ITEM.finditer(html):
    items.append((m.group('id'), m.group('name')))
print('结果条数', len(items), '前5:', items[:5])

# 结果条目整块（看有没有作者/最新章节）
at = html.find('class="list"')
print('\n首条周边 900 字符：')
print(re.sub(r'\n{2,}', '\n', html[max(0, at - 200):at + 900]))

if not items:
    raise SystemExit('没有结果，后面不用探了')

bid = items[0][0]
print('\n\n==== 2) 书页 /books/%s/ ====' % bid)
page, pf = get('%s/books/%s/' % (BASE, bid))
print('落地', pf, '| 长度', len(page))
open('D:/NovelApp/tool/_qd_book.html', 'w', encoding='utf-8').write(page)
print('已存 tool/_qd_book.html')

# 书名
for pat, tag in [
    (r'<h1[^>]*>(.*?)</h1>', 'h1'),
    (r'<meta property="og:novel:book_name" content="([^"]*)"', 'og:book_name'),
    (r'<meta property="og:novel:author" content="([^"]*)"', 'og:author'),
    (r'<meta property="og:novel:status" content="([^"]*)"', 'og:status'),
    (r'<meta property="og:novel:update_time" content="([^"]*)"', 'og:update_time'),
    (r'<meta property="og:novel:latest_chapter_name" content="([^"]*)"', 'og:latest_chapter'),
    (r'<meta property="og:image" content="([^"]*)"', 'og:image'),
    (r'<meta property="og:description" content="([^"]*)"', 'og:desc'),
]:
    m = re.search(pat, page, re.S | re.I)
    print(' %-22s %r' % (tag, (m.group(1).strip()[:120] if m else None)))

print('\n==== 3) 目录入口 ====')
for m in re.finditer(r'href="([^"]*(?:index|list|catalog|mulu|chapter)[^"]*)"', page, re.I):
    print('  ', m.group(1)[:90])
print('  ---- 页面里 <dl>/<ul> 里像章节的链接数 ----')
for sel, pat in [
    ('a[href*=chapter]', r'href="([^"]*chapter[^"]*)"'),
    ('/books/N/N.html', r'href="(/books/\d+/\d+\.html)"'),
    ('/books/N/<code>/', r'href="(/books/\d+/[a-zA-Z0-9]+/)"'),
]:
    print('  %-22s %d' % (sel, len(re.findall(pat, page, re.I))))