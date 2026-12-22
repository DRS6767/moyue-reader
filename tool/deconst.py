"""按分析器的 `invalid_constant` 逐条去掉那个 `const`。

背景：`T.body` 这类语义字号从编译期常量改成了运行期 getter（为了让「使用系统
字体」开关生效），于是 `const Text('x', style: T.body)` 全部报 invalid_constant。
这些位置都是「Text / Expanded 外面套了一个 const」，去掉那个 const 即可。

要点：**只删 `const ` 这 6 个字符，不动行**，所以行号在整个过程中保持稳定，
可以一口气把一轮报错全修完（早期版本忘了带上 `lines[:start]`，把文件前半段
整段截掉了 —— 那是这条脚本唯一一次事故，现在补上）。

用法（可重复执行，直到没有 invalid_constant）：
    flutter analyze lib 2>&1 | grep invalid_constant > errs.txt
    python tool/deconst.py errs.txt
"""
import io
import sys

rows = []
for line in io.open(sys.argv[1], encoding='utf-8'):
    line = line.strip()
    if 'invalid_constant' not in line:
        continue
    try:
        loc = line.split(' - ')[2]
        path, ln, col = loc.rsplit(':', 2)
    except Exception:
        continue
    rows.append((path.replace('\\', '/'), int(ln), int(col)))

seen = set()
touched = 0
for path, ln, col in sorted(set(rows), key=lambda r: (r[0], -r[1])):
    if (path, ln) in seen:
        continue
    seen.add((path, ln))
    lines = io.open(path, encoding='utf-8').read().split('\n')
    if ln - 1 >= len(lines):
        print('skip(line)', path, ln)
        continue
    start = max(0, ln - 4)
    head = lines[start:ln - 1] + [lines[ln - 1][:col]]
    seg = '\n'.join(head)
    idx = seg.rfind('const ')
    if idx < 0:
        print('skip(no const)', path, ln, col)
        continue
    seg = seg[:idx] + seg[idx + 6:]
    fixed = seg.split('\n')
    # 前缀必须原样带回来，否则前半段文件就没了
    new_lines = lines[:start] + fixed[:-1] + [
        fixed[-1] + lines[ln - 1][col:],
    ] + lines[ln:]
    io.open(path, 'w', encoding='utf-8', newline='\n').write('\n'.join(new_lines))
    touched += 1

print('deconst', touched, 'sites')
