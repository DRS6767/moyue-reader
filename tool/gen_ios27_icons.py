"""生成 lib/ui/ios27/icons.dart。

把工程里全部 `Icons.*` 引用映射成 SF Symbol 风格的 CupertinoIcons 细线图标。
候选名会在 Flutter SDK 的 cupertino/icons.dart 里逐个校验，找不到的才回退到
原 Material 图标（保证编译通过），并在生成文件里留下注释。

用法：python tool/gen_ios27_icons.py
"""

from pathlib import Path
import re

ROOT = Path(r"D:/NovelApp")
SDK_ICONS = Path(
    r"D:/KazumiDev/flutter/packages/flutter/lib/src/cupertino/icons.dart"
)
OUT = ROOT / "lib/ui/ios27/icons.dart"

# 语义映射：原图标名 -> 优先候选（从细线 SF Symbol 风格里挑）
MAP = {
    "add_link_rounded": ["link", "link_circle", "add_circled"],
    "add_rounded": ["add", "plus", "add_circled"],
    "arrow_back_ios_new_rounded": ["chevron_back", "back", "left_chevron"],
    "arrow_back_rounded": ["back", "chevron_back", "left_chevron"],
    "arrow_downward_rounded": ["down_arrow", "chevron_down", "arrow_down"],
    "arrow_upward_rounded": ["up_arrow", "chevron_up"],
    "article_outlined": ["doc_text", "doc_plaintext", "doc"],
    "auto_stories": ["book", "book_solid"],
    "auto_stories_outlined": ["book", "book_solid"],
    "auto_stories_rounded": ["book", "book_solid"],
    "bookmark_border_rounded": ["bookmark", "bookmark_solid"],
    "broken_image_outlined": ["photo", "photo_on_rectangle", "photo_camera"],
    "check_circle_rounded": ["check_mark_circled", "checkmark_circle", "check_mark"],
    "check_rounded": ["check_mark", "checkmark"],
    "chevron_left_rounded": ["left_chevron", "chevron_back"],
    "chevron_right_rounded": ["right_chevron", "chevron_forward"],
    "circle_outlined": ["circle"],
    "cleaning_services_outlined": ["sparkles", "trash", "delete"],
    "close_rounded": ["xmark", "clear", "clear_thick"],
    "cloud_off_rounded": ["cloud", "cloud_bolt", "wifi_slash"],
    "collections_bookmark_rounded": ["collections", "bookmark", "tray_2"],
    "content_paste_rounded": ["doc_on_doc", "square_on_square", "doc"],
    "contrast_rounded": ["circle_lefthalf_fill", "circle_righthalf_fill", "circle"],
    "copy_rounded": ["doc_on_doc", "square_on_square", "doc"],
    "dark_mode_outlined": ["moon", "moon_circle", "moon_fill"],
    "delete_outline_rounded": ["delete", "trash", "bin_xmark"],
    "description_outlined": ["doc_text", "doc_plaintext", "doc"],
    "dns_outlined": ["circle_grid_3x3", "globe", "circle_grid_hex"],
    "download_for_offline_outlined": ["cloud_download", "arrow_down_doc", "download_circle"],
    "download_outlined": ["cloud_download", "arrow_down_doc", "download_circle"],
    "download_rounded": ["cloud_download", "arrow_down_doc", "download_circle"],
    "edit_note_rounded": ["create", "pencil", "square_and_pencil"],
    "error_outline_rounded": ["exclamationmark_circle", "exclamationmark_octagon", "info"],
    "expand_more_rounded": ["chevron_down", "chevron_compact_down"],
    "extension_outlined": ["app_badge", "square_grid_2x2", "circle_grid_3x3"],
    "favorite_border_rounded": ["heart"],
    "favorite_rounded": ["heart_fill", "heart_solid", "heart"],
    "file_upload_outlined": ["cloud_upload", "arrow_up_doc", "upload_circle"],
    "filter_alt_off_outlined": ["slider_horizontal_3", "line_horizontal_3_decrease", "slider_horizontal_below_rectangle"],
    "folder_open_rounded": ["folder_open", "folder"],
    "format_list_bulleted_rounded": ["list_bullet", "list_number"],
    "format_underline_rounded": ["textformat", "textformat_abc", "textformat_size"],
    "forward_10_rounded": ["goforward_10", "goforward", "forward"],
    "graphic_eq_rounded": ["waveform", "waveform_path", "chart_bar"],
    "grid_view_rounded": ["square_grid_2x2", "grid", "circle_grid_3x3"],
    "headphones_rounded": ["headphones"],
    "history_rounded": ["clock", "clock_solid"],
    "hourglass_bottom_rounded": ["hourglass", "hourglass_bottomhalf_fill", "timer"],
    "hub_outlined": ["circle_grid_3x3", "globe", "circle_grid_hex"],
    "image_outlined": ["photo", "photo_camera"],
    "image_rounded": ["photo", "photo_camera"],
    "info_outline_rounded": ["info", "info_circle"],
    "ios_share_rounded": ["share", "square_arrow_up", "share_up"],
    "javascript_rounded": ["chevron_left_slash_chevron_right", "curlybraces", "textformat_123"],
    "keyboard_arrow_down_rounded": ["chevron_down", "chevron_compact_down"],
    "keyboard_arrow_up_rounded": ["chevron_up", "chevron_compact_up"],
    "label_outline_rounded": ["tag", "tag_solid"],
    "library_books_outlined": ["books", "book", "collections"],
    "list_alt_rounded": ["list_bullet", "list_number", "list_bullet_below_rectangle"],
    "lock_outline_rounded": ["padlock", "padlock_solid"],
    "login_rounded": ["arrow_right_square", "square_arrow_right", "person"],
    "menu_book_outlined": ["book", "book_solid"],
    "menu_book_rounded": ["book", "book_solid"],
    "monitor_heart_outlined": ["waveform_path_ecg", "heart", "chart_bar"],
    "pause_rounded": ["pause", "pause_solid"],
    "person_add_alt_rounded": ["person_add", "person_add_solid"],
    "person_outline_rounded": ["person", "person_crop_circle"],
    "person_rounded": ["person_solid", "person_fill"],
    "photo_library_outlined": ["photo_on_rectangle", "photo", "collections"],
    "play_arrow_rounded": ["play_arrow", "play", "play_arrow_solid"],
    "public_rounded": ["globe"],
    "record_voice_over_rounded": ["mic", "mic_solid"],
    "refresh_rounded": ["refresh", "refresh_thin"],
    "remove_rounded": ["minus", "minus_circled"],
    "replay_10_rounded": ["gobackward_10", "gobackward", "backward"],
    "schedule_rounded": ["clock", "time", "timer"],
    "search_off_rounded": ["search", "search_circle", "xmark"],
    "search_rounded": ["search"],
    "skip_next_rounded": ["forward_end", "forward_end_alt", "forward"],
    "skip_previous_rounded": ["backward_end", "backward_end_alt", "backward"],
    "smartphone_rounded": ["device_phone_portrait", "iphone", "phone"],
    "stop_circle_outlined": ["stop_circle", "stop"],
    "stop_rounded": ["stop", "stop_fill"],
    "storefront_outlined": ["bag", "bag_fill", "cart"],
    "swap_horiz_rounded": ["arrow_left_arrow_right", "arrow_swap", "shuffle"],
    "swap_vert_rounded": ["arrow_up_arrow_down", "arrow_swap", "shuffle"],
    "sync_rounded": ["arrow_2_circlepath", "arrow_clockwise", "refresh"],
    "text_fields_rounded": ["textformat_size", "textformat", "textformat_abc"],
    "timer_outlined": ["timer", "stopwatch"],
    "travel_explore_rounded": ["globe", "map", "location"],
    "tune_rounded": ["slider_horizontal_3", "settings", "gear"],
    "undo_rounded": ["arrow_uturn_left", "arrow_counterclockwise", "arrow_clockwise_circle"],
    "visibility_off_outlined": ["eye_slash", "eye_slash_fill", "eye"],
    "visibility_outlined": ["eye", "eye_solid"],
    "volume_up_rounded": ["volume_up", "speaker_3", "speaker_3_fill"],
    "vpn_key_outlined": ["key", "padlock", "lock"],
    "vpn_key_rounded": ["key", "padlock", "lock"],
    "wifi_off_rounded": ["wifi_slash", "wifi", "wifi_exclamationmark"],
    "wifi_tethering_rounded": ["wifi", "antenna_radiowaves_left_right", "dot_radiowaves_right"],
}


def main() -> None:
    sdk_names = set(
        re.findall(
            r"static const IconData (\w+)",
            SDK_ICONS.read_text(encoding="utf-8"),
        )
    )
    used = set()
    for p in (ROOT / "lib").rglob("*.dart"):
        if "ios27" in p.parts:
            continue
        used.update(re.findall(r"\bIcons\.(\w+)", p.read_text(encoding="utf-8")))

    missing = sorted(used - set(MAP))
    if missing:
        raise SystemExit(f"未映射的图标: {missing}")

    lines = [
        "// 由 tool/gen_ios27_icons.py 生成，勿手工逐条编辑。",
        "",
        "/// iOS 27 系统图标层：细线、统一笔触、几何清晰。",
        "///",
        "/// 全部映射到 Flutter SDK 内置的 SF Symbol 风格 CupertinoIcons；",
        "/// 工程里仍沿用原来的语义名，但统一改成 `IosIcons.xxx`，",
        "/// 这样应用图标风格只有一处事实来源，且安卓端不需要任何 iOS 私有控件。",
        "library;",
        "",
        "import 'package:flutter/cupertino.dart' as cupertino;",
        "import 'package:flutter/material.dart';",
        "",
        "class IosIcons {",
        "  const IosIcons._();",
        "",
    ]
    fallbacks = []
    for name in sorted(used):
        hit = next((c for c in MAP[name] if c in sdk_names), None)
        if hit:
            lines.append(
                f"  static const IconData {name} = cupertino.CupertinoIcons.{hit};"
            )
        else:
            fallbacks.append(name)
            lines.append(
                f"  // 回退：SDK 无对应细线符号，保留原 Material 图标\n"
                f"  static const IconData {name} = Icons.{name};"
            )
    lines += [
        "}",
        "",
        "/// 统一笔画视觉：默认 20pt、继承图标主题色，不做夸张尺寸与投影。",
        "class IosIcon extends StatelessWidget {",
        "  final IconData icon;",
        "  final double size;",
        "  final Color? color;",
        "",
        "  const IosIcon(this.icon, {super.key, this.size = 20, this.color});",
        "",
        "  @override",
        "  Widget build(BuildContext context) => Icon(",
        "    icon,",
        "    size: size,",
        "    color: color ?? IconTheme.of(context).color,",
        "  );",
        "}",
        "",
    ]
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text("\n".join(lines), encoding="utf-8")
    print(f"generated {OUT} | {len(used)} icons | fallbacks: {fallbacks}")


if __name__ == "__main__":
    main()
