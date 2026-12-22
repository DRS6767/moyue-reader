#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 Legado 书源 / 异次元图源 转成本 App 的 assets/sources.json 格式。

用法:
    python tool/legado_import.py <小说书源.json> <漫画图源(解码后).json> <输出.json>

输入说明:
  - 小说书源：标准 Legado 导出（bookSourceType 0=小说 / 1=听书 / 2=漫画 / 3=影视 / 4=音乐）
  - 漫画图源：异次元格式（扁平 ruleSearchUrl / ruleSearchList / ruleBookContent ...）

转换策略:
  1. 字段名对齐本 App 的 BookSource.fromJson（见 lib/data/models.dart）
  2. 规则本身**不做语法改写**，交给 lib/data/legado_rule.dart 在运行时解析，
     这样以后改解析器不用重新跑本脚本
  3. 依赖 @js / <js> / @XPath / @json / JSONPath 的源保留在库里但标记为不兼容，
     导入后默认关闭，避免用户以为「导入了却搜不到」
  4. 输出 enabled 一律 false，等体检脚本按实测结果回填
"""
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ycy_decrypt import decrypt_rule, is_encrypted  # noqa: E402

# 与 legado_rule.dart 的 unsupported() 保持一致
_UNSUPPORTED_MARKS = ('@js:', '<js>', '@XPath:', '@json:', 'result.match(',
                      'result.replace(', 'java.')

_JS_START = re.compile(r'^(var|let|const|function)\s')


def is_unsupported(rule):
    if not rule or not str(rule).strip():
        return False
    s = str(rule).strip()
    # JSONPath 本引擎没有求值器，但规则常写成 `CSS||$.json` 的或分支，
    # 只要有一边能跑就不算死。这里只在**整条**都是 JSONPath 时判否。
    if s.startswith('$') or s.startswith('/'):
        return True
    if _JS_START.match(s):
        return True
    return any(m in s for m in _UNSUPPORTED_MARKS)


def clean(v):
    """规则字段统一成字符串；去掉首尾空白。

    异次元会用 `""` / `''` 这种「带引号的空串」表示没有值
    （典型是 `ruleChapterUrl: "\"\""`），不处理的话会被当成一条
    选择器规则塞进 toc，运行时取不到东西。
    """
    if v is None:
        return ''
    if isinstance(v, bool):
        return 'true' if v else 'false'
    s = str(v).strip()
    if s in ('""', "''", 'null', 'none'):
        return ''
    return s


def first_line(v):
    """异次元规则常把 @js 追加在第二行，取第一行的 HTML/CSS 部分。"""
    s = clean(v)
    if not s:
        return ''
    for line in s.split('\n'):
        line = line.strip()
        if line and not line.startswith('@js:') and not line.startswith('<js>'):
            return line
    return ''


def normalize_search_url(u):
    """异次元用 searchKey 占位，本 App 用 {{key}}。"""
    s = clean(u)
    if not s:
        return ''
    # `#` 是异次元「没有搜索接口」的占位，拼出来的请求必然失败
    if s.startswith('#'):
        return ''
    # 只替换裸占位符，避免动到 {{...}} 表达式里的同名串
    s = re.sub(r'(?<!\{)\bsearchKey\b(?!\})', '{{key}}', s)
    return s


def truncate(s, n=240):
    s = clean(s).replace('\n', ' ')
    return s if len(s) <= n else s[: n - 1] + '…'


# ---------------------------------------------------------------- 小说书源

_NOVEL_RULE_FIELDS = {
    'ruleSearch': [
        'bookList', 'name', 'bookUrl', 'author', 'coverUrl', 'intro',
        'kind', 'lastChapter', 'updateTime', 'status', 'wordCount',
    ],
    'ruleBookInfo': [
        'name', 'author', 'coverUrl', 'intro', 'kind', 'lastChapter',
        'updateTime', 'status', 'wordCount',
    ],
    'ruleToc': ['chapterList', 'chapterName', 'chapterUrl', 'isDesc'],
    'ruleContent': ['content'],
}


def convert_novel(x):
    """标准 Legado 源 → 本 App 格式。返回 (src, 不兼容原因列表)。"""
    reasons = []
    out = {
        'bookSourceName': clean(x.get('bookSourceName')),
        'bookSourceUrl': clean(x.get('bookSourceUrl')).rstrip('/'),
        'bookSourceGroup': '小说·导入',
        'bookSourceType': 0,
        'enabled': False,
        'searchUrl': clean(x.get('searchUrl')),
        'cleanTxt': '',
        'cleanTag': '',
    }
    if not out['bookSourceUrl'].startswith('http'):
        return None, ['bookSourceUrl 不合法']

    for target, fields in _NOVEL_RULE_FIELDS.items():
        src_rule = x.get(target) or {}
        if not isinstance(src_rule, dict):
            continue
        mapped = {}
        for f in fields:
            v = clean(src_rule.get(f))
            if not v:
                continue
            if is_unsupported(v):
                reasons.append(f'{target}.{f}=脚本规则')
                continue
            mapped[f] = v
        if mapped:
            out[target] = mapped

    if not out['searchUrl']:
        return None, ['没有搜索地址']
    if is_unsupported(out['searchUrl']):
        return None, ['搜索地址依赖脚本']
    # 搜索地址里除 key/page/baseUrl/host 以外的 {{...}} 是 JS 表达式
    for expr in re.findall(r'\{\{([^{}]+)\}\}', out['searchUrl']):
        if expr.strip() not in ('key', 'page', 'baseUrl', 'host', 'searchKey'):
            reasons.append('搜索地址含 JS 表达式')
            break

    search = out.get('ruleSearch') or {}
    # 搜索三要素缺一不可；书名/链接是脚本规则时用普通选择器兜底，
    # 否则这个源在 App 里永远搜不出东西，等于死源。
    if not search.get('bookList'):
        return None, ['缺搜索列表规则']
    if not search.get('name'):
        search['name'] = 'a@text'
        reasons.append('书名规则缺失已兜底')
    if not search.get('bookUrl'):
        search['bookUrl'] = 'a@href'
        reasons.append('书籍链接缺失已兜底')
    out['ruleSearch'] = search

    if not (out.get('ruleToc') or {}).get('chapterList'):
        return None, ['缺目录规则']
    if not (out.get('ruleContent') or {}).get('content'):
        return None, ['缺正文规则']

    return out, reasons


# ---------------------------------------------------------------- 漫画图源

_MANGA_SEARCH_FIELDS = {
    'ruleSearchList': 'bookList',
    'ruleSearchName': 'name',
    'ruleSearchAuthor': 'author',
    'ruleSearchCoverUrl': 'coverUrl',
    'ruleSearchNoteUrl': 'bookUrl',
    'ruleSearchLastChapter': 'lastChapter',
    'ruleSearchKind': 'kind',
}

_MANGA_INFO_FIELDS = {
    'ruleBookName': 'name',
    'ruleBookAuthor': 'author',
    'ruleCoverUrl': 'coverUrl',
    'ruleIntroduce': 'intro',
    'ruleBookKind': 'kind',
    'ruleBookLastChapter': 'lastChapter',
}


def convert_manga(x, cache=None):
    """异次元图源 → 本 App 格式（comic）。返回 (src, 不兼容原因列表)。"""
    reasons = []
    out = {
        'bookSourceName': clean(x.get('bookSourceName')),
        'bookSourceUrl': clean(x.get('bookSourceUrl')).rstrip('/'),
        'bookSourceGroup': '漫画·导入',
        'bookSourceType': 1,
        'mediaType': 'comic',
        'enabled': False,
        'searchUrl': normalize_search_url(x.get('ruleSearchUrl')),
        'cleanTxt': '',
        'cleanTag': '',
    }
    base = out['bookSourceUrl']
    if not base.startswith('http'):
        return None, ['bookSourceUrl 不合法']
    # 解密用的 URL 必须与图源 JSON 里**完全一致**（含末尾斜杠），
    # 密钥是由它派生出来的，去掉斜杠会解不开。
    crypt_base = clean(x.get('bookSourceUrl'))

    def field(src_key):
        """取一个规则字段，必要时先解密。

        注意顺序：**先解密、再取第一行**。密文本身可能被折成多行
        （base64 每 76 字符换行），先调 first_line 会把密文截断，
        表现成「解密失败」。
        """
        raw = clean(x.get(src_key))
        if not raw:
            return None
        if is_encrypted(raw):
            plain, err = decrypt_rule(raw, crypt_base, cache)
            if err:
                reasons.append(f'{src_key}=解密失败（{err}）')
                return None
            raw = plain
        # 明文里第二行往后的 @js / <js> 本引擎执行不了，取第一行即可
        line = first_line(raw)
        if line in ('""', "''"):
            return None
        return line or None

    search = {}
    for src_key, dst_key in _MANGA_SEARCH_FIELDS.items():
        rule = field(src_key)
        if not rule:
            continue
        if is_unsupported(rule):
            reasons.append(f'{src_key}=脚本规则')
            continue
        search[dst_key] = rule
    if search:
        out['ruleSearch'] = search

    info = {}
    for src_key, dst_key in _MANGA_INFO_FIELDS.items():
        rule = field(src_key)
        if not rule or is_unsupported(rule):
            continue
        info[dst_key] = rule
    if info:
        out['ruleBookInfo'] = info

    toc = {}
    chapter_list = field('ruleChapterList')
    if chapter_list and not is_unsupported(chapter_list):
        toc['chapterList'] = chapter_list
    chapter_name = field('ruleChapterName')
    if chapter_name and not is_unsupported(chapter_name):
        toc['chapterName'] = chapter_name
    # 章节链接：优先 ruleChapterUrl，异次元多数留空（列表项自身带 href）
    chapter_url = field('ruleChapterUrl')
    if chapter_url and not is_unsupported(chapter_url):
        toc['chapterUrl'] = chapter_url
    else:
        content_url = field('ruleContentUrl')
        # ruleContentUrl 有时是「从详情页取 id」而不是链接，只有在像属性规则时采用
        if content_url and not is_unsupported(content_url) and not re.fullmatch(
            r'[a-zA-Z_][\w]*', content_url
        ):
            toc['chapterUrl'] = content_url
    if toc:
        out['ruleToc'] = toc

    content = field('ruleBookContent')
    if content and not is_unsupported(content):
        out['ruleContent'] = {'content': content}

    if not out['searchUrl']:
        return None, ['没有搜索地址']

    # 解密之后仍然缺关键规则 = 规则本身是脚本或 JSONPath，跑不了，直接丢。
    if not (out.get('ruleToc') or {}).get('chapterList'):
        return None, reasons + ['缺目录规则']
    if not (out.get('ruleContent') or {}).get('content'):
        return None, reasons + ['缺图片规则']

    # 漫画源的搜索三要素同样缺一不可。异次元的 ruleSearchNoteUrl 经常写成
    # JS 拼链接，救不回来就只能当「无搜索的图源」，在 App 里没有入口。
    search = out.get('ruleSearch') or {}
    if not search.get('bookList'):
        return None, reasons + ['缺搜索列表规则（图源可能只支持发现页）']
    if not search.get('name'):
        search['name'] = 'a@text'
        reasons.append('书名规则缺失已兜底')
    if not search.get('bookUrl'):
        search['bookUrl'] = 'a@href'
        reasons.append('详情链接缺失已兜底')
    out['ruleSearch'] = search

    return out, reasons


# ---------------------------------------------------------------- 主流程

def main():
    if len(sys.argv) < 4:
        print(__doc__)
        return 1
    novel_path, manga_path, out_path = sys.argv[1:4]

    with open(novel_path, encoding='utf-8') as f:
        novels = json.load(f)
    with open(manga_path, encoding='utf-8') as f:
        mangas = json.load(f)

    result = []
    stats = {
        'novel_total': 0, 'novel_ok': 0, 'novel_bad': 0,
        'manga_total': 0, 'manga_ok': 0, 'manga_bad': 0,
        'unsupported': 0,
    }
    bad_reasons = {}
    # (bookSourceUrl, 算法) → 派生出的 AES key，同一站点多条规则共用
    decrypt_cache = {}

    def add(src, reasons, kind):
        if reasons:
            note = '[兜底] ' + '；'.join(sorted(set(reasons)))
            src['bookSourceComment'] = note
        else:
            src['bookSourceComment'] = '可直连（规则为 CSS/属性，无需脚本）'
        result.append(src)

    for x in novels:
        t = x.get('bookSourceType')
        if t != 0:
            continue  # 听书/漫画/影视/音乐源规则结构不同，不混进来
        stats['novel_total'] += 1
        src, reasons = convert_novel(x)
        if src is None:
            stats['novel_bad'] += 1
            bad_reasons['小说: ' + (reasons[0] if reasons else '未知')] = \
                bad_reasons.get('小说: ' + (reasons[0] if reasons else '未知'), 0) + 1
            continue
        stats['novel_ok'] += 1
        add(src, reasons, 'novel')

    for x in mangas:
        stats['manga_total'] += 1
        src, reasons = convert_manga(x, decrypt_cache)
        if src is None:
            stats['manga_bad'] += 1
            k = '漫画: ' + (reasons[0] if reasons else '未知')
            bad_reasons[k] = bad_reasons.get(k, 0) + 1
            continue
        stats['manga_ok'] += 1
        add(src, reasons, 'manga')

    # 去重：同一个 bookSourceUrl 只留第一条
    seen = {}
    deduped = []
    for s in result:
        key = s['bookSourceUrl']
        if key in seen:
            continue
        seen[key] = True
        deduped.append(s)

    # 控制体积：注释截断、去掉空对象
    for s in deduped:
        s['bookSourceComment'] = truncate(s.get('bookSourceComment', ''))
        for k in ('ruleSearch', 'ruleBookInfo', 'ruleToc', 'ruleContent'):
            if k in s and not s[k]:
                del s[k]

    with open(out_path, 'w', encoding='utf-8') as f:
        json.dump(deduped, f, ensure_ascii=False, separators=(',', ':'))

    print(f'小说源: 读入 {stats["novel_total"]}，可用 {stats["novel_ok"]}，'
          f'丢弃 {stats["novel_bad"]}')
    print(f'漫画源: 读入 {stats["manga_total"]}，可用 {stats["manga_ok"]}，'
          f'丢弃 {stats["manga_bad"]}')
    print(f'去重后输出 {len(deduped)} 条（其中含脚本规则 '
          f'{stats["unsupported"]} 条，已标注不可用）')
    print(f'分类丢弃原因: {json.dumps(bad_reasons, ensure_ascii=False, indent=1)}')
    print(f'已写出 {out_path}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
