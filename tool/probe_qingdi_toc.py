"""青帝文学目录页 + 正文页结构。

已确认入口：
  搜索  POST https://www.qingdixs.com/search.html   body `s=<key>`
  书页  GET  https://www.qingdixs.com/books/<id>/
  目录  GET  https://www.qingdixs.com/books/<id>/ml1.html
现在摸：目录里的章节链接形态、正文页的正文容器、有无广告/分页。
"""
import re
import ssl
import urllib.request

UA = ('Mozilla/5.0 (Linux; Android 13; SM-S9080) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/125.0.0.0 Mobile Safari/537.36')
ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
opener = urllib.request.build_opener(
    urllib.request.ProxyHandler({}), urllib.request.HTTPSHandler(context=ctx))
BASE = 'https://www.qingdixs.com'


def get(url):
    req = urllib.request.Request(url, headers={'User-Agent': UA, 'Referer': BASE + '/'})
    with opener.open(req, timeout=30) as r:
        return r.read().decode('utf-8', 'replace'), r.geturl()


bid = '43218'
toc, final = get('%s/books/%s/ml1.html' % (BASE, bid))
print('目录落地', final, '| 长度', len(toc))
open('D:/NovelApp/tool/_qd_toc.html', 'w', encoding='utf-8').write(toc)

# 章节链接形态
pats = [
    (r'href="(/books/\d+/\d+\.html)"', 'N/N.html'),
    (r'href="(/books/\d+/[a-z0-9_]+\.html)"', 'N/code.html'),
    (r'href="([^"]*/chapter[^"]*)"', 'chapter'),
]
for p, tag in pats:
    ms = re.findall(p, toc, re.I)
    print('  %-16s %d  例: %s' % (tag, len(ms), ms[:3]))

# 分卷结构：<dl> / <dt>卷名 / <dd>章节
print('\n  <dt> 卷名数:', len(re.findall(r'<dt[^>]*>(.*?)</dt>', toc, re.S)))
for m in list(re.finditer(r'<dt[^>]*>(.*?)</dt>', toc, re.S))[:5]:
    print('   卷:', re.sub(r'<[^>]+>', '', m.group(1)).strip()[:40])

# 目录链接分页（ml2.html / index_2.html）
for m in re.finditer(r'href="([^"]*(?:ml\d+|index_\d+)[^"]*)"', toc, re.I):
    print('  目录分页:', m.group(1)[:80])

# 章节首条
m = re.search(r'<a[^>]*href="(/books/\d+/\d+\.html)"[^>]*>(.*?)</a>', toc, re.S)
if m:
    print('\n首章:', m.group(1), '|', re.sub(r'<[^>]+>', '', m.group(2)).strip()[:40])

# ---- 正文 ----
if m:
    ch, cf = get(BASE + m.group(1))
    print('\n正文落地', cf, '| 长度', len(ch))
    open('D:/NovelApp/tool/_qd_chap.html', 'w', encoding='utf-8').write(ch)
    for pat, tag in [
        (r'<div[^>]*id="content"[^>]*>', 'div#content'),
        (r'<div[^>]*class="[^"]*content[^"]*"[^>]*>', 'div.*content*'),
        (r'<div[^>]*id="booktxt"[^>]*>', 'div#booktxt'),
        (r'<article[^>]*>', 'article'),
    ]:
        print('  %-18s %d' % (tag, len(re.findall(pat, ch, re.I))))
    # 抽 #content 里的段落数
    cm = re.search(r'<div[^>]*id="content"[^>]*>(.*?)</div>', ch, re.S | re.I)
    if cm:
        body = cm.group(1)
        print('  #content 内 <p> 数:', len(re.findall(r'<p[^>]*>', body)))
        print('  #content 纯文本长度:', len(re.sub(r'<[^>]+>', '', body).strip()))
        print('  前 200 字:', re.sub(r'\s+', ' ', re.sub(r'<[^>]+>', '', body))[:200])