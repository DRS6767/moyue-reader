# -*- coding: utf-8 -*-
"""用 bs4 复刻 App 的 LegadoRule + parseContent 链路，离线试规则。

App 侧链路（见 lib/data/source_repo.dart loadContent）：
  1. 抓第一页 HTML；
  2. 循环 page_pager.findContentNextPage 拼后半段（最多 8 页），用 '\\n' 连接；
  3. RuleEval.strOfDoc(contentRule) —— 对整页 doc 的 documentElement 求值，
     LegadoRule 按 `@` 分层下钻，最后一段是 html/text 提取，多个节点用 '\\n' 拼；
     然后按 `##正则##替换` 逐段净化；
  4. RuleEngine.parseContent：cleanTag 删元素 → <br>/块级标签换行 → 取 text →
     cleanTxt 正则删除 → 空白归一 → 切段。

这里只复刻「选择器 → innerHtml → parseContent」，够用来判容器选得对不对。

用法: python tool/pager_sim.py <host> <rules.json>
"""
import json
import os
import re
import sys

from bs4 import BeautifulSoup

ROOT = os.path.dirname(os.path.abspath(__file__))
DUMP = os.path.join(ROOT, 'fixdump')

BLOCK_TAGS = {
    'p', 'div', 'br', 'li', 'ul', 'ol', 'dl', 'dd', 'dt', 'h1', 'h2', 'h3',
    'h4', 'h5', 'h6', 'tr', 'td', 'th', 'table', 'section', 'article', 'blockquote',
}


# ---------------- LegadoRule 的最小复刻 ----------------
def _split_layers(rule):
    """按 @ 分层，遇到 @js: / @XPath: 就截断。"""
    segs, buf = [], ''
    i = 0
    while i < len(rule):
        if rule[i] == '@':
            rest = rule[i:]
            if rest.startswith(('@js:', '@XPath:', '@json:', '@css:')):
                break
            segs.append(buf)
            buf = ''
            i += 1
            continue
        buf += rule[i]
        i += 1
    segs.append(buf)
    return segs


def _css_of(seg):
    """`class.a b` / `id.x` / `tag.a` / 原样 CSS。"""
    s = seg.strip()
    if not s:
        return ''
    if s.startswith('class.'):
        parts = s[6:].split()
        return ''.join('.' + p for p in parts)
    if s.startswith('id.'):
        return '#' + s[3:].split()[0]
    if s.startswith('tag.'):
        return s[4:].split()[0]
    if s.startswith(('@css:', 'css:')):
        return s.split(':', 1)[1].strip()
    return s


def select(rule, soup, base=None):
    """返回选中的元素列表。最后一个提取器之前的层是选择器。"""
    segs = _split_layers(rule.split('##')[0].strip())
    nodes = [soup]
    for seg in segs:
        s = seg.strip()
        low = s.lower()
        if low in ('html', 'all', 'ownhtml', 'text', 'textnodes', 'owntext'):
            return nodes, low
        if re.fullmatch(r'[a-zA-Z][\w-]*', s) and s.lower() not in (
            'div', 'a', 'p', 'span', 'li', 'ul', 'ol', 'dl', 'dd', 'dt',
            'article', 'section', 'br', 'td', 'tr', 'table', 'img', 'h1', 'h2',
        ):
            return nodes, low  # 属性提取
        sel = _css_of(s)
        if not sel:
            continue
        idx = None
        m = re.search(r'\.(-?\d+)$', sel)
        if m:
            idx = int(m.group(1))
            sel = sel[:m.start()]
        nxt = []
        for n in nodes:
            try:
                nxt.extend(n.select(sel))
            except Exception:
                pass
        if idx is not None:
            i = idx if idx >= 0 else len(nxt) + idx
            nxt = [nxt[i]] if 0 <= i < len(nxt) else []
        nodes = nxt
        if not nodes:
            return [], None
    return nodes, None


def extract(rule, soup):
    nodes, kind = select(rule, soup)
    if kind in ('html', 'all', 'ownhtml'):
        return '\n'.join(n.decode_contents() for n in nodes)
    if kind in ('text', 'textnodes', 'owntext'):
        return ' '.join(re.sub(r'\s+', ' ', n.get_text()).strip() for n in nodes)
    return ''


def apply_clean(text, rule):
    """`sel@html##pat##repl##pat2##repl2` 的净化链。"""
    segs = rule.split('##')
    for i in range(1, len(segs), 2):
        pat = segs[i]
        repl = segs[i + 1] if i + 1 < len(segs) else ''
        if not pat:
            continue
        try:
            text = re.sub(pat, repl, text, flags=re.M)
        except re.error:
            pass
    return text


def parse_content(html, clean_txt='', clean_tag=''):
    soup = BeautifulSoup(html, 'lxml')
    if clean_tag.strip():
        for sel in clean_tag.split(','):
            sel = sel.strip()
            if not sel:
                continue
            try:
                for e in soup.select(sel):
                    e.decompose()
            except Exception:
                pass
    for e in soup.find_all(['br']):
        e.replace_with('\n')
    for e in soup.find_all(BLOCK_TAGS - {'br'}):
        e.append('\n')
    text = soup.get_text()
    if clean_txt.strip():
        try:
            text = re.sub(clean_txt, '', text, flags=re.M | re.S)
        except re.error:
            pass
    text = text.replace('\u00a0', ' ')
    lines = [l.strip() for l in text.split('\n')]
    return [l for l in lines if l]


PLACEHOLDER = [
    '作者大大正努力存稿中', '请关闭浏览器', '天才一秒记住本站地址', '最新网址',
    '一秒记住', '正在手打中', '本章未完', '欢迎收藏',
]


def run(host, rules, pages=1):
    """pages 个 dump 文件依次拼接后跑规则。"""
    parts = []
    for i in range(1, pages + 1):
        f = os.path.join(DUMP, f'{host}_p{i}.html')
        if not os.path.exists(f):
            print(f'  missing {f}')
            break
        parts.append(open(f, encoding='utf-8', errors='ignore').read())
    raw = '\n'.join(parts)
    soup = BeautifulSoup(raw, 'lxml')
    content_rule = rules['content']
    html = extract(content_rule, soup)
    html = apply_clean(html, content_rule)
    lines = parse_content(html, rules.get('cleanTxt', ''), rules.get('cleanTag', ''))
    cn = sum(len(re.findall(r'[\u4e00-\u9fff]', l)) for l in lines)
    bad = [p for p in PLACEHOLDER if any(p in l for l in lines)]
    print(f'  paras={len(lines)} chars={sum(len(l) for l in lines)} cn={cn} placeholder={bad}')
    for l in lines[:3]:
        print('   |', l[:90])
    print('   ...')
    for l in lines[-2:]:
        print('   |', l[-90:])
    return lines


def main():
    host = sys.argv[1]
    rules = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
    pages = int(sys.argv[3]) if len(sys.argv) > 3 else 1
    print(f'== {host} (pages={pages}) rule={rules.get("content")}')
    run(host, rules, pages)


if __name__ == '__main__':
    main()