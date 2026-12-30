#!/usr/bin/env python3
"""耄耋阅读：离线质量门禁（发布前最低验收）。

只使用 Python 标准库调用项目自己的 Dart/Rust 检查，不访问书源站。
阶段：
  1. preflight：版本号、书源包、预编译源库、arm64 原生库基础校验；
  2. rust：运行 hanmap_rs 的单元测试（--locked，确保 Cargo.lock 不变）；
  3. flutter：运行关键源库/回退链测试（默认），或 --full 跑全部 Flutter 测试。

可靠性约定（第二轮加固）：
  - 每个子阶段（rust / flutter）都有硬超时（--timeout，默认 900s，也可用环境变量
    NOVELAPP_STAGE_TIMEOUT 覆盖）；超时后终止整棵子进程树并记 exit=124，门禁返回非 0。
  - --json-out 在正常、失败、超时、内部异常路径都会落盘（main() 的 try/finally）。

本脚本不能替代真机冒烟、APK 签名校验或真实书源站巡检。
"""
from __future__ import annotations

import argparse
import json
import math
import os
import re
import shutil
import signal
import struct
import subprocess
import sys
import time
import traceback
from pathlib import Path
from typing import Any

for _stream in (sys.stdout, sys.stderr):
    if hasattr(_stream, "reconfigure"):
        _stream.reconfigure(encoding="utf-8", errors="replace")

SOURCE_PACKS = (
    "sources",
    "sources_extra",
    "sources_live",
    "sources_pool",
    "sources_fresh",
    "sources_pack",
)

# 与 tool/build_sources_bin.dart 的打包顺序一致；默认只跑稳定、纯本地的关键门禁。
CRITICAL_TESTS = (
    "test/han_native_test.dart",
    "test/toc_fallback_test.dart",
    "test/toc_classify_native_test.dart",
    "test/parse_native_test.dart",
    "test/sources_pack_test.dart",
    "test/acg_source_pack_test.dart",
    "test/paid_source_pack_test.dart",
    "test/team_source_pack_test.dart",
    "test/round3_source_pack_test.dart",
)

SO_REL = "android/app/src/main/jniLibs/arm64-v8a/libhanmap.so"
EM_AARCH64 = 183

DEFAULT_STAGE_TIMEOUT = 900.0
EXIT_TIMEOUT = 124
EXIT_LAUNCH_FAILED = 127


def _text(path: Path) -> str:
    return path.read_text(encoding="utf-8", errors="replace")


def _preflight(root: Path) -> tuple[list[str], list[str]]:
    notes: list[str] = []
    errors: list[str] = []

    # ---- 版本号：三处必须一致；local.properties 在 CI 中是可选的 ----
    pubspec = root / "pubspec.yaml"
    version_dart = root / "lib/core/version.dart"
    local_props = root / "android/local.properties"
    pub_match = None
    if not pubspec.is_file():
        errors.append(f"缺少 {pubspec}")
    else:
        pub_match = re.search(
            r"(?m)^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$", _text(pubspec)
        )
        if not pub_match:
            errors.append("pubspec.yaml 的 version 不是 x.y.z+build 格式")
    if not version_dart.is_file():
        errors.append(f"缺少 {version_dart}")
    else:
        dart_match = re.search(
            r"kAppVersion\s*=\s*['\"]([^'\"]+)['\"]", _text(version_dart)
        )
        if not dart_match:
            errors.append("lib/core/version.dart 未找到 kAppVersion")
        elif pub_match and dart_match.group(1) != pub_match.group(1):
            errors.append(
                f"版本名不一致：pubspec={pub_match.group(1)} version.dart={dart_match.group(1)}"
            )
    if local_props.is_file():
        props = _text(local_props)
        name = re.search(r"(?m)^flutter\.versionName=(.+?)\s*$", props)
        code = re.search(r"(?m)^flutter\.versionCode=(\d+)\s*$", props)
        if not pub_match:
            pass
        elif not name or not code:
            errors.append("android/local.properties 缺少 flutter.versionName/versionCode")
        elif name.group(1) != pub_match.group(1) or code.group(1) != pub_match.group(2):
            errors.append(
                "android/local.properties 版本不一致："
                f"{name.group(1)}+{code.group(1)} != {pub_match.group(1)}+{pub_match.group(2)}"
            )
    if pub_match and not errors:
        notes.append(f"版本一致：{pub_match.group(1)}+{pub_match.group(2)}")

    # ---- 六个作者书源包：都必须是合法非空数组，URL 非空 ----
    total = enabled = 0
    for pack in SOURCE_PACKS:
        path = root / f"assets/{pack}.json"
        if not path.is_file():
            errors.append(f"缺少书源包 assets/{pack}.json")
            continue
        try:
            data = json.loads(_text(path))
        except Exception as exc:  # noqa: BLE001 - 报告具体 JSON 错误
            errors.append(f"assets/{pack}.json 解析失败：{exc}")
            continue
        if not isinstance(data, list) or not data:
            errors.append(f"assets/{pack}.json 不是非空数组")
            continue
        bad = sum(
            1
            for item in data
            if not isinstance(item, dict) or not str(item.get("bookSourceUrl", "")).strip()
        )
        if bad:
            errors.append(f"assets/{pack}.json 有 {bad} 条缺少 bookSourceUrl")
        else:
            total += len(data)
            enabled += sum(1 for item in data if item.get("enabled") is True)
    if not errors:
        notes.append(f"书源包 {len(SOURCE_PACKS)} 个可解析：{total} 条，其中 enabled={enabled}")

    # ---- 预编译书源库与 arm64 原生库存在性/格式 ----
    source_bin = root / "assets/sources_bin.bin"
    if not source_bin.is_file() or source_bin.stat().st_size == 0:
        errors.append("assets/sources_bin.bin 缺失或为空")
    else:
        notes.append(f"sources_bin.bin：{source_bin.stat().st_size} bytes")
    native = root / SO_REL
    if not native.is_file():
        errors.append(f"缺少 {SO_REL}")
    else:
        head = native.read_bytes()[:20]
        if (
            len(head) < 20
            or head[:4] != b"\x7fELF"
            or head[4] != 2
            or head[5] != 1
            or struct.unpack_from("<H", head, 0x12)[0] != EM_AARCH64
        ):
            errors.append(f"{SO_REL} 不是 64 位小端 AArch64 ELF")
        else:
            notes.append(f"原生库 ELF64/AArch64：{native.stat().st_size} bytes")
    return notes, errors


def _wrap_batch(argv: list[str]) -> list[str]:
    if os.name == "nt" and Path(argv[0]).suffix.lower() in {".bat", ".cmd"}:
        comspec = os.environ.get("COMSPEC", "cmd.exe")
        return [comspec, "/d", "/s", "/c", subprocess.list2cmdline(argv)]
    return argv


def _resolve(root: Path, value: str) -> str | None:
    candidate = Path(value)
    if candidate.is_file():
        return str(candidate.resolve())
    if candidate.parent != Path(".") or candidate.is_absolute():
        return str(candidate.resolve()) if candidate.is_file() else None
    return shutil.which(value)


def _positive_float(value: str) -> float:
    try:
        number = float(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError(f"不是数字：{value!r}") from exc
    if not math.isfinite(number) or number <= 0:
        raise argparse.ArgumentTypeError(f"必须是有限正数（秒）：{value!r}")
    return number


def _default_timeout() -> float:
    raw = os.environ.get("NOVELAPP_STAGE_TIMEOUT", "").strip()
    if not raw:
        return DEFAULT_STAGE_TIMEOUT
    try:
        return _positive_float(raw)
    except argparse.ArgumentTypeError:
        print(
            f"忽略非法的 NOVELAPP_STAGE_TIMEOUT={raw!r}，改用默认 {DEFAULT_STAGE_TIMEOUT:g}s",
            file=sys.stderr,
            flush=True,
        )
        return DEFAULT_STAGE_TIMEOUT


def _kill_tree(proc: subprocess.Popen[Any]) -> None:
    """尽力终止 proc 及其整棵进程树（Windows 用 taskkill /T，POSIX 用 killpg）。"""
    if os.name == "nt":
        try:
            subprocess.run(
                ["taskkill", "/F", "/T", "/PID", str(proc.pid)],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
                timeout=30,
            )
        except (OSError, subprocess.SubprocessError):
            pass
    else:
        try:
            os.killpg(os.getpgid(proc.pid), signal.SIGKILL)
        except OSError:
            pass
    # 兜底：即使 taskkill / killpg 不可用，也直接终止直接子进程。
    try:
        proc.kill()
    except OSError:
        pass


def _reap(proc: subprocess.Popen[Any]) -> None:
    try:
        proc.wait(timeout=15)
    except subprocess.TimeoutExpired:
        pass


def _run(argv: list[str], cwd: Path, timeout: float | None = None) -> int:
    print("$ " + " ".join(argv), flush=True)
    kwargs: dict[str, Any] = {"cwd": str(cwd)}
    if os.name == "nt":
        # 单独进程组：父进程被 Ctrl+C 时由下面的 except BaseException 统一清理整棵树。
        kwargs["creationflags"] = getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
    else:
        kwargs["start_new_session"] = True
    try:
        proc = subprocess.Popen(_wrap_batch(argv), **kwargs)
    except OSError as exc:
        print(f"启动失败：{exc}", file=sys.stderr, flush=True)
        return EXIT_LAUNCH_FAILED
    try:
        return proc.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        print(f"超时({timeout:g}s)被终止：{argv[0]}", file=sys.stderr, flush=True)
        _kill_tree(proc)
        _reap(proc)
        return EXIT_TIMEOUT
    except BaseException:
        # Ctrl+C / SystemExit 等：不要留下孤儿进程。
        _kill_tree(proc)
        _reap(proc)
        raise


def _write_json(path_text: str, report: dict[str, Any]) -> bool:
    """把报告写入 --json-out（先写同目录临时文件再原子替换）；未指定路径视为成功。"""
    if not path_text:
        return True
    out = Path(path_text)
    tmp = out.with_name(out.name + ".tmp")
    try:
        out.parent.mkdir(parents=True, exist_ok=True)
        tmp.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        os.replace(tmp, out)
        return True
    except Exception as exc:  # noqa: BLE001 - 写报告失败不能再抛，否则 finally 失效
        try:
            tmp.unlink(missing_ok=True)
        except OSError:
            pass
        print(f"[FAIL] 写 JSON 报告失败：{out}：{exc}", file=sys.stderr, flush=True)
        return False


def _run_gate(args: argparse.Namespace, root: Path, report: dict[str, Any]) -> int:
    started = time.time()
    notes, errors = _preflight(root)
    for line in notes:
        print("  [OK] " + line)
    for line in errors:
        print("  [FAIL] " + line, file=sys.stderr)
    preflight_ok = not errors
    report["steps"].append(
        {
            "name": "preflight",
            "status": "passed" if preflight_ok else "failed",
            "seconds": round(time.time() - started, 2),
            "errors": errors,
        }
    )
    if not preflight_ok:
        report["ok"] = False
        return 1

    rust_mode = "skip" if args.skip_rust else args.rust_mode
    if rust_mode != "skip":
        started = time.time()
        cargo = _resolve(root, args.cargo)
        if not cargo:
            status, detail = "failed", f"找不到 cargo：{args.cargo}"
            print("[FAIL] " + detail, file=sys.stderr)
        else:
            cargo_cmd = "test" if rust_mode == "test" else "check"
            argv = [cargo, cargo_cmd]
            if rust_mode == "check":
                argv.append("--tests")
            argv += ["--manifest-path", str(root / "tool/hanmap_rs/Cargo.toml"), "--locked", "--quiet"]
            rust_target = args.rust_target.strip()
            if rust_target:
                argv += ["--target", rust_target]
            if args.rust_offline:
                argv.append("--offline")
            code = _run(argv, root, timeout=args.timeout)
            target_note = f" target={rust_target}" if rust_target else ""
            status, detail = ("passed" if code == 0 else "failed"), f"exit={code}{target_note}"
        report["steps"].append(
            {"name": f"rust-{rust_mode}", "status": status, "seconds": round(time.time() - started, 2), "detail": detail}
        )

    if not args.skip_flutter:
        started = time.time()
        flutter = _resolve(root, args.flutter)
        if not flutter:
            status, detail = "failed", f"找不到 flutter：{args.flutter}"
            print("[FAIL] " + detail, file=sys.stderr)
        else:
            argv = [flutter, "test", "--no-pub", "-r", "compact"]
            if not args.full:
                missing = [t for t in CRITICAL_TESTS if not (root / t).is_file()]
                if missing:
                    status, detail = "failed", "缺少关键测试：" + ", ".join(missing)
                    print("[FAIL] " + detail, file=sys.stderr)
                else:
                    argv.extend(CRITICAL_TESTS)
                    code = _run(argv, root, timeout=args.timeout)
                    status, detail = ("passed" if code == 0 else "failed"), f"exit={code}"
            else:
                code = _run(argv, root, timeout=args.timeout)
                status, detail = ("passed" if code == 0 else "failed"), f"exit={code}"
        report["steps"].append(
            {"name": "flutter", "status": status, "seconds": round(time.time() - started, 2), "detail": detail}
        )

    ok = all(step["status"] == "passed" for step in report["steps"])
    report["ok"] = ok
    return 0 if ok else 1


def main() -> int:
    parser = argparse.ArgumentParser(description="耄耋阅读离线质量门禁")
    parser.add_argument("--root", default=str(Path(__file__).resolve().parents[1]))
    parser.add_argument("--flutter", default=os.environ.get("FLUTTER", "flutter"))
    parser.add_argument("--cargo", default=os.environ.get("CARGO", "cargo"))
    parser.add_argument(
        "--rust-mode",
        choices=("test", "check", "skip"),
        default=os.environ.get("NOVELAPP_RUST_MODE", "test"),
        help="test=链接并跑单测；check=只编译检查（无 MSVC 的机器用）；skip=不检查",
    )
    parser.add_argument("--skip-rust", action="store_true")
    parser.add_argument("--skip-flutter", action="store_true")
    parser.add_argument("--rust-offline", action="store_true")
    parser.add_argument(
        "--rust-target",
        default=os.environ.get("NOVELAPP_RUST_TARGET", ""),
        help="Rust 目标三元组；留空用主机默认（无 MSVC 的本机可用 x86_64-pc-windows-gnu）",
    )
    parser.add_argument("--full", action="store_true", help="跑全部 Flutter 测试（更慢）")
    parser.add_argument("--json-out", default="", help="JSON 报告输出路径；正常/失败/超时/异常都会写")
    parser.add_argument(
        "--timeout",
        type=_positive_float,
        default=_default_timeout(),
        help="每个子阶段（rust / flutter）的硬超时秒数，默认 900；可用 NOVELAPP_STAGE_TIMEOUT 覆盖",
    )
    args = parser.parse_args()

    root = Path(args.root).resolve()
    print(f"== 质量门禁：{root} ==", flush=True)
    report: dict[str, Any] = {
        "root": str(root),
        "steps": [],
        "started_at": int(time.time()),
        "timeout_seconds": args.timeout,
    }
    exit_code = 1
    try:
        exit_code = _run_gate(args, root, report)
    except Exception as exc:  # noqa: BLE001 - 任何内部异常都要落盘报告并以非 0 收尾
        traceback.print_exc()
        report["error"] = f"{type(exc).__name__}: {exc}"
        print(f"[FAIL] 质量门禁内部异常：{report['error']}", file=sys.stderr, flush=True)
        exit_code = 1
    except BaseException as exc:
        # KeyboardInterrupt / SystemExit：先记录错误，finally 写报告，再把异常继续抛出。
        report["error"] = f"{type(exc).__name__}: {exc}"
        exit_code = 130 if isinstance(exc, KeyboardInterrupt) else 1
        raise
    finally:
        report["finished_at"] = int(time.time())
        report["ok"] = exit_code == 0 and "error" not in report
        written = _write_json(args.json_out, report)
        if not written:
            exit_code = exit_code or 1
        passed = report["ok"] and written
        print("== 结果：" + ("通过" if passed else "未通过") + " ==", flush=True)
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
