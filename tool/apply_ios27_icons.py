"""把 lib/ 下全部 `Icons.*` 引用切换到 iOS 27 细线图标表。

- 先按相对路径把原文件备份到 D:/_ios27_backup/（可整体回滚）
- 每个用到的文件补一条 package: import
- 写临时文件后 os.replace 原子替换

用法：python tool/apply_ios27_icons.py
"""

from pathlib import Path
import os
import re

ROOT = Path(r"D:/NovelApp")
BACKUP = Path(r"D:/_ios27_backup")
IMPORT_LINE = "import 'package:moyue_reader/ui/ios27/icons.dart';\n"


def main() -> None:
    changed = 0
    total_refs = 0
    for p in sorted((ROOT / "lib").rglob("*.dart")):
        if "ios27" in p.parts:
            continue
        text = p.read_text(encoding="utf-8")
        hits = re.findall(r"\bIcons\.(\w+)", text)
        if not hits:
            continue
        rel = p.relative_to(ROOT)
        dst = BACKUP / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_bytes(p.read_bytes())

        new = re.sub(r"\bIcons\.", "IosIcons.", text)
        if IMPORT_LINE not in new:
            if re.search(r"^library;", new, re.M):
                new = re.sub(
                    r"(^library;[ \t]*\n)",
                    lambda m: m.group(1) + IMPORT_LINE,
                    new,
                    count=1,
                    flags=re.M,
                )
            else:
                new = IMPORT_LINE + new

        tmp = p.with_name(p.name + ".tmp")
        tmp.write_text(new, encoding="utf-8")
        os.replace(tmp, p)
        changed += 1
        total_refs += len(hits)
    print(f"changed {changed} files, {total_refs} icon refs; backup at {BACKUP}")


if __name__ == "__main__":
    main()
