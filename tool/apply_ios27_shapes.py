"""把简单 `BoxDecoration(color + borderRadius)` 统一成连续曲率 `ShapeDecoration`。

只处理「纯色 + 圆角（+ 可去掉的 border）」的容器；含 gradient / image /
boxShadow / shape 的复杂装饰原样保留。改完由 `flutter analyze` 与真机截图验收。

用法：python tool/apply_ios27_shapes.py [--write]
"""

from pathlib import Path
import os
import re
import sys

ROOT = Path(r"D:/NovelApp")
BACKUP = Path(r"D:/_ios27_backup4")
IOS_IMPORT = "import 'package:moyue_reader/core/ios27.dart';\n"


def token(radius: float) -> str:
    if radius >= 100:
        return "Ios27Radii.pill"
    if radius <= 6:
        return "Ios27Radii.xs"
    if radius <= 10:
        return "Ios27Radii.sm"
    if radius <= 14:
        return "Ios27Radii.md"
    if radius <= 22:
        return "Ios27Radii.lg"
    return "Ios27Radii.xl"


def find_block(text: str, start: int) -> tuple[str, int]:
    i = text.index("(", start)
    depth = 0
    in_string = False
    quote = ""
    for j in range(i, len(text)):
        c = text[j]
        if in_string:
            if c == quote and (j == 0 or text[j - 1] != "\\"):
                in_string = False
            continue
        if c in "\"'":
            in_string = True
            quote = c
        elif c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return text[start : j + 1], j + 1
    return "", start


def drop_border(block: str) -> str:
    m = re.search(r"(?m)^([ \t]*)border:\s*Border\.all\(", block)
    if m is None:
        return block.replace("border: Border.all(color: AppColors.line),", "")
    open_idx = m.end() - 1
    depth = 0
    for j in range(open_idx, len(block)):
        c = block[j]
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                end = j + 1
                if end < len(block) and block[end] == ",":
                    end += 1
                if end < len(block) and block[end] == "\n":
                    end += 1
                return block[: m.start()] + block[end:]
    return block


def main() -> None:
    write = "--write" in sys.argv
    changed_files = 0
    converted = 0
    for p in sorted((ROOT / "lib/ui").rglob("*.dart")):
        if "ios27" in p.parts:
            continue
        text = p.read_text(encoding="utf-8")
        out = []
        cursor = 0
        n = 0
        for m in list(re.finditer(r"(?:const\s+)?BoxDecoration\(", text)):
            if m.start() < cursor:
                continue
            block, end = find_block(text, m.start())
            if not block:
                continue
            if any(k in block for k in ("gradient:", "image:", "boxShadow:", "shape:")):
                continue
            radius_match = re.search(
                r"borderRadius:\s*BorderRadius\.circular\(([0-9.]+)\),", block
            )
            if radius_match is None or "color:" not in block:
                continue
            new_block = drop_border(block)
            rm = re.search(
                r"borderRadius:\s*BorderRadius\.circular\(([0-9.]+)\),", new_block
            )
            new_block = (
                new_block[: rm.start()]
                + f"shape: Ios27Radii.shape({token(float(rm.group(1)))}),"
                + new_block[rm.end() :]
            )
            new_block = new_block.replace("BoxDecoration(", "ShapeDecoration(", 1)
            new_block = re.sub(r"^const\s+ShapeDecoration", "ShapeDecoration", new_block)
            out.append(text[cursor : m.start()])
            out.append(new_block)
            cursor = end
            n += 1
        if n == 0:
            continue
        out.append(text[cursor:])
        new_text = "".join(out)
        if "Ios27Radii." in new_text and IOS_IMPORT not in new_text:
            if re.search(r"^library;", new_text, re.M):
                new_text = re.sub(
                    r"(^library;[ \t]*\n)",
                    lambda mm: mm.group(1) + IOS_IMPORT,
                    new_text,
                    count=1,
                    flags=re.M,
                )
            else:
                new_text = IOS_IMPORT + new_text
        converted += n
        changed_files += 1
        if write:
            rel = p.relative_to(ROOT)
            dst = BACKUP / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(p.read_bytes())
            tmp = p.with_name(p.name + ".tmp")
            tmp.write_text(new_text, encoding="utf-8")
            os.replace(tmp, p)
    print(
        f"{'wrote' if write else 'dry-run'}: {converted} decorations "
        f"in {changed_files} files"
    )


if __name__ == "__main__":
    main()
