# -*- coding: utf-8 -*-
"""直连抓页：本机 http_proxy 对站外一律 502，必须绕开。"""
import gzip
import urllib.request
import zlib

OP = urllib.request.build_opener(urllib.request.ProxyHandler({}))
UA = ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36')


def get(url, timeout=14, data=None, referer=None, limit=1_500_000):
    req = urllib.request.Request(url, data=data, headers={
        'User-Agent': UA,
        'Accept': 'text/html,application/xhtml+xml,*/*',
        'Accept-Language': 'zh-CN,zh;q=0.9',
    })
    if referer:
        req.add_header('Referer', referer)
    with OP.open(req, timeout=timeout) as r:
        raw = r.read(limit)
        ce = (r.headers.get('Content-Encoding') or '').lower()
        if 'gzip' in ce:
            raw = gzip.decompress(raw)
        elif 'deflate' in ce:
            try:
                raw = zlib.decompress(raw, -zlib.MAX_WBITS)
            except zlib.error:
                raw = zlib.decompress(raw)
        enc = 'utf-8'
        head = raw[:2048].lower()
        if b'charset=gb' in head or b'charset="gb' in head:
            enc = 'gbk'
        try:
            return raw.decode(enc)
        except Exception:
            return raw.decode('utf-8', 'ignore')
