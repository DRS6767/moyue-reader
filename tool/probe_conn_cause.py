"""在 python 侧复现 Dart 的请求姿势，定位「Connection closed」的成因。

Dart 的 Net.get 发的是：
  UA = Chrome/124 Android Pixel 7（**移动端**）
  Accept: text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8
  Accept-Language: zh-CN,zh;q=0.9,en;q=0.6
  （不设 Connection，走 keep-alive）

python 侧刚才成功用的是 Chrome/126 桌面 UA + Connection: close。
所以两个变量：UA 移动/桌面，Connection keep-alive/close。
逐个二分，看哪个才是关键。
"""
import ssl
import urllib.request

DESKTOP = ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
           '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36')
# 与 lib/data/net.dart:13 的 kUserAgent 逐字一致
DART_UA = ('Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 '
           '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36')

HOSTS = ['www.siluwu.com', 'www.kenshuwx.com', 'www.6lg.org']


def try_one(host, ua, conn, accept_enc):
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    op = urllib.request.build_opener(urllib.request.ProxyHandler({}),
                                    urllib.request.HTTPSHandler(context=ctx))
    h = {'User-Agent': ua,
         'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
         'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.6'}
    if conn:
        h['Connection'] = conn
    if accept_enc:
        h['Accept-Encoding'] = accept_enc
    try:
        req = urllib.request.Request('https://' + host + '/', headers=h)
        with op.open(req, timeout=6) as r:
            n = len(r.read(400_000))
            return '%s/%d' % (r.status, n)
    except Exception as e:
        return type(e).__name__


combos = [
    ('Dart 原样(移动UA,keep-alive,gzip)', DART_UA, None, 'gzip'),
    ('移动UA + Connection:close', DART_UA, 'close', 'gzip'),
    ('桌面UA + keep-alive + gzip', DESKTOP, None, 'gzip'),
]

print('%-34s | %s' % ('组合', ' | '.join(h[:20] for h in HOSTS)))
print('-' * 100)
for label, ua, conn, ae in combos:
    cells = [try_one(h, ua, conn, ae) for h in HOSTS]
    print('%-34s | %s' % (label, ' | '.join(c[:20] for c in cells)))