# -*- coding: utf-8 -*-
"""合并 B/C/E 命中 → new_hosts_live3.json；E 剔除 QQ/阅文/门户业务子站。"""
import io, json, os, re
ROOT = os.path.dirname(os.path.abspath(__file__))

def load(p):
    return json.load(io.open(os.path.join(ROOT, p), encoding='utf-8')) if os.path.exists(os.path.join(ROOT, p)) else {}

JUNK = re.compile(r'(^|\.)(qq\.com|sina\.com\.cn|weibo\.com|yuewen\.com|bookresource\.qq\.com)$|'
                  r'^(help|pay|write|isave|appbook|inf|imobile|sczn|webook|vip|book|mm)\.', re.I)
PORTAL_DROP = {'book.qq.com','appbook.qq.com','book.weibo.com','help.yuewen.com','imobile.qq.com',
               'inf.qq.com','isave.qq.com','pay.faloo.com','pay.heiyan.com','sczn.bookresource.qq.com',
               'vip.book.sina.com.cn','webook.qq.com','write.qq.com','www.weibo.com'}

def is_junk(h):
    if h in PORTAL_DROP: return True
    if h.endswith('qq.com') or h.endswith('yuewen.com') or h.endswith('sina.com.cn') or h.endswith('weibo.com'):
        return True
    if re.match(r'^(pay|help|write|isave|appbook|webook)\.', h): return True
    return False

def main():
    B = load('_r3_B_live.json'); C = load('_r3_C_live.json'); E = load('_r3_E_live.json')
    live = load('new_hosts_live_merged.json'); src2 = load('mined_sources2.json')
    pack = json.load(io.open(os.path.join(ROOT, '..', 'assets', 'sources_pack.json'), encoding='utf-8'))
    import urllib.parse
    def host(u):
        try: return (urllib.parse.urlparse(u if '://' in u else 'http://'+u).hostname or '').lower()
        except Exception: return ''
    packhosts = set(host(x.get('bookSourceUrl','')) for x in pack)
    taken = set(h.lower() for h in live) | set(h.lower() for h in src2) | packhosts

    out = {}
    stats = {'B':0,'C':0,'E':0,'E_junk':0}
    def add(h, v, tag):
        h = h.lower()
        if h in taken or h in out: return
        out[h] = {'title': v.get('title',''), 'scheme': v.get('scheme','http'),
                  'len': v.get('len',0), 'novel': True, 'route': tag}
        stats[tag] += 1
    for h,v in B.items(): add(h,v,'B')
    for h,v in C.items(): add(h,v,'C')
    for h,v in E.items():
        if is_junk(h): stats['E_junk'] += 1; continue
        add(h,v,'E')

    json.dump(out, io.open(os.path.join(ROOT,'new_hosts_live3.json'),'w',encoding='utf-8'),
              ensure_ascii=False, indent=1)
    http = sum(1 for v in out.values() if v['scheme']=='http')
    print(f'new_hosts_live3.json 共 {len(out)} 个新可达站')
    print(f'  路线B新增 {stats["B"]}，路线C新增 {stats["C"]}，路线E新增 {stats["E"]}（E剔除子站 {stats["E_junk"]}）')
    print(f'  其中 http 协议 {http}，https {len(out)-http}')
    # 距 300 差多少：以 mined_sources2 已有 226 条为「已配源」基线
    return out

if __name__ == '__main__':
    main()
