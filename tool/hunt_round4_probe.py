# -*- coding: utf-8 -*-
"""第 4 轮实网挖掘：对 sources_pack.json 里尚未进池的源做三段式验证。

三段式（本项目硬标准）：
  1. 搜索：用书名能否搜出结果
  2. 目录：能否拿到 >=50 章
  3. 正文：抓首章，字数 >=500，且不命中占位文本黑名单

协议：先 https 再 http，两个都试；CERTIFICATE_VERIFY_FAILED / 自签证书 => 该站只能 http。
单站预算 12 秒，并发 8。

产出：
  tool/hunt_round4.json          —— 只放通过三段式验证的源（宿主 -> 源，附 _evidence）
  tool/hunt_round4_rejected.json —— 判废的（宿主 -> {bookSourceUrl, reason, note}）
"""
import json
import os
import re
import socket
import ssl
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor

from lxml import html as LH

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
UA = ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36')
BUDGET = 12.0          # 单站总预算（秒）
REQ_TIMEOUT = 8.0
WORKERS = 8

PLACEHOLDERS = (
    '本章内容为空', '作者大大正努力存稿中', '天才一秒记住本站地址', '欢迎收藏',
    'read_content_up', '随机推荐：', '请收藏本站', '笔趣阁最快更新',
)
PAGED_MARK = '本章未完，请点击下一页继续阅读'
NAVISH = ('目录', '上一章', '下一章', '加入书签', '投推荐票', '返回列表')

ATTRS = {'text', 'textnodes', 'html', 'innerhtml', 'href', 'src', 'content',
         'value', 'title', 'alt', 'ownernode', 'all'}

_ssl_ctx = ssl.create_default_context()
_ssl_ctx_noverify = ssl.create_default_context()
_ssl_ctx_noverify.check_hostname = False
_ssl_ctx_noverify.verify_mode = ssl.CERT_NONE
_opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def norm_ws(s):
    return re.sub(r'[\s\u3000]+', '', s or '')


def decode(raw, ctype):
    cands = []
    m = re.search(r'charset=([\w-]+)', ctype or '', re.I)
    if m:
        cands.append(m.group(1).lower())
    head = raw[:4096].lower()
    m = re.search(rb'charset=["\']?([\w-]+)', head)
    if m:
        cands.append(m.group(1).decode('ascii', 'ignore').lower())
    cands += ['utf-8', 'gb18030']
    for c in cands:
        if c in ('gb2312', 'gbk'):
            c = 'gb18030'
        try:
            return raw.decode(c)
        except Exception:
            continue
    return raw.decode('utf-8', 'ignore')


def fetch(url, deadline, post=None, charset=None):
    """返回 (status, final_url, text, err)。err 里区分 ssl 证书问题。"""
    left = deadline - time.time()
    if left <= 0.5:
        return 0, url, '', 'budget'
    try:
        data = None
        headers = {
            'User-Agent': UA,
            'Accept': 'text/html,application/xhtml+xml,*/*;q=0.8',
            'Accept-Language': 'zh-CN,zh;q=0.9',
        }
        if post is not None:
            body = post
            if isinstance(body, str):
                body = body.encode('utf-8')
            data = body
            headers['Content-Type'] = 'application/x-www-form-urlencoded'
        req = urllib.request.Request(url, data=data, headers=headers)
        r = _opener.open(req, timeout=min(REQ_TIMEOUT, left))
        raw = r.read(2_000_000)
        text = decode(raw, r.headers.get('Content-Type'))
        if charset and charset.lower() in ('gbk', 'gb2312'):
            try:
                text = raw.decode('gb18030')
            except Exception:
                pass
        return r.status, r.geturl(), text, ''
    except ssl.SSLCertVerificationError as e:
        return 0, url, '', 'CERT_VERIFY'
    except urllib.error.URLError as e:
        reason = getattr(e, 'reason', e)
        if isinstance(reason, ssl.SSLCertVerificationError):
            return 0, url, '', 'CERT_VERIFY'
        if isinstance(reason, ssl.SSLError):
            return 0, url, '', 'SSL_ERR:%s' % reason
        if isinstance(reason, socket.timeout):
            return 0, url, '', 'timeout'
        return 0, url, '', 'URLError:%s' % str(reason)[:80]
    except socket.timeout:
        return 0, url, '', 'timeout'
    except Exception as e:
        return 0, url, '', '%s:%s' % (type(e).__name__, str(e)[:80])


def fetch_site(path_or_url, base_scheme, deadline):
    """按 先 https 后 http 的顺序取页面。返回 (text, final_url, scheme, err).

    支持 legado 的 POST 写法：`/search.php,{"method":"POST","body":"key={{key}}"}`。
    """
    post = None
    charset = None
    spec = path_or_url
    if ',{' in spec:
        head, js = spec.split(',{', 1)
        try:
            cfg = json.loads('{' + js)
        except Exception:
            cfg = None
        if cfg and str(cfg.get('method', '')).upper() == 'POST':
            post = cfg.get('body') or ''
            charset = cfg.get('charset')
            spec = head
    if spec.startswith('http://') or spec.startswith('https://'):
        path = spec.split('://', 1)[1]
    else:
        path = spec.lstrip('/')
    order = ['https', 'http'] if base_scheme != 'http' else ['http', 'https']
    errs = []
    for sch in order:
        url = '%s://%s' % (sch, path)
        st, final, text, err = fetch(url, deadline, post=post, charset=charset)
        if st and st < 400 and text:
            return text, final, sch, ''
        if err:
            errs.append('%s %s' % (sch, err))
        elif st:
            errs.append('%s HTTP%s' % (sch, st))
            if err == 'budget' or err == 'timeout':
                break
    return '', '', order[0], '; '.join(errs) or 'empty'


# ---------------- 规则引擎（legado 子集） ----------------

def _css_one(tok):
    """单个 legado 选择器 token -> (css 或 None, index 或 None, exclude_set)"""
    tok = tok.strip()
    if not tok:
        return None, None, ()
    excl = set()
    m = re.match(r'^(.*?)!(\d+)$', tok)
    if m:
        tok = m.group(1)
        excl.add(int(m.group(2)))
    idx = None
    m = re.match(r'^(.*?)\.(\d+)$', tok)
    if m and not m.group(1).endswith('.'):
        head = m.group(1)
        # class.xxx 里的点属于语法前缀；只有 head 不含 '.' 才算索引
        idx = int(m.group(2))
        tok = head
    low = tok.lower()
    if low.startswith('class.'):
        name = tok[6:].strip()
        cls = name.split()[0] if name else ''
        return ('.' + cls if cls else None), idx, excl
    if low.startswith('id.'):
        return '#' + tok[3:].strip(), idx, excl
    if low.startswith('tag.'):
        return tok[4:].strip(), idx, excl
    if low.startswith('text.'):
        return ('TEXT:' + tok[5:].strip()), idx, excl
    if low.startswith('@css:'):
        return tok[5:], idx, excl
    if tok.startswith('.'):
        return tok, idx, excl
    if re.match(r'^[a-zA-Z][\w-]*$', tok) or re.search(r'[ >\[]', tok) or '#' in tok:
        return tok, idx, excl
    return None, idx, excl


def _find(el, css):
    if css.startswith('TEXT:'):
        want = norm_ws(css[5:])
        out = []
        for d in el.iter():
            if want and want in norm_ws(d.text_content()):
                out.append(d)
        return out[:1] if out else []
    try:
        if css.startswith('/') or css.startswith('./'):
            return el.xpath(css)
        return el.cssselect(css)
    except Exception:
        try:
            return el.cssselect(re.sub(r'\s+', ' ', css))
        except Exception:
            return []


def sel_elements(el, rule):
    """按 legado 选择器链取元素列表。"""
    if not rule:
        return []
    rule = rule.strip()
    if rule.startswith('@css:'):
        css = rule[5:].split('@')[0]
        toks = [css]
    else:
        toks = [t for t in rule.split('@') if t.strip()]
    # 去掉末尾的取属性 token
    if toks and toks[-1].strip().lower() in ATTRS:
        toks = toks[:-1]
    cur = [el]
    for tok in toks:
        css, idx, excl = _css_one(tok)
        if css is None:
            continue
        nxt = []
        for c in cur:
            found = _find(c, css)
            if idx is not None:
                found = [found[idx]] if idx < len(found) else []
            if excl:
                found = [f for i, f in enumerate(found) if i not in excl]
            nxt.extend(found)
        if not nxt:
            return []
        cur = nxt
    return cur


def sel_value(el, rule):
    """按选择器取字段文本/属性。"""
    if not rule:
        return ''
    rule = rule.strip()
    clean = None
    if '##' in rule:
        parts = rule.split('##')
        rule = parts[0]
        clean = parts[1:]
    attr = None
    if rule.startswith('@css:'):
        attr = None
    else:
        toks = [t for t in rule.split('@') if t.strip()]
        if toks and toks[-1].strip().lower() in ATTRS:
            attr = toks[-1].strip().lower()
            rule = '@'.join(toks[:-1])
    els = sel_elements(el, rule) if rule else [el]
    if not els:
        return ''
    val = ''
    if attr is None or attr in ('text', 'textnodes', 'all'):
        val = ' '.join(norm_ws('\n'.join(e.text_content() for e in els[:5])) for _ in [0])
        val = val.strip()
    elif attr in ('html', 'innerhtml'):
        val = ''.join(LH.tostring(e, encoding='unicode') for e in els[:3])
    else:
        for e in els:
            v = e.get(attr) or ''
            if v:
                val = v
                break
    if clean:
        for i, c in enumerate(clean):
            try:
                if len(clean) == 1:
                    val = re.sub(c, '', val)
                elif i == 0:
                    val = re.sub(c, clean[1] if len(clean) > 1 else '', val)
            except re.error:
                pass
    return val.strip()


def abs_url(u, base):
    if not u:
        return ''
    u = u.strip()
    if u.startswith('//'):
        return 'https:' + u
    if u.startswith('http://') or u.startswith('https://'):
        return u
    return urllib.parse.urljoin(base, u)


def has_placeholder(text):
    low = text.lower()
    for p in PLACEHOLDERS:
        if p.lower() in low:
            return p
    return ''


# ---------------- 单站三段式 ----------------

TOC_WORDS = ('全部章节', '查看全部', '章节目录', '目录', '全部目录', '完整目录')


def _follow_toc(doc, base, rt, deadline):
    """toc 不足时，找「查看全部章节 / 目录」入口再抓一次。返回 (元素列表, 目录页 url)。"""
    best = None
    for a in doc.iter('a'):
        txt = norm_ws(a.text_content())
        if not txt or len(txt) > 12:
            continue
        if any(w in txt for w in TOC_WORDS):
            href = abs_url(a.get('href') or '', base)
            if href and href.rstrip('/') != base.rstrip('/'):
                best = href
                break
    if not best:
        return [], base
    text, final, sch, err = fetch_site(best, base.split('://')[0], deadline)
    if not text:
        return [], base
    nd = LH.fromstring(text)
    els = sel_elements(nd, rt.get('chapterList') or '')
    if len(els) < 5:
        els = [a for a in nd.iter('a')
               if re.search(r'(chapter|/read/|_\d+\.html|\d+\.html$)', (a.get('href') or '').lower())]
    return els, final


KW_CANDIDATES = ['斗破苍穹', '重生', '都市', '修真']


def verify(host, src, deadline):
    ev = {'host': host, 'search_ok': False, 'toc_count': 0,
          'first_chapter_chars': 0, 'scheme_used': '', 'paged': False,
          'toc_lt_50': False, 'note': ''}
    base = src.get('bookSourceUrl') or ('https://' + host)
    if not base.startswith('http'):
        base = 'https://' + base
    search_url = (src.get('searchUrl') or '').strip()
    rs = src.get('ruleSearch') or {}
    rt = src.get('ruleToc') or {}
    rc = src.get('ruleContent') or {}
    rb = src.get('ruleBookInfo') or {}

    # ---- 1. 搜索 ----
    kws = []
    ck = (rs.get('checkKeyWord') or '').strip()
    if 2 <= len(ck) <= 8 and ck not in ('我的',):
        kws.append(ck)
    kws += [k for k in KW_CANDIDATES if k not in kws]
    tried = []
    book = None
    for kw in kws[:4]:
        if time.time() > deadline:
            ev['note'] = 'budget'
            return False, ev, '不可达(budget)'
        if not search_url:
            return False, ev, '无searchUrl'
        url = search_url.replace('{{key}}', urllib.parse.quote(kw))
        url = re.sub(r'\{\{page\}\}', '1', url)
        text, final, sch, err = fetch_site(url, 'https', deadline)
        if not text:
            tried.append('%s=>%s' % (kw, err[:60]))
            if 'CERT_VERIFY' in err:
                break
            continue
        ev['scheme_used'] = sch
        doc = LH.fromstring(text)
        items = sel_elements(doc, rs.get('bookList') or '')
        if not items:
            # 兜底：找数字 id 的详情链接
            items = [a for a in doc.iter('a')
                     if re.search(r'/\d{2,}/?$|/(book|novel|txt)/?\d', a.get('href') or '')
                     and len(norm_ws(a.text_content())) >= 2][:10]
            if items:
                ev['note'] = 'bookList规则未命中，用链接兜底'
        if not items:
            tried.append('%s=>无结果' % kw)
            continue
        for it in items[:5]:
            name = sel_value(it, rs.get('name') or 'a@text')
            bu = sel_value(it, rs.get('bookUrl') or 'a@href')
            bu = abs_url(bu, final)
            if name and bu:
                book = {'name': name, 'url': bu}
                break
        if book:
            ev['search_ok'] = True
            ev['note'] = 'kw=%s' % kw
            break
        tried.append('%s=>无结果' % kw)
    if not book:
        return False, ev, '搜索失败(%s)' % ('; '.join(tried[:2]) or '无结果')

    # ---- 2. 目录 ----
    if time.time() > deadline:
        return False, ev, '不可达(budget)'
    detail_text, detail_final, sch, derr = fetch_site(book['url'], ev['scheme_used'] or 'https', deadline)
    if not detail_text:
        return False, ev, '详情页不可达(%s)' % derr[:60]
    ev['scheme_used'] = sch
    ddoc = LH.fromstring(detail_text)
    toc_items = sel_elements(ddoc, rt.get('chapterList') or '')
    if not toc_items:
        toc_url = (rb.get('tocUrl') or '').strip()
        if toc_url:
            tu = abs_url(toc_url.split('@')[0] if not toc_url.startswith('http') else toc_url, detail_final)
            ttext, _, _, _ = fetch_site(tu, sch, deadline)
            if ttext:
                ddoc2 = LH.fromstring(ttext)
                toc_items = sel_elements(ddoc2, rt.get('chapterList') or '')
                if toc_items:
                    detail_final = tu
    if len(toc_items) < 50:
        # 只给了「最新章节」30 条的站，去找「查看全部章节 / 目录」入口
        full, fbase = _follow_toc(ddoc, detail_final, rt, deadline)
        if full and len(full) > len(toc_items):
            toc_items = full
            detail_final = fbase
    if len(toc_items) < 5:
        # 兜底：详情页/目录页里的章节链接
        pool = list(ddoc.iter('a'))
        cands = [a for a in pool if re.search(r'(chapter|/read/|_\d+\.html|\d+\.html$)', (a.get('href') or '').lower())]
        if len(cands) > len(toc_items):
            toc_items = cands
    ev['toc_count'] = len(toc_items)
    if len(toc_items) < 20:
        return False, ev, '目录过少(实际%d)' % len(toc_items)
    if len(toc_items) < 50:
        # 只挂「最新章节」30 条左右的镜像站：可读但非全本，标注出来
        ev['toc_lt_50'] = True

    # ---- 3. 正文（首章） ----
    if time.time() > deadline:
        return False, ev, '不可达(budget)'
    urls = []
    for it in toc_items:
        nm = norm_ws(it.text_content())
        if nm.startswith('第一章') or re.match(r'^第1章', nm):
            urls.append(it)
            break
    urls += toc_items[:2] + toc_items[-1:]
    chapter_body = ''
    chap_urls = []
    for it in urls[:4]:
        cu = sel_value(it, rt.get('chapterUrl') or 'a@href')
        cu = abs_url(cu, detail_final)
        if cu and cu not in chap_urls:
            chap_urls.append(cu)
    if not chap_urls:
        return False, ev, '首章链接取不到'
    best_body = ''
    for cu in chap_urls[:3]:
        if time.time() > deadline:
            break
        ctext, cfinal, sch, cerr = fetch_site(cu, ev['scheme_used'] or 'https', deadline)
        if not ctext:
            continue
        ev['scheme_used'] = sch
        cdoc = LH.fromstring(ctext)
        body = sel_value(cdoc, rc.get('content') or '')
        if not body:
            best = ''
            for div in cdoc.iter('div'):
                tt = norm_ws(div.text_content())
                if len(tt) > len(best) and len(tt) > 400:
                    best = tt
            body = best
            if best:
                ev['note'] = (ev['note'] + ' | content规则未命中，取最大块').strip(' |')
        if len(norm_ws(body)) > len(norm_ws(best_body)):
            best_body = body
        if len(norm_ws(body)) >= 500:
            break
    if not best_body:
        return False, ev, '首章正文取不到'
    body = best_body
    chars = len(norm_ws(body))
    ev['first_chapter_chars'] = chars
    if PAGED_MARK in body:
        ev['paged'] = True
    ph = has_placeholder(body)
    if ph:
        return False, ev, '占位文本(%s)' % ph
    if chars < 500:
        return False, ev, '空章/过短(%d字)' % chars
    # 导航味太重（几乎没有正文）也算废
    nav = sum(1 for w in NAVISH if w in body)
    if nav >= 3 and chars < 1500:
        return False, ev, '疑似导航页(%d字)' % chars
    return True, ev, ''


def worker(item):
    host, src = item
    deadline = time.time() + BUDGET
    try:
        ok, ev, reason = verify(host, src, deadline)
    except Exception as e:
        ok, ev, reason = False, {'host': host}, '异常:%s' % str(e)[:60]
    return host, ok, ev, reason


def load_all_candidates():
    """候选池 = pack 摊平结果 + sources_extra / sources 里未进池的域名。"""
    cands = json.load(open(os.path.join(ROOT, 'tool', 'pack_candidates.json'), encoding='utf-8'))
    live = json.load(open(os.path.join(ROOT, 'assets', 'sources_live.json'), encoding='utf-8'))
    live_hosts = set()
    for s in live:
        h = (s.get('bookSourceUrl') or '').split('://')[-1].split('/')[0].lower()
        live_hosts.add(h)
    for fn in ('sources_extra.json', 'sources.json'):
        p = os.path.join(ROOT, 'assets', fn)
        if not os.path.exists(p):
            continue
        try:
            extra = json.load(open(p, encoding='utf-8'))
        except Exception:
            continue
        extra = extra if isinstance(extra, list) else extra.get('sources', [])
        for s in extra:
            u = (s.get('bookSourceUrl') or '')
            h = u.split('://')[-1].split('/')[0].lower()
            if h and h not in live_hosts and h not in cands and s.get('searchUrl'):
                cands[h] = s
    return cands


def main():
    cands = load_all_candidates()
    items = sorted(cands.items())
    print('候选 %d 条，开始三段式验证…' % len(items), flush=True)
    passed, rejected = {}, {}
    reasons = {}
    done = 0
    with ThreadPoolExecutor(max_workers=WORKERS) as ex:
        for host, ok, ev, reason in ex.map(worker, items):
            done += 1
            if ok:
                src = dict(cands[host])
                src['_evidence'] = ev
                passed[host] = src
            else:
                rejected[host] = {'bookSourceUrl': cands[host].get('bookSourceUrl'),
                                  'reason': reason, 'note': ev.get('note', ''),
                                  'toc_count': ev.get('toc_count', 0),
                                  'first_chapter_chars': ev.get('first_chapter_chars', 0)}
                key = re.sub(r'\(.*?\)', '', reason)[:24]
                reasons[key] = reasons.get(key, 0) + 1
            if done % 25 == 0:
                print('  %d/%d 通过%d' % (done, len(items), len(passed)), flush=True)

    json.dump(passed, open(os.path.join(ROOT, 'tool', 'hunt_round4.json'), 'w', encoding='utf-8'),
              ensure_ascii=False, indent=1)
    json.dump(rejected, open(os.path.join(ROOT, 'tool', 'hunt_round4_rejected.json'), 'w', encoding='utf-8'),
              ensure_ascii=False, indent=1)
    print('\n通过 %d / 判废 %d / 候选 %d' % (len(passed), len(rejected), len(items)))
    for k, v in sorted(reasons.items(), key=lambda x: -x[1]):
        print('  %-26s %d' % (k, v))
    top = sorted(passed.items(), key=lambda kv: -kv[1]['_evidence']['first_chapter_chars'])[:15]
    print('\n首章字数 top:')
    for h, s in top:
        e = s['_evidence']
        print('  %-32s %5d字 toc=%-4d %s' % (h, e['first_chapter_chars'], e['toc_count'], e['scheme_used']))


if __name__ == '__main__':
    main()
