#version 460 core
// 顶部渐进模糊：1.34.156 原版两趟可分离高斯。
//
// 每趟：中心 1 点 + 正负方向各 9 个采样点，步距固定 6px（物理像素），
// 覆盖 ±54px；权重由 Dart 按 (sigma, dpr) 预计算成 uW1..uW9。
// 横向趟只做模糊；纵向趟做模糊并按带高 0.42 → 1.0 乘 alpha 渐隐。
//
// 注意：这一版由 Dart 用 ImageFilter.compose(outer: 纵向, inner: 横向)
// 串起两趟——这是 1.34.156 的原始做法，用于和旧版行为完全对齐。
//
// 【坐标空间】`uSize` 由引擎注入为输入纹理物理尺寸，`FlutterFragCoord()`
// 左上角为原点。Flutter 3.45+ 已统一 GLES 输出纹理方向并定义
// `IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED`，只在更旧的 GLES 上翻 y。

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;      // 0,1 输入纹理尺寸（物理像素，引擎注入）
uniform float uBand;     // 2 模糊带高度（物理像素）
uniform float uW1;       // 3..11 正负 k*6px 采样点的归一化权重
uniform float uW2;
uniform float uW3;
uniform float uW4;
uniform float uW5;
uniform float uW6;
uniform float uW7;
uniform float uW8;
uniform float uW9;
uniform float uInvW;     // 12 总权重倒数
uniform float uVertical; // 13 1 = 纵向趟（带渐隐），0 = 横向趟
uniform float uShift;    // 14 纵向趟渐隐向上偏移（物理像素），采样坐标不偏移
uniform sampler2D uInput; // sampler 0

out vec4 fragColor;

const float kStep = 6.0;
const float kStartFraction = 0.42;
const float kEndFraction = 1.0;

vec4 tapAt(vec2 coord, vec2 invSize) {
    // ImageFilter.compose 的中间快照由 Impeller 默认向四周扩 1 个物理像素
    // （coverage_expansion=1）再录到纹理里，这圈边是透明的，且 uSize 把
    // 它也算进去了。clamp 到 0..1 会把顶部/边缘的越界采样全夹到那行透明
    // padding 上，纵向模糊近一半权重混入透明，顶部就变透明了。
    // 这里夹到「去掉 1px padding + 半个像素中心」的有效内容区。
    vec2 inset = min(1.5 * invSize, vec2(0.45));
    vec2 uv = clamp(coord * invSize, inset, vec2(1.0) - inset);
#if defined(IMPELLER_TARGET_OPENGLES) && !defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)
    // 仅兼容 Flutter <= 3.44 的旧 GLES 输入纹理方向；3.45+ 已在上面的宏
    // 条件中跳过这里，不能再手工翻转。
    uv.y = 1.0 - uv.y;
#endif
    return texture(uInput, uv);
}

void main() {
    vec2 coord = FlutterFragCoord().xy;
    // 只把「渐隐曲线」上移一点：顶部更早到满模糊、底部更早收成透明。
    // 采样坐标保持不动，模糊里的内容才和页面实际内容逐像素对齐；
    // 之前连同采样一起上移，会把模糊内容整体显示得偏上。
    vec2 fadeCoord = coord;
    if (uVertical > 0.5) fadeCoord.y += uShift;
    vec2 invSize = 1.0 / max(uSize, vec2(1.0));
    vec2 axis = uVertical > 0.5 ? vec2(0.0, 1.0) : vec2(1.0, 0.0);

    vec4 sum = tapAt(coord, invSize);
    sum += (tapAt(coord + axis * kStep, invSize) +
            tapAt(coord - axis * kStep, invSize)) * uW1;
    sum += (tapAt(coord + axis * (kStep * 2.0), invSize) +
            tapAt(coord - axis * (kStep * 2.0), invSize)) * uW2;
    sum += (tapAt(coord + axis * (kStep * 3.0), invSize) +
            tapAt(coord - axis * (kStep * 3.0), invSize)) * uW3;
    sum += (tapAt(coord + axis * (kStep * 4.0), invSize) +
            tapAt(coord - axis * (kStep * 4.0), invSize)) * uW4;
    sum += (tapAt(coord + axis * (kStep * 5.0), invSize) +
            tapAt(coord - axis * (kStep * 5.0), invSize)) * uW5;
    sum += (tapAt(coord + axis * (kStep * 6.0), invSize) +
            tapAt(coord - axis * (kStep * 6.0), invSize)) * uW6;
    sum += (tapAt(coord + axis * (kStep * 7.0), invSize) +
            tapAt(coord - axis * (kStep * 7.0), invSize)) * uW7;
    sum += (tapAt(coord + axis * (kStep * 8.0), invSize) +
            tapAt(coord - axis * (kStep * 8.0), invSize)) * uW8;
    sum += (tapAt(coord + axis * (kStep * 9.0), invSize) +
            tapAt(coord - axis * (kStep * 9.0), invSize)) * uW9;

    vec4 blurred = sum * uInvW;

    if (uVertical > 0.5) {
        float t = clamp(
            (fadeCoord.y / max(uBand, 1.0) - kStartFraction) /
                (kEndFraction - kStartFraction),
            0.0,
            1.0);
        float fade = 1.0 - smoothstep(0.0, 1.0, t);
        blurred *= fade;
    }

    fragColor = blurred;
}