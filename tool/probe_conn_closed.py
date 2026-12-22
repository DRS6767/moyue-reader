"""验证「Connection closed before full header」是不是站点真死。

Dart 侧报这个错，常见三种成因：
  1. 站点只认 HTTP/2，我们发 HTTP/1.1 被直接掐断；
  2. 站点按 TLS 指纹拦（Dart 的 BoringSSL 指纹被识别）；
  3. 站点真挂。

分不清就会把「能扒的站」误判成死站 —— 这是找源最亏的一类错。
这里用 python 的 urllib 分别发 HTTP/1.1 与带完整浏览器头的请求，比对结果。
python 的 TLS 指纹和 Dart 不同，能过就说明是（1）或（2），不是（3）。
"""
import json
import socket
import ssl
import urllib.error
import urllib.request

UA = ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36')

ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
ctx.set_alpn_protocols(['http/1.1'])

OP = urllib.request.build_opener(
    urllib.request.ProxyHandler({}),
    urllib.request.HTTPSHandler(context=ctx),
)


def fetch(url):
    req = urllib.request.Request(url, headers={
        'User-Agent': UA,
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9',
        'Accept-Encoding': 'identity',
        'Connection': 'close',
    })
    with OP.open(req, timeout=12) as r:
        raw = r.read(400_000)
        return r.status, r.geturl(), len(raw), raw[:200]


def main():
    rows = []
    with open('tool/verify_pack.jsonl', encoding='utf-8') as f:
        for line in f:
            line = line.strip()
            if line:
                rows.append(json.loads(line))

    targets = [r for r in rows
               if 'Connection closed before full header' in (r.get('error') or '')]
    print('待重试 %d 条（Dart 侧报 Connection closed）' % len(targets))

    ok = 0
    res = {}
    for i, r in enumerate(targets):
        host = r.get('host') or ''
        url = r.get('url') or ''
        if not url.startswith('http'):
            url = 'https://' + host
        try:
            st, final, n, head = fetch(url)
            like_novel = any(k in head.decode('utf-8', 'ignore')
                             for k in ('小说', '章节', '目录', '最新章节'))
            print('[%d/%d] %-32s %s  %6d  %s' % (
                i + 1, len(targets), host[:32], st, n, '像小说站' if like_novel else ''))
            res[host] = {'url': url, 'final': final, 'status': st, 'len': n,
                         'looks_novel': like_novel}
            if st == 200 and n > 3000:
                ok += 1
        except urllib.error.HTTPError as e:
            print('[%d/%d] %-32s HTTP %s' % (i + 1, len(targets), host[:32], e.code))
            res[host] = {'url': url, 'status': e.code, 'len': 0}
        except Exception as e:
            print('[%d/%d] %-32s %s' % (i + 1, len(targets), host[:32],
                                        type(e).__name__))
            res[host] = {'url': url, 'status': 0, 'error': type(e).__name__}

    print('\n结论：%d 条里 python 侧能打开 %d 条（说明不是真死，是请求姿势问题）'
          % (len(targets), ok))
    with open('tool/cc_retry.json', 'w', encoding='utf-8') as f:
        json.dump(res, f, ensure_ascii=False, indent=1)


main()