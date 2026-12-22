"""移除各 bottom sheet 自带的旧抓手。

showSheet 现在统一由 showIosSheet 提供玻璃抓手，页面里那份 `width: 36 / height: 4`
的旧灰条会重复出现。这里按明确结构匹配并删除，不动其它 Container。

用法：python tool/apply_ios27_grabbers.py
"""

from pathlib import Path
import os
import re

ROOT = Path(r"D:/NovelApp")
BACKUP = Path(r"D:/_ios27_backup3")

CORE = (
    r"[ \t]*Container\([ \t]*\n"
    r"[ \t]*width: 36,[ \t]*\n"
    r"[ \t]*height: 4,[ \t]*\n"
    r"(?:[ \t]*margin:[^\n]*\n)?"
    r"[ \t]*decoration: BoxDecoration\([ \t]*\n"
    r"[ \t]*color: AppColors\.line,[ \t]*\n"
    r"[ \t]*borderRadius: BorderRadius\.circular\(2\),[ \t]*\n"
    r"[ \t]*\),[ \t]*\n"
    r"[ \t]*\),[ \t]*\n"
)
GAP = r"(?:[ \t]*(?:const )?SizedBox\(height: \d+\),[ \t]*\n)?"

CENTERED = re.compile(
    r"^[ \t]*Center\([ \t]*\n[ \t]*child:[ \t]*\n"
    + CORE
    + r"[ \t]*\),[ \t]*\n"
    + GAP,
    re.M,
)
BARE = re.compile(r"^" + CORE + GAP, re.M)


def main() -> None:
    total = 0
    files = 0
    for p in sorted((ROOT / "lib/ui").rglob("*.dart")):
        if "ios27" in p.parts:
            continue
        text = p.read_text(encoding="utf-8")
        new, n_center = CENTERED.subn("", text)
        new, n_bare = BARE.subn("", new)
        removed = n_center + n_bare
        if removed == 0:
            continue
        rel = p.relative_to(ROOT)
        dst = BACKUP / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_bytes(p.read_bytes())
        tmp = p.with_name(p.name + ".tmp")
        tmp.write_text(new, encoding="utf-8")
        os.replace(tmp, p)
        total += removed
        files += 1
    print(f"removed {total} old grabbers in {files} files; backup at {BACKUP}")


if __name__ == "__main__":
    main()
