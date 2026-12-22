"""把工程里所有任意 `BorderRadius.circular(数字)` 归一到 Apple 系统档位。

档位来自 core/ios27.dart 的 AppleSquircle（icon/chip/cell/card/sheet/pill）。
含纯 borderRadius 的 BoxDecoration 同步换成 squircle ShapeDecoration。
用法：python tool/apply_apple_radii.py
"""

from pathlib import Path
import os
import re

ROOT = Path(r"D:/NovelApp")
BACKUP = Path(r"D:/_ios27_backup5")
IOS_IMPORT = "import 'package:moyue_reader/core/ios27.dart';\n"


def token(value: float) -> str:
    if value >= 100:
        return "Ios27Radii.pill"
    if value <= 4:
        return "Ios27Radii.xs"
    if value <= 10:
        return "Ios27Radii.sm"
    if value <= 14:
        return "Ios27Radii.md"
    if value <= 22:
        return "Ios27Radii.lg"
    return "Ios27Radii.xl"


def main() -> None:
    total = 0
    files = 0
    for p in sorted((ROOT / "lib/ui").rglob("*.dart")):
        if "ios27" in p.parts:
            continue
        text = p.read_text(encoding="utf-8")

        def radius_repl(m: re.Match) -> str:
            return f"Ios27Radii.radius({token(float(m.group(1)))})"

        new, n = re.subn(r"BorderRadius\.circular\(([0-9.]+)\)", radius_repl, text)

        # 只有 borderRadius 的空 BoxDecoration → squircle ShapeDecoration
        new = re.sub(
            r"(?m)^([ \t]*)(decoration:\s*)BoxDecoration\([ \t]*\n"
            r"([ \t]*)borderRadius:\s*Ios27Radii\.radius\((Ios27Radii\.\w+)\),[ \t]*\n"
            r"([ \t]*)\)",
            lambda m: (
                f"{m.group(1)}{m.group(2)}ShapeDecoration(\n"
                f"{m.group(3)}shape: Ios27Radii.shape({m.group(4)}),\n"
                f"{m.group(5)})"
            ),
            new,
        )

        if new == text:
            continue

        if "Ios27Radii." in new and IOS_IMPORT not in new:
            if re.search(r"^library;", new, re.M):
                new = re.sub(
                    r"(^library;[ \t]*\n)",
                    lambda mm: mm.group(1) + IOS_IMPORT,
                    new,
                    count=1,
                    flags=re.M,
                )
            else:
                new = IOS_IMPORT + new

        rel = p.relative_to(ROOT)
        dst = BACKUP / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_bytes(p.read_bytes())
        tmp = p.with_name(p.name + ".tmp")
        tmp.write_text(new, encoding="utf-8")
        os.replace(tmp, p)
        total += n
        files += 1
    print(f"normalized {total} radii in {files} files; backup at {BACKUP}")


if __name__ == "__main__":
    main()
