# -*- coding: utf-8 -*-
"""反推书页的真实目录容器。

上一版（autosrc4.pick_toc）有两个缺陷：
  1. 只认 TOC_SELECTORS 里写死的那十几个选择器，站点换个 class 就全落空，
     最后写出去的还是模板默认的 `#list dd a`；
  2. 命中就 break，导致统计到的是「第一个分卷」而不是整本目录。

这里改成从 HTML 本身反推：逐标签走一遍，记下每个章节链接的祖先链，
再取覆盖章节最多的那个带 id/class 的容器。
"""
import re
import sys
import urllib.parse

CHAP = re.compile(
    r'第\s*[0-9零一二三四五六七八九十百千]+\s*[章回节話话]'
    r'|[序楔]子|序章|楔子|前言|后记|番外|尾声|終章|终章'
    r'|^\s*\d{1,5}\s*[\.,、]?\s*$'
)
VOID = {'br', 'img', 'input', 'meta', 'link', 'hr', 'area', 'base',
        'col', 'embed', 'param', 'source', 'track', 'wbr'}


def sig(attrs):
    idm = re.search(r'\bid\s*=\s*["\']([^"\']+)["\']', attrs)
    if idm:
        return '#%s' % idm.group(1)
    clm = re.search(r'\bclass\s*=\s*["\']([^"\']+)["\']', attrs)
    if clm:
        for c in clm.group(1).split():
            # w_770 / w_640 这类是宽度类，几乎每层都有，没有区分度
            if re.match(r'^(w_|col-|row-|clear|mt\d|mb\d|pd\d)', c):
                continue
            return '.%s' % c
    return ''


def scan(html):
    """返回每个 <a> 的 (位置, href, 文本, 祖先切面)。"""
    tag = re.compile(r'<(/)?([a-zA-Z][\w:-]*)((?:[^>"\']|"[^"]*"|\'[^\']*\')*)>', re.S)
    stack, out, a_open = [], [], None
    for m in tag.finditer(html):
        closing, name, attrs = m.group(1), m.group(2).lower(), m.group(3)
        if name in VOID:
            continue
        if closing:
            for i in range(len(stack) - 1, -1, -1):
                if stack[i][0] == name:
                    del stack[i:]
                    break
            if name == 'a' and a_open is not None:
                pos, href, anc = a_open
                text = re.sub(r'<[^>]+>', '', html[pos:m.start()])
                text = text.replace('&nbsp;', ' ').strip()
                out.append((pos, href, text, anc))
                a_open = None
            continue
        if name == 'a':
            href = re.search(r'\bhref\s*=\s*["\']([^"\']*)["\']', attrs)
            a_open = (m.end(), href.group(1) if href else '', list(stack))
        stack.append((name, sig(attrs)))
    return out


def pick(html):
    links = scan(html)
    chaps = [x for x in links if x[1] and CHAP.search(x[2])]
    if len(chaps) < 10:
        return None, len(links), len(chaps), []
    score = {}
    for _, _, _, anc in chaps:
        for depth, (_, s) in enumerate(reversed(anc)):
            if not s:
                continue
            k = (s, depth)
            score[k] = score.get(k, 0) + 1
    # 覆盖章节最多者优先；同样覆盖时取离链接更近的（depth 更小）
    ranked = sorted(score.items(), key=lambda kv: (-kv[1], kv[0][1]))
    return ranked[0][0][0] if ranked else None, len(links), len(chaps), ranked[:5]


def main():
    for url in sys.argv[1:]:
        try:
            import net_get
            h = net_get.get(url)
            sel, nl, nc, top = pick(h)
            print('==', url)
            print('   链接 %d 章节样 %d → 容器 %s' % (nl, nc, sel))
            for (s, d), n in top:
                print('      %-28s depth=%d 命中 %d' % (s, d, n))
        except Exception as e:
            print('==', url, 'ERR', repr(e)[:100])


if __name__ == '__main__':
    main()
