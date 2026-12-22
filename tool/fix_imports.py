"""补回被截掉的 import：拿 git HEAD 的 import 段当参照。

恢复脚本从 dill 里抠源码时，文件最前面几条 `import 'package:...'` 有时和
二进制粘在一行里，会被当成「垃圾前缀」裁掉，于是整文件一堆
undefined_identifier。这里的做法很直接：HEAD 版本的 import 列表通常只多不少，
把当前文件缺的那些补回去；补多了只是 unnecessary_import 警告，不会编译失败
（真有指向已删文件的，analyze 会报 uri_does_not_exist，再手工删）。

用法：
    python tool/fix_imports.py lib/a.dart lib/b.dart ...
"""
import io
import re
import subprocess
import sys

IMP = re.compile(r"^\s*import\s+'([^']+)'", re.M)


def head_imports(path: str):
    try:
        out = subprocess.run(
            ['git', 'show', 'HEAD:' + path],
            cwd='.', capture_output=True, text=True, encoding='utf-8',
        )
    except Exception:
        return []
    if out.returncode != 0:
        return []
    return [m.group(0).strip() for m in IMP.finditer(out.stdout)]


def main(argv):
    for path in argv[1:]:
        cur = io.open(path, encoding='utf-8').read()
        have = {m.group(1).strip() for m in IMP.finditer(cur)}
        add = [h for h in head_imports(path)
               if h.split("'")[1].strip() not in have]
        if not add:
            print('ok(no change)', path)
            continue
        # 插到最后一条 import 之后
        ms = list(IMP.finditer(cur))
        if ms:
            last = cur.find(';', ms[-1].end())
            last = ms[-1].end() if last < 0 else last + 1
            cur = cur[:last] + '\n' + '\n'.join(add) + cur[last:]
        else:
            cur = '\n'.join(add) + '\n\n' + cur
        io.open(path, 'w', encoding='utf-8', newline='\n').write(cur)
        print('added', len(add), path)


if __name__ == '__main__':
    main(sys.argv)
