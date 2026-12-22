#!/usr/bin/env python3
"""按体检结果裁剪源文件：只留「能用」和「要登录」，其余删掉。

体检（tool/source_health.dart）会给每个源打标：
    ok     搜索 → 目录 → 正文/图片 全通
    login  源没坏，但站点要求登录
    weak   只能搜索，目录或正文拿不到
    empty  请求成功但没有搜索结果
    dead   超时 / HTTP 错误 / DNS 失败 / Cloudflare 拦截

本脚本只保留 ok 与 login：
  - ok      → enabled = true  （默认开启）
  - login   → enabled = false + needsLogin = true（启用时引导站内登录）

weak / empty / dead 按用户要求**直接删除**，不留 `[不可用]` 占位——
留着只会让「书源列表」里全是跑不通的条目。

用法：
    python tool/source_prune.py --in .tmp_src/health.json \
        --report tool/health_report.json --out assets/sources_extra.json
"""
import argparse
import json
import os
import sys

KEEP_OK = True


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--in', dest='src', default='.tmp_src/health.json')
    ap.add_argument('--report', default='tool/health_report.json')
    ap.add_argument('--out', default='assets/sources_extra.json')
    args = ap.parse_args()

    items = json.load(open(args.src, encoding='utf-8'))
    detail = {}
    if os.path.exists(args.report):
        try:
            detail = json.load(open(args.report, encoding='utf-8')).get('detail', {})
        except Exception as e:  # noqa: BLE001
            print(f'体检报告读不出来（{e}），按 bookSourceComment 判状态')

    kept, dropped = [], {'weak': 0, 'empty': 0, 'dead': 0, 'unknown': 0}
    for j in items:
        url = j.get('bookSourceUrl', '')
        st = detail.get(url, {}).get('state', '')
        if not st:
            # 报告缺失时退化成看注释里的「体检: xxx」
            c = j.get('bookSourceComment', '') or ''
            if '体检: HTTP 4' in c:
                st = 'login'
            elif j.get('needsLogin'):
                st = 'login'
            else:
                st = 'unknown'

        if st == 'ok' or st == 'login':
            j['enabled'] = KEEP_OK and st == 'ok'
            if st == 'login':
                j['needsLogin'] = True
            else:
                j.pop('needsLogin', None)
            kept.append(j)
        else:
            dropped[st if st in dropped else 'unknown'] += 1

    kept.sort(key=lambda x: (0 if x.get('enabled') else 1,
                             x.get('bookSourceGroup', ''),
                             x.get('bookSourceName', '')))

    os.makedirs(os.path.dirname(args.out) or '.', exist_ok=True)
    with open(args.out, 'w', encoding='utf-8') as f:
        json.dump(kept, f, ensure_ascii=False, separators=(',', ':'))

    com = sum(1 for x in kept if x.get('mediaType') == 'comic')
    print(f'保留 {len(kept)} 条（小说 {len(kept) - com} / 漫画 {com}），'
          f'其中默认开启 {sum(1 for x in kept if x.get("enabled"))} 条，'
          f'需登录 {sum(1 for x in kept if x.get("needsLogin"))} 条')
    print('删除：' + '，'.join(f'{k}={v}' for k, v in dropped.items() if v))
    print(f'已写入 {args.out}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
