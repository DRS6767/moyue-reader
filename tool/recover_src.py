"""从 kernel（app.dill）里把源码整段抠回来。

Flutter 的 dill **内嵌源码文本**（调试符号）：每份源码是文件里一整段连续
UTF-8，前后被二进制包住。做法是取锚点周围 ±350KB 的窗口，按 `errors=replace`
解码，两个 U+FFFD 之间就是这段源码；再去掉开头残留的二进制、收尾到最后一个
右花括号。

用法：
    python tool/recover_src.py <dill> <a.dart> [<b.dart> ...]
"""
import io
import mmap
import re
import sys

HEAD = re.compile(r'(?m)^(import |library|part |///|// )')


def find_anchor(mm, src: str):
    """从损坏文件里挑一条能在 dill 里唯一定位的代码行。"""
    cands = []
    for line in src.split('\n'):
        s = line.strip()
        if 24 <= len(s) <= 120 and not s.startswith(('import ', 'part ', 'library')):
            cands.append(s)
    if len(cands) > 30:
        step = max(1, len(cands) // 30)
        cands = cands[::step][:30]
    for c in cands:
        b = c.encode('utf-8')
        p = mm.find(b)
        if p >= 0 and mm.find(b, p + 1) < 0:
            return c, p
    return None, -1


def extract(mm, anchor: str, pos: int):
    lo = max(0, pos - 350000)
    hi = min(len(mm), pos + 350000)
    text = mm[lo:hi].decode('utf-8', 'replace')
    i = text.find(anchor)
    if i < 0:
        return None
    a = text.rfind('\ufffd', 0, i)
    b = text.find('\ufffd', i)
    if b < 0:
        b = len(text)
    run = text[a + 1:b]
    # 开头：从第一个「像文件头」的行开始
    m = HEAD.search(run)
    if m is None:
        return None
    run = run[m.start():]
    # 结尾：整段就是这段源码，别按「最后一个右花括号」去猜 ——
    # 有的文件结尾是 `}) => foo(...);`，剪到 `}` 会把函数体剪没。
    run = run.rstrip()
    if run.count('{') != run.count('}'):
        return None
    if len(run) < 200:
        return None
    return run.rstrip() + '\n'


def main(argv):
    f = open(argv[1], 'rb')
    mm = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
    for path in argv[2:]:
        src = io.open(path, encoding='utf-8', errors='replace').read()
        anchor, pos = find_anchor(mm, src)
        if anchor is None:
            print('FAIL(anchor)', path)
            continue
        t = extract(mm, anchor, pos)
        if t is None:
            print('FAIL(extract)', path)
            continue
        io.open(path, 'w', encoding='utf-8', newline='\n').write(t)
        print('ok', path, len(t.split('\n')), 'lines', flush=True)
    mm.close()
    f.close()


if __name__ == '__main__':
    main(sys.argv)
