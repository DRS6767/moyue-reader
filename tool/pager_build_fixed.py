# -*- coding: utf-8 -*-
"""把排查结论写进 tool/pager_fixed_sources.json + tool/pager_test_candidates.json。

只做字段合并，不动原始 batch1_candidates.json（那是证据）。
"""
import json
import os

ROOT = os.path.dirname(os.path.abspath(__file__))
BASE = json.load(open(os.path.join(ROOT, 'batch1_candidates.json'), encoding='utf-8'))
FIX = json.load(open(os.path.join(ROOT, 'pager_candidate_rules.json'), encoding='utf-8'))

# 目录选择器修正（只列需要改的）
TOC = {
    'm.qudushu.com': 'class.list_xm!1@ul@li:not(:first-child)@a',
    'm.wsskw.com': 'class.chapter!1@li:not(:first-child)@a',
    'www.biqusk.com': 'id.list@dd:not(:first-child)@a',
    'www.biquw.com': 'class.book_list@li:not(:first-child)',
    'www.xs5200.com': 'id.list@dd:not(:first-child)',
    'www.yunxs.info': '.list_box li:not(:first-child) a',
}

out = {}
for host, patch in FIX.items():
    src = json.loads(json.dumps(BASE[host]))  # deep copy
    rc = src.setdefault('ruleContent', {})
    # 去掉旧规则尾巴上的净化段（`@html##...`），净化统一交给 cleanTxt，
    # 因为 RuleEval 的 ## 是 re.M 单行匹配，把段内换行也吃掉，正文会被糊成 1 段。
    content = patch['content']
    rc['content'] = content
    rc.pop('replaceRegex', None)
    if patch.get('nextContentUrl'):
        rc['nextContentUrl'] = patch['nextContentUrl']
    if patch.get('cleanTxt'):
        src['cleanTxt'] = patch['cleanTxt']
    if patch.get('cleanTag'):
        src['cleanTag'] = patch['cleanTag']
    if host in TOC:
        src.setdefault('ruleToc', {})['chapterList'] = TOC[host]
    src['enabled'] = True
    out[host] = src

json.dump(out, open(os.path.join(ROOT, 'pager_fixed_sources.json'), 'w',
                    encoding='utf-8'), ensure_ascii=False, indent=1)

# 验收输入：修好的这批 + 上一轮已验证可用的两个基线（conglianhao/readnovel）
cands = json.loads(json.dumps(out))
for h in ('www.conglianhao.com', 'www.readnovel.com'):
    if h in BASE:
        cands[h] = BASE[h]
json.dump(cands, open(os.path.join(ROOT, 'pager_test_candidates.json'), 'w',
                      encoding='utf-8'), ensure_ascii=False, indent=1)
print('fixed:', len(out), list(out))
print('candidates:', len(cands), list(cands))