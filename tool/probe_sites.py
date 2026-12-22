import net_get as N, re

for p in [
    'sites/co_shumil/main.go',
    'sites/cc_b520/main.go',
    'sites/la_qb5/main.go',
    'sites/org_wanben/main.go',
    'sites/com_mijiashe/main.go',
    'sites/com_ddyueshu/main.go',
]:
    try:
        t = N.get(
            'https://cdn.jsdelivr.net/gh/ma6254/FictionDown@master/' + p,
            timeout=25,
            limit=200000,
        )
        nm = re.search(r'Name:\s+"([^"]+)"', t)
        hp = re.search(r'HomePage:\s+"([^"]+)"', t)
        print(p, '->', nm.group(1) if nm else '?', '|', hp.group(1) if hp else '?')
    except Exception as e:
        print('ERR', p, type(e).__name__)