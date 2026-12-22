"""清理旧式装饰边框，并把旧圆角 shape 换成 iOS 27 连续曲率。

- 去掉 `border: Border.all(color: AppColors.line)`（用户明确要求避免装饰性描边）
- `RoundedRectangleBorder` → `Ios27Radii.shape(...)`（连续曲率）
- 需要的文件补 `package:moyue_reader/core/ios27.dart` import
- 原子写 + 备份到 D:/_ios27_backup2/

用法：python tool/apply_ios27_surfaces.py
"""

from pathlib import Path
import os
import re

ROOT = Path(r"D:/NovelApp")
BACKUP = Path(r"D:/_ios27_backup2")
IOS_IMPORT = "import 'package:moyue_reader/core/ios27.dart';\n"


def radius_token(value: float) -> str:
    if value >= 100:
        return "Ios27Radii.pill"
    if value <= 10:
        return "Ios27Radii.sm"
    if value <= 14:
        return "Ios27Radii.md"
    if value <= 22:
        return "Ios27Radii.lg"
    return "Ios27Radii.xl"


def main() -> None:
    borders = 0
    shapes = 0
    files = 0
    for p in sorted((ROOT / "lib/ui").rglob("*.dart")):
        if "ios27" in p.parts:
            continue
        text = p.read_text(encoding="utf-8")
        new = text

        new, n_border = re.subn(
            r"^[ \t]*border: Border\.all\(color: AppColors\.line\),[ \t]*\n",
            "",
            new,
            flags=re.M,
        )
        borders += n_border

        def shape_match(m: re.Match) -> str:
            return f"shape: Ios27Radii.shape({radius_token(float(m.group(1)))}),"

        new, n_shape = re.subn(
            r"shape:\s*(?:const\s+)?RoundedRectangleBorder\(\s*"
            r"borderRadius:\s*BorderRadius\.circular\(([0-9.]+)\),\s*\),",
            shape_match,
            new,
            flags=re.S,
        )
        shapes += n_shape

        new, n_top = re.subn(
            r"shape:\s*(?:const\s+)?RoundedRectangleBorder\(\s*"
            r"borderRadius:\s*BorderRadius\.vertical\(top:\s*Radius\.circular\("
            r"[0-9.]+\)\),\s*\),",
            "shape: Ios27Radii.shape(Ios27Radii.xl, topOnly: true),",
            new,
            flags=re.S,
        )
        shapes += n_top

        if "Ios27Radii." in new and IOS_IMPORT not in new:
            if re.search(r"^library;", new, re.M):
                new = re.sub(
                    r"(^library;[ \t]*\n)",
                    lambda m: m.group(1) + IOS_IMPORT,
                    new,
                    count=1,
                    flags=re.M,
                )
            else:
                new = IOS_IMPORT + new

        if new == text:
            continue
        rel = p.relative_to(ROOT)
        dst = BACKUP / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_bytes(p.read_bytes())
        tmp = p.with_name(p.name + ".tmp")
        tmp.write_text(new, encoding="utf-8")
        os.replace(tmp, p)
        files += 1

    print(
        f"changed {files} files | removed {borders} borders | "
        f"converted {shapes} shapes | backup at {BACKUP}"
    )


if __name__ == "__main__":
    main()
