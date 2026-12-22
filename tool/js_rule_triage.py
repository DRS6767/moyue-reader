# -*- coding: utf-8 -*-
"""把「规则里带脚本」的书源按可救性分桶。

背景：assets/sources_pack.json 里有一批源因为规则里写了 <js> / @js: / $. 被验收
脚本整条跳过。但其中绝大多数脚本只作用在**辅助字段**（coverUrl / intro /
lastChapter / wordCount / tocUrl ...），真正决定「能不能搜到书、能不能列出目录、
能不能取正文」的 7 个关键字段（bookList / name / bookUrl / chapterList /
chapterName / chapterUrl / content）全是纯 CSS。这类源不该整条丢。

本脚本做三件事：
  1. 逐字段把脚本拆出来，打成 5 个桶：
       pure_put      只有 java.put / java.getString 这类变量搬运     → 删脚本段
       replace_only  只有 result.replace(...) 链                    → 转 ##正则##替换 后缀
       url_concat    只有 baseUrl + 'x' / baseUrl.replace(...)      → 删脚本段
       has_logic     if/for/var/match/JSON.parse/java.ajax ...      → 弃该字段
       jsonpath      含 $.                                           → 弃该字段
     另外脚本体只是一个字符串常量（`@js:'https://...jpg'`）记为 const，
     归到 pure_put 桶（静态可内联）。
  2. 输出 tool/js_triage.json（逐字段：原文、脚本体、改写结果、处置理由）
  3. 输出 tool/salvaged_sources.json（关键字段全部纯 CSS 的源，辅助字段按桶处置）

引擎证据（不要凭感觉改）：
  ##      lib/data/rule_engine.dart:100-113（split('##') + replaceAllMapped）
  ##      lib/data/legado_rule.dart:287-304（同一条链，$1 分组展开在 rule_eval.dart:464）
  相对地址补全  lib/data/rule_engine.dart:214 resolveUrl（source_repo.dart:704/966/1049 在用）

用法：python tool/js_rule_triage.py [--json-only]
"""
import io
import json
import os
import re
import sys

try:
    sys.stdout.reconfigure(encoding='utf-8', errors='replace')
except Exception:
    pass

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PACK = os.path.join(ROOT, 'assets', 'sources_pack.json')
OUT_TRIAGE = os.path.join(ROOT, 'tool', 'js_triage.json')
OUT_SALVAGED = os.path.join(ROOT, 'tool', 'salvaged_sources.json')

RULE_GROUPS = ('ruleSearch', 'ruleBookInfo', 'ruleToc', 'ruleContent')

# 决定源能不能用的字段。这些字段带脚本 = 真救不了。
ESSENTIAL = {
    'ruleSearch.bookList', 'ruleSearch.name', 'ruleSearch.bookUrl',
    'ruleToc.chapterList', 'ruleToc.chapterName', 'ruleToc.chapterUrl',
    'ruleContent.content',
}

JS_TAG = re.compile(r'<js\s*>(.*?)</js\s*>', re.S)
AT_JS = '@js:'


# ---------------------------------------------------------------- 词法小工具

def scan_regex_literal(s, i):
    """从 s[i]=='/' 开始扫一个 JS 正则字面量，返回 (end_index, body, flags) 或 None。"""
    if i >= len(s) or s[i] != '/':
        return None
    j = i + 1
    in_class = False
    while j < len(s):
        c = s[j]
        if c == '\\':
            j += 2
            continue
        if c == '[':
            in_class = True
        elif c == ']':
            in_class = False
        elif c == '/' and not in_class:
            break
        elif c == '\n':
            return None
        j += 1
    if j >= len(s) or s[j] != '/':
        return None
    body = s[i + 1:j]
    j += 1
    f0 = j
    while j < len(s) and s[j].isalpha():
        j += 1
    return j, body, s[f0:j]


def scan_string_literal(s, i):
    """扫 '...' / "..." / `...`（无插值），返回 (end, decoded) 或 None。"""
    if i >= len(s) or s[i] not in '\'"`':
        return None
    q = s[i]
    j = i + 1
    while j < len(s):
        if s[j] == '\\':
            j += 2
            continue
        if s[j] == q:
            return j + 1, unjs_str(s[i:j + 1])
        if s[j] == '\n' and q != '`':
            return None
        j += 1
    return None


_ESC = {'n': '\n', 't': '\t', 'r': '\r', 'b': '\b', 'f': '\f',
        'v': '\v', '0': '\0', '\\': '\\', "'": "'", '"': '"',
        '/': '/', ':': ':', '`': '`', '$': '$'}


def unjs_str(lit):
    """JS 字符串字面量 → python str（去掉引号、解转义）。"""
    out = []
    i = 1
    n = len(lit) - 1
    while i < n:
        c = lit[i]
        if c != '\\':
            out.append(c)
            i += 1
            continue
        i += 1
        if i >= n:
            break
        e = lit[i]
        if e in _ESC:
            out.append(_ESC[e])
            i += 1
        elif e == 'u' and i + 4 < n:
            try:
                out.append(chr(int(lit[i + 1:i + 5], 16)))
                i += 5
            except ValueError:
                out.append(e)
                i += 1
        elif e == 'x' and i + 2 < n:
            try:
                out.append(chr(int(lit[i + 1:i + 3], 16)))
                i += 3
            except ValueError:
                out.append(e)
                i += 1
        else:
            out.append(e)   # JS 里 \X 对未知 X 就是 X
            i += 1
    return ''.join(out)


def skip_ws(s, i):
    while i < len(s) and s[i] in ' \t\r\n':
        i += 1
    return i


def strip_js_literals(s):
    """把字符串/正则字面量换成占位符，便于找控制流关键字。"""
    out = []
    i = 0
    while i < len(s):
        c = s[i]
        if c in '\'"`':
            r = scan_string_literal(s, i)
            if r:
                out.append('"S"')
                i = r[0]
                continue
        if c == '/':
            # 只在「像是正则起始」的位置尝试；失败就当除号
            r = scan_regex_literal(s, i)
            if r:
                out.append('/R/')
                i = r[0]
                continue
        out.append(c)
        i += 1
    return ''.join(out)


# ---------------------------------------------------------------- 结构解析

def parse_replace_chain(body):
    """result.replace(...) 链 → [(pattern, repl, is_global)]；不匹配返回 None。"""
    i = skip_ws(body, 0)
    # 容忍 String(result)
    m = re.match(r'String\s*\(\s*result\s*\)', body[i:])
    if m:
        i = skip_ws(body, i + m.end())
    elif body[i:i + 6] == 'result':
        i = skip_ws(body, i + 6)
    else:
        return None
    pairs = []
    while True:
        i = skip_ws(body, i)
        if i >= len(body):
            return pairs or None
        if body[i] != '.':
            return None
        i = skip_ws(body, i + 1)
        fn = None
        for name in ('replaceAll', 'replace'):
            if body.startswith(name, i):
                fn = name
                i = skip_ws(body, i + len(name))
                break
        if fn is None:
            return None
        if i >= len(body) or body[i] != '(':
            return None
        i = skip_ws(body, i + 1)
        if i < len(body) and body[i] == '/':
            r = scan_regex_literal(body, i)
            if not r:
                return None
            i, pat, flags = r
            is_regex = True
        elif i < len(body) and body[i] in '\'"`':
            r = scan_string_literal(body, i)
            if not r:
                return None
            i, pat = r
            flags = ''
            is_regex = False
        else:
            return None
        i = skip_ws(body, i)
        repl = ''
        if i < len(body) and body[i] == ',':
            i = skip_ws(body, i + 1)
            if i < len(body) and body[i] in '\'"`':
                r = scan_string_literal(body, i)
                if not r:
                    return None
                i, repl = r
            else:
                return None
            i = skip_ws(body, i)
        if i >= len(body) or body[i] != ')':
            return None
        i += 1
        if not is_regex:
            # 字符串做 pattern → 当字面量正则，转义
            pat = re.escape(pat)
        pairs.append((pat, repl, 'g' in flags if is_regex else True))
    return None


def parse_url_concat(body):
    """baseUrl + 'x' / baseUrl.replace(...) / baseUrl.concat('x') → 纯常量推导。"""
    b = body.strip()
    if not b.startswith('baseUrl'):
        return None
    rest = b[len('baseUrl'):]
    # 只能有 + 'str' / .replace(re,str) / .concat('str')
    ok = True
    tail = ''
    i = 0
    while i < len(rest):
        c = rest[i]
        if c in ' \t\r\n':
            i += 1
            continue
        if c == '+':
            i = skip_ws(rest, i + 1)
            r = scan_string_literal(rest, i)
            if not r:
                return None
            i = r[0]
            tail += r[1]
            continue
        if rest.startswith('.concat(', i):
            i = skip_ws(rest, i + len('.concat('))
            r = scan_string_literal(rest, i)
            if not r:
                return None
            i = skip_ws(rest, r[0])
            if i >= len(rest) or rest[i] != ')':
                return None
            i += 1
            tail += r[1]
            continue
        if rest.startswith('.replace(', i):
            chain = parse_replace_chain('result' + rest[i:])
            if chain and all(p[0] for p in chain):
                # 只有「字面量 pattern」的替换才能静态推导；值取决于 baseUrl，做不了
                return {'kind': 'url_replace', 'ops': chain}
            return None
        return None
    if not ok:
        return None
    return {'kind': 'url_literal', 'tail': tail}


def parse_const(body):
    """整段就是一个字符串字面量 → 常量。"""
    b = body.strip()
    i = 0
    if b.startswith('(') and b.endswith(')'):
        b = b[1:-1].strip()
    if not b or b[0] not in '\'"`':
        return None
    r = scan_string_literal(b, 0)
    if not r or skip_ws(b, r[0]) != len(b):
        return None
    return r[1]


PUT_CALL = re.compile(
    r'java\s*\.\s*(?:put|getString|getStringList|log)\s*\((?:[^()]|\([^()]*\))*\)\s*;?', re.S)


def parse_pure_put(body):
    """整段只有 java.put / java.getString 这类调用（或不剩东西）。"""
    if 'java.' not in body:
        return None
    left = PUT_CALL.sub('', body)
    left = re.sub(r'[\s;]+', '', left)
    return True if left == '' else None


LOGIC_PAT = re.compile(
    r'(?:\bif\s*\(|\bfor\s*\(|\bwhile\s*\(|\bswitch\s*\(|\bfunction\b|=>|'
    r'JSON\s*\.\s*(?:parse|stringify)|java\s*\.\s*ajax|java\s*\.\s*get\b|'
    r'\.\s*(?:match|split|substring|substr|slice|push|concat|indexOf|includes|'
    r'toString|trim|test|exec|join|map|filter|some)\s*\(|'
    r'\b(?:var|let|const|return|new)\b|=)')


def classify_body(body):
    """单个脚本体 → (bucket, payload, reason)。"""
    b = (body or '').strip()
    if not b:
        return 'pure_put', {'action': 'delete'}, '空脚本，直接删'

    if parse_pure_put(b):
        return 'pure_put', {'action': 'delete'}, '只有 java.put/getString 变量搬运'

    c = parse_const(b)
    if c is not None:
        return 'pure_put', {'action': 'const', 'value': c}, '字符串常量，可内联'

    chain = parse_replace_chain(b)
    if chain is not None:
        return 'replace_only', {'action': 'clean', 'pairs': chain}, '只有 result.replace 链'

    uc = parse_url_concat(b)
    if uc is not None:
        if uc['kind'] == 'url_literal':
            return 'url_concat', {'action': 'delete'}, 'baseUrl 拼常量，交给引擎 resolveUrl'
        return 'url_concat', {'action': 'delete'}, 'baseUrl 做 replace，引擎无法静态推导'

    naked = strip_js_literals(b)
    hits = sorted(set(m.group(1) if m.lastindex else m.group(0)
                      for m in LOGIC_PAT.finditer(naked) if m.lastindex or True)
                  ) if False else None
    found = []
    for m in LOGIC_PAT.finditer(naked):
        found.append(naked[m.start():m.start() + 24].strip())
    if found:
        return 'has_logic', {'action': 'drop'}, '含控制流/取值加工：%s' % ' / '.join(found[:3])
    return 'has_logic', {'action': 'drop'}, '无法静态判定的脚本'


# ---------------------------------------------------------------- 单字段

def split_field(value):
    """把一条规则拆成 [(kind, text)]，kind ∈ {css, js}。"""
    parts = []
    pos = 0
    v = value
    while pos < len(v):
        m = JS_TAG.search(v, pos)
        at = v.find(AT_JS, pos)
        if m and (at < 0 or m.start() <= at):
            if m.start() > pos:
                parts.append(('css', v[pos:m.start()]))
            parts.append(('js', m.group(1)))
            pos = m.end()
            continue
        if at >= 0:
            if at > pos:
                parts.append(('css', v[pos:at]))
            parts.append(('js', v[at + len(AT_JS):]))
            pos = len(v)
            break
        if pos < len(v):
            parts.append(('css', v[pos:]))
        break
    return parts


def classify_field(path, value):
    parts = split_field(value)
    js_bodies = [t for k, t in parts if k == 'js']
    css = ''.join(t for k, t in parts if k == 'css').strip()
    has_jsonpath = bool(re.search(r'\$\.', value))

    detail = {
        'path': path,
        'raw': value,
        'css': css,
        'js': js_bodies,
        'essential': path in ESSENTIAL,
    }

    if has_jsonpath:
        # `{{$.}}` / `$.thumbnail` —— 需要 JSON 响应或页面级拼接，CSS 做不到
        detail.update(bucket='jsonpath', action='drop',
                      reason='含 $. （JSONPath / 页面级拼接），本引擎规则里没有等价写法',
                      rewritten=None)
        return detail

    if not js_bodies:
        detail.update(bucket='none', action='keep', reason='', rewritten=value)
        return detail

    buckets, payloads, reasons = [], [], []
    for b in js_bodies:
        bk, pl, rs = classify_body(b)
        buckets.append(bk)
        payloads.append(pl)
        reasons.append(rs)

    # 任一段是 has_logic / jsonpath 就整字段弃
    if 'has_logic' in buckets:
        idx = buckets.index('has_logic')
        detail.update(bucket='has_logic', action='drop', rewritten=None,
                      reason='脚本含控制流或取值加工：%s' % reasons[idx])
        return detail

    if not css:
        # 整个字段就是脚本，没有可留的 CSS
        detail.update(bucket=buckets[0], action='drop', rewritten=None,
                      reason='字段本身只有脚本，没有 CSS 取值段')
        return detail

    # 全部可静态改写
    done = css
    degraded = False
    notes = []
    for bk, pl in zip(buckets, payloads):
        act = pl['action']
        if act == 'delete':
            notes.append('删脚本段')
        elif act == 'const':
            done = pl['value']
            notes.append('内联常量 %r' % pl['value'])
        elif act == 'clean':
            for pat, repl, is_global in pl['pairs']:
                if '##' in pat or '##' in repl:
                    degraded = True
                    notes.append('净化串含 ##，跳过')
                    continue
                if not is_global:
                    degraded = True
                    notes.append('replace 无 /g，引擎是全量替换')
                if re.search(r'\(\?', pat):
                    degraded = True
                    notes.append('正则含 lookaround，引擎可能不支持')
                done += '##' + pat + '##' + repl
                notes.append('转 ##%s##%s' % (pat, repl))

    detail.update(bucket=('replace_only' if 'replace_only' in buckets else buckets[0]),
                  action='rewrite', rewritten=done, degraded=degraded,
                  reason='；'.join(notes))
    return detail


# ---------------------------------------------------------------- 主流程

SEV = {'jsonpath': 5, 'has_logic': 4, 'url_concat': 3,
       'replace_only': 2, 'pure_put': 1, 'none': 0}
BUCKETS = ['pure_put', 'replace_only', 'url_concat', 'has_logic', 'jsonpath']


def host_of(url):
    m = re.match(r'https?://([^/]+)', url or '')
    return m.group(1) if m else (url or '')


def run():
    with io.open(PACK, encoding='utf-8') as f:
        pack = json.load(f)

    triage = []
    salvaged = []
    stats = {b: 0 for b in BUCKETS}
    salvage_mode = {'rewrite': 0, 'drop_aux': 0, 'no': 0}
    drop_reason = {}

    for src in pack:
        fields = []
        for g in RULE_GROUPS:
            for k, v in (src.get(g) or {}).items():
                if isinstance(v, str):
                    fields.append((g + '.' + k, v))

        touched = [classify_field(p, v) for p, v in fields
                   if ('<js>' in v) or (AT_JS in v) or re.search(r'\$\.', v)]
        if not touched:
            continue

        worst = max(SEV[d['bucket']] for d in touched)
        bucket = [b for b in BUCKETS if SEV[b] == worst][0]
        stats[bucket] += 1

        essential_bad = [d for d in touched if d['essential'] and d['action'] != 'rewrite']
        item = {
            'bookSourceName': src.get('bookSourceName', ''),
            'bookSourceUrl': src.get('bookSourceUrl', ''),
            'host': host_of(src.get('bookSourceUrl', '')),
            'bucket': bucket,
            'fields': touched,
        }

        if essential_bad:
            item['salvage'] = 'no'
            item['why'] = '关键字段 %s 带脚本：%s' % (
                ','.join(d['path'] for d in essential_bad),
                essential_bad[0]['reason'])
            salvage_mode['no'] += 1
            key = essential_bad[0]['reason']
            drop_reason[key] = drop_reason.get(key, 0) + 1
            triage.append(item)
            continue

        mode = 'rewrite' if all(d['action'] == 'rewrite' for d in touched) else 'drop_aux'
        salvage_mode[mode] += 1
        item['salvage'] = mode
        triage.append(item)

        # ---- 产出可救源：只动这几个 rule group，其它键原样保留
        out = json.loads(json.dumps(src, ensure_ascii=False))
        plan = []
        degraded = False
        for d in touched:
            g, k = d['path'].split('.', 1)
            grp = out.get(g) or {}
            if d['action'] == 'rewrite':
                grp[k] = d['rewritten']
                plan.append({'field': d['path'], 'action': 'rewrite',
                             'to': d['rewritten']})
                degraded = degraded or bool(d.get('degraded'))
            elif d['action'] == 'drop' and d['path'] in ESSENTIAL:
                plan.append({'field': d['path'], 'action': 'drop'})
                degraded = True
            else:
                grp.pop(k, None)
                plan.append({'field': d['path'], 'action': 'drop',
                             'reason': d['reason']})
                degraded = True
            if grp:
                out[g] = grp
            else:
                out.pop(g, None)

        out['_salvage'] = {
            'bucket': bucket,
            'mode': mode,
            'degraded': degraded,
            'plan': plan,
        }
        salvaged.append(out)

    with io.open(OUT_TRIAGE, 'w', encoding='utf-8') as f:
        json.dump(triage, f, ensure_ascii=False, indent=1)
    with io.open(OUT_SALVAGED, 'w', encoding='utf-8') as f:
        json.dump(salvaged, f, ensure_ascii=False, indent=1)

    print('含脚本的源：%d / %d' % (len(triage), len(pack)))
    print('---- 5 桶 ----')
    for b in BUCKETS:
        print('  %-13s %4d' % (b, stats[b]))
    print('---- 处置 ----')
    for k in ('rewrite', 'drop_aux', 'no'):
        print('  %-9s %4d' % (k, salvage_mode[k]))
    print('---- 救不了的原因 ----')
    for k, v in sorted(drop_reason.items(), key=lambda x: -x[1]):
        print('  %4d  %s' % (v, k))
    print('可救源写入 %s：%d 条（其中 degraded %d）' % (
        OUT_SALVAGED, len(salvaged),
        sum(1 for s in salvaged if s['_salvage']['degraded'])))
    print('逐字段明细写入 %s' % OUT_TRIAGE)


if __name__ == '__main__':
    run()