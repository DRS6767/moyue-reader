"""从 FictionDown 的 Go 适配器源码里抽出 XPath，转成 Legado 书源 JSON。

为什么这样做而不是手抄：它的 8 个适配器里一共 30 多条 XPath，手抄会抄错、
也没法批量重跑。这里直接从源码文本里正则抽 `Type1BookInfo(...)` 的四元组、
`Type1Chapter(...)` 的正文表达式、以及各个 `Site()` 里的 `Match` 正则，
翻译成 CSS，拼成一条完整书源。

抽不出来（`regexp` 手写搜索、函数式 Search）的站点如实标 `searchUrl` 为空，
不猜。
"""
import json
import re
import sys

import net_get as N
import xpath2css

RAW = 'https://cdn.jsdelivr.net/gh/ma6254/FictionDown@master/'

# 站点目录 → 站点元信息（从各 main.go 的 Name / HomePage 手抄，值很稳定）
SITES = {
    'cc_b520': ('笔趣阁(b520)', 'http://www.b520.cc'),
    'co_shumil': ('书迷楼', 'http://www.shumil.co'),
    'la_qb5': ('全本小说网', 'https://www.qb5.la'),
    'org_wanben': ('完本神站', 'https://www.wanben.org'),
    'com_mijiashe': ('38看书', 'https://www.mijiashe.com'),
    'com_ddyueshu': ('顶点小说', 'https://www.ddyueshu.com'),
    'net_81new': ('新八一中文网', 'https://www.81new.net'),
    'com_qidian': ('起点中文网', 'https://www.qidian.com'),
}

# Type1BookInfo 的调用形态：四个参数（书名/封面/作者/目录）
TYPE1_INFO = re.compile(
    r'Type1BookInfo\s*\(\s*'
    r'`([^`]*)`\s*,\s*'
    r'`([^`]*)`\s*,\s*'
    r'`([^`]*)`\s*,\s*'
    r'`([^`]*)`',
    re.S,
)
TYPE1_CHAP = re.compile(r'Type1Chapter\s*\(\s*`([^`]*)`', re.S)

# 搜索入口：从源码里的 `url.Parse("...")` + `value.Add("k","v")` 还原。
# 为什么必须单独推导：FictionDown 的搜索是**代码拼 URL**（不是声明式规则），
# 它没有 `searchUrl` 这个字段，不还原就只能扒目录页、搜不了书。
SEARCH_BASE = re.compile(
    r'url\.Parse\(\s*"(https?://[^"]+)"\s*\)',
    re.S,
)
SEARCH_ADD = re.compile(r'value\.Add\(\s*"([^"]+)"\s*,\s*([^)]+)\)', re.S)

# 关键词该填进哪个参数名；按站点手工指定（从源码里读出来的）
SEARCH_KEY_PARAM = {
    'cc_b520': 'searchkey',
    'la_qb5': 'searchkey',
    'net_81new': 'searchkey',
}

# 手写 BookInfo 里能认的几组（站点: 字段: XPath 原文），只在 Type1 抽不到时兜底
MANUAL = {
    'cc_b520': {
        'name': '//*[@id="info"]/h1',
        'author': '//*[@id="info"]/p[1]',
        'intro': '//*[@id="intro"]/p',
        'chapterList': '//*[@id="list"]/dl/dd/a',
        'coverUrl': '//*[@id="fmimg"]/img',
        'content': '//div[@id="content"]/p',
    },
    'net_81new': {
        'name': '//div[@class="introduce"]/h1',
        'intro': '//*[@class="jj"]',
        'author': '//*[@class="bq"]/span[2]/a',
        'chapterList': '//*[@class="ml_list"]/ul/li/a',
        'coverUrl': '//*[@class="pic"]/img',
        'content': '//*[@id="articlecontent"]/text()',
    },
    'com_qidian': {
        'name': '//div[@class="book-info "]/h1/em',
        'author': '//a[@class="writer"]',
        'intro': '//div[@class="book-intro"]/p',
        'chapterList': '//div[@class="volume"]/ul/li/a',
        'coverUrl': '//div[@class="book-img"]/a/img',
        'content': '//div[contains(@class,"j_readContent")]/p',
    },
}


def conv(xp, tag):
    """翻译一条 XPath；翻了返回 CSS，翻不了返回空串并打一行提示。"""
    if not xp:
        return ''
    css, notes = xpath2css.xpath_to_css(xp)
    if not css:
        print(f'    !! {tag}: 翻不了 {xp} ({notes})')
        return ''
    return css


def derive_search(key, src):
    """从源码还原搜索入口。还原不了返回空串（不猜）。"""
    param = SEARCH_KEY_PARAM.get(key, '')
    if not param:
        return ''
    m = SEARCH_BASE.search(src)
    if not m:
        return ''
    base = m.group(1)
    # 只保留固定的 `value.Add` 键（跳过 searchkey 本身）
    fixed = []
    for k, v in SEARCH_ADD.findall(src):
        if k == param:
            continue
        v = v.strip()
        if v.startswith(('utils.', '"')):
            # 值里有函数调用或字面量，拿不到稳定值，跳过
            continue
        fixed.append(f'{k}={v}')
    tail = '&'.join(fixed)
    sep = '&' if '?' in base else '?'
    url = f'{base}{sep}{tail}&{param}={{key}}' if tail else f'{base}?{param}={{key}}'
    return url


def build(key):
    name, home = SITES[key]
    print(f'== {key} {name} {home}')
    try:
        src = N.get(RAW + 'sites/' + key + '/main.go', timeout=25, limit=400000)
    except Exception as e:
        print('   源码抓取失败', type(e).__name__)
        return None

    fields = {}
    m = TYPE1_INFO.search(src)
    if m:
        fields['name'] = conv(m.group(1), 'name')
        fields['coverUrl'] = conv(m.group(2), 'coverUrl')
        fields['author'] = conv(m.group(3), 'author')
        fields['chapterList'] = conv(m.group(4), 'chapterList')
    mc = TYPE1_CHAP.search(src)
    if mc:
        fields['content'] = conv(mc.group(1), 'content')

    for k, v in MANUAL.get(key, {}).items():
        if not fields.get(k):
            fields[k] = conv(v, k)
            if fields.get(k):
                print(f'    (手写兜底) {k}')

    out = {
        'bookSourceName': name + ' · Go适配器移植',
        'bookSourceUrl': home,
        'bookSourceGroup': 'Go 适配器移植',
        'bookSourceComment': (
            '由 tool/fd_port.py 从 ma6254/FictionDown 的 sites/'
            f'{key}/main.go 的 XPath 机械翻译成 CSS。'
            '搜索入口由源码里的 url.Parse + value.Add 还原。'
        ),
        'searchUrl': derive_search(key, src),
        'ruleSearch': {
            'bookList': '',
            'name': fields.get('name', ''),
            'author': fields.get('author', ''),
            'bookUrl': 'href',
            'coverUrl': fields.get('coverUrl', '') + '@src'
            if fields.get('coverUrl')
            else '',
            'intro': fields.get('intro', ''),
        },
        'ruleToc': {
            'chapterList': fields.get('chapterList', ''),
            'chapterName': 'text',
            'chapterUrl': 'href',
        },
        'ruleContent': {'content': fields.get('content', '')},
    }
    for k in ('name', 'author', 'chapterList', 'content'):
        print(f'    {k:12s} {fields.get(k, "") or "(空)"}')
    print(f'    searchUrl    {out["searchUrl"] or "(空)"}')
    return out


def main():
    out = []
    for key in SITES:
        r = build(key)
        if r:
            out.append(r)
        print()
    with open('fd_sources.json', 'w', encoding='utf-8') as f:
        json.dump(out, f, ensure_ascii=False, indent=1)
    print('写出 fd_sources.json：', len(out), '条')


if __name__ == '__main__':
    sys.exit(main())