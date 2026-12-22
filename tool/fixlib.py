# -*- coding: utf-8 -*-
"""Legado 规则子集的 Python 复刻，用来在本地验证「改了规则之后正文对不对」。

只覆盖本项目实际用到的语法：
  class.xxx / id.xxx / tag.ppp / dd.1 / p!1:-2 / 裸 CSS
  @html @text @textNodes @p@html ...
  ##regex 净化
"""
import re
import lxml.html as LH

BLOCK = re.compile(r'</(p|div|h[1-6]|li|section|article|tr|br)\s*>', re.I)
BR = re.compile(r'<br\s*/?>', re.I)


def to_css(tok):
    """把一个 Legado 选择器 token 转成 (css, index_or_slice)."""
    t = tok.strip()
    if not t:
        return None, None
    m = re.match(r'^class\.([\w\- ]+?)(?:\.(-?\d+))?$', t)
    if m:
        return '.' + m.group(1).strip().replace(' ', '.'), (int(m.group(2)) if m.group(2) else None)
    m = re.match(r'^id\.([\w\-]+)$', t)
    if m:
        return '#' + m.group(1), None
    m = re.match(r'^tag\.([\w]+)(?:\.(-?\d+))?$', t)
    if m:
        return m.group(1), (int(m.group(2)) if m.group(2) else None)
    m = re.match(r'^([a-zA-Z][\w\-]*?)!(-?\d+)(?::(-?\d+))?$', t)
    if m:
        a = int(m.group(2))
        b = m.group(3)
        return m.group(1), (a, int(b)) if b is not None else a
    m = re.match(r'^([a-zA-Z][\w\-]*?)(?:\.(-?\d+))?$', t)
    if m:
        return m.group(1), (int(m.group(2)) if m.group(2) else None)
    return t, None


def _apply_index(nodes, idx):
    if idx is None:
        return nodes
    if isinstance(idx, tuple):
        a, b = idx
        return nodes[a:b]
    i = idx if idx >= 0 else len(nodes) + idx
    return [nodes[i]] if 0 <= i < len(nodes) else []


def select(ctx, tok):
    css, idx = to_css(tok)
    if not css:
        return []
    try:
        nodes = ctx.cssselect(css)
    except Exception:
        return []
    return _apply_index(nodes, idx)


def eval_rule(root, rule):
    """返回 (kind, payload)。kind in {'text','html','nodes'}"""
    segs = rule.split('##')
    body = segs[0]
    nodes = [root]
    kind = 'text'
    for part in body.split('@'):
        p = part.strip()
        if p in ('html',):
            kind = 'html'
        elif p in ('text', 'textNodes'):
            kind = 'text'
        elif p == '':
            continue
        else:
            nxt = []
            for n in nodes:
                nxt.extend(select(n, p))
            nodes = nxt
            kind = 'text'
    if kind == 'html':
        raw = '\n'.join(n if isinstance(n, str) else LH.tostring(n, encoding='unicode') for n in nodes)
    else:
        raw = '\n'.join(''.join(n.itertext()) if not isinstance(n, str) else n for n in nodes)
    # ## 净化（成对 pattern##repl）
    for i in range(1, len(segs), 2):
        pat = segs[i]
        rep = segs[i + 1] if i + 1 < len(segs) else ''
        if not pat:
            continue
        try:
            raw = re.sub(pat, rep, raw, flags=re.M)
        except re.error:
            pass
    return kind, raw


def to_paras(raw):
    s = BR.sub('\n', raw)
    s = BLOCK.sub('\n', s)
    s = re.sub(r'<[^>]+>', '', s)
    s = s.replace('\u00a0', ' ').replace('\u3000', '  ')
    out = []
    for line in s.split('\n'):
        line = re.sub(r'[ \t]+', ' ', line).strip()
        if line:
            out.append(line)
    return out


PLACEHOLDERS = ('本章内容为空', '正在手打中', '请稍后再试', '努力存稿', '最新网址', '随机推荐',
                '手机阅读', '天才一秒记住', '本章未完', '加入书签', '最新网址：')


def judge(paras):
    """等价 judgeArticle：段落数/字数/占位词。"""
    text = '\n'.join(paras)
    n = len(text)
    issues = []
    hits = [w for w in PLACEHOLDERS if w in text]
    if len(paras) < 3:
        issues.append('段落数 %d < 3' % len(paras))
    if n < 500:
        issues.append('字数 %d < 500' % n)
    if hits:
        issues.append('占位/广告词: ' + ','.join(hits[:3]))
    score = 100
    if len(paras) < 3:
        score -= 30
    if n < 500:
        score -= 40
    score -= len(hits) * 8
    punc = len(re.findall(r'[，。！？；：“”‘’]', text))
    density = punc * 100.0 / max(n, 1)
    if density < 3:
        score -= 20
        issues.append('标点密度 %.1f 偏低' % density)
    return max(0, min(100, score)), issues, n, len(paras)