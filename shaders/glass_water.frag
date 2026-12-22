#version 460 core

// 水膜折射：把「一层已经画好的图标」按凸透镜的方式重新采样。
//
// 与 glass_lens.frag / glass_realtime.frag 的区别在**采样源与坐标系**：
//   · glass_realtime.frag 供 `ImageFilter.shader` 用，采样源由引擎注入，坐标
//     原点由引擎决定 —— 实测原点不等于玻璃组件的左上角，玻璃里显示的内容
//     会整体错位（用户的截图：透过水滴看到的是选中项上方那一格）。
//   · 这里供 `Paint..shader` 用：采样源是 Dart 侧显式传入的一张图（Dock 图标层
//     的抓图），而 fragCoord 是画布局部逻辑坐标，两者都由我们算，没有引擎
//     插入的偏移，所以像素级对齐。
//
// 三件事叠在一起才像「隔着水看」：
//   ① 内部放大（uDepth）：不只是边缘弯，中间也把图标放大一点；
//   ② 边缘弯折（uHeight/uAmount）：一圈水膜，越贴边折得越狠；
//   ③ 7 通道色散（uChromatic）：四角出现彩虹，只在按住时开。
//
// uniform 顺序即 setFloat 的槽位顺序，改顺序必须同步 Dart 侧
// （lib/ui/glass/glass_dock.dart 的 DockLensPainter）。

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;         // 0,1   组件局部逻辑尺寸
uniform vec2 uCenter;       // 2,3   组件中心在内容坐标系里的位置（逻辑）
uniform vec2 uWarp;         // 4,5   局部 → 内容的缩放（外层 Transform.scale）
uniform vec2 uContentSize;  // 6,7   内容图的像素尺寸
uniform vec4 uRadii;        // 8..11 四角半径（逻辑）TL / TR / BR / BL
uniform float uHeight;      // 12    折射高度（逻辑）
uniform float uAmount;      // 13    折射位移（逻辑，负 = 向内）
uniform float uDepth;       // 14    内部放大倍率
uniform float uChromatic;   // 15    色散强度（0 = 关）
uniform float uScale;       // 16    逻辑 → 内容像素的倍率（dpr）

uniform sampler2D uContent; // sampler 0

out vec4 fragColor;

float radiusAt(vec2 coord, vec4 radii) {
    if (coord.x >= 0.0) {
        if (coord.y <= 0.0) return radii.y;
        else return radii.z;
    } else {
        if (coord.y <= 0.0) return radii.x;
        else return radii.w;
    }
}

float sdRoundedRect(vec2 coord, vec2 halfSize, float radius) {
    vec2 cornerCoord = abs(coord) - (halfSize - vec2(radius));
    float outside = length(max(cornerCoord, 0.0)) - radius;
    float inside = min(max(cornerCoord.x, cornerCoord.y), 0.0);
    return outside + inside;
}

vec2 gradSdRoundedRect(vec2 coord, vec2 halfSize, float radius) {
    vec2 cornerCoord = abs(coord) - (halfSize - vec2(radius));
    if (cornerCoord.x >= 0.0 || cornerCoord.y >= 0.0) {
        return sign(coord) * normalize(max(cornerCoord, 0.0) + vec2(1e-6));
    }
    float gradX = step(cornerCoord.y, cornerCoord.x);
    return sign(coord) * vec2(gradX, 1.0 - gradX);
}

float circleMap(float x) {
    return 1.0 - sqrt(max(0.0, 1.0 - x * x));
}

vec4 sampleDock(vec2 dockCoord) {
    // uv 不翻：Impeller 上传 `ui.Image` 后 (0,0) 已是左上角，再翻一次就上下颠倒。
    // 原版只在 `IMPELLER_TARGET_OPENGLES` 下翻，那是 GL 纹理原点在左下的补丁；
    // 当前 Android 后端不是 GLES，走不到那个分支，实测无需翻转。
    vec2 uv = (dockCoord * uScale) / uContentSize;
    return texture(uContent, clamp(uv, vec2(0.0), vec2(1.0)));
}

void main() {
    vec2 coord = FlutterFragCoord().xy;
    vec2 halfSize = uSize * 0.5;
    vec2 centered = coord - halfSize;
    float radius = min(radiusAt(centered, uRadii), min(halfSize.x, halfSize.y));

    float sd = sdRoundedRect(centered, halfSize, radius);
    if (sd >= 0.0) {
        // 轮廓外（正常情况下已被 ClipPath 裁掉）。
        fragColor = vec4(0.0);
        return;
    }
    sd = min(sd, 0.0);

    // ① 内部放大：以中心为原点收缩采样坐标，等于把图标放大 1/(1-uDepth)。
    vec2 local = coord;
    if (uDepth != 0.0) {
        local = halfSize + centered * (1.0 - uDepth);
    }

    // ② 边缘弯折：水膜厚 uHeight，越贴边位移越大。
    float band = (uHeight > 0.0) ? (1.0 - (-sd) / uHeight) : 0.0;
    vec2 disp = vec2(0.0);
    if (band > 0.0) {
        float d = circleMap(clamp(band, 0.0, 1.0)) * uAmount;
        float gradRadius = min(radius * 1.5, min(halfSize.x, halfSize.y));
        disp = d * normalize(gradSdRoundedRect(centered, halfSize, gradRadius));
        local += disp;
    }

    // 局部坐标 → 内容坐标（补偿外层 Transform.scale）。
    vec2 dockCoord = uCenter + (local - halfSize) * uWarp;

    if (uChromatic <= 0.0) {
        fragColor = sampleDock(dockCoord);
        return;
    }

    // ③ 色散：四角极值、边中为零，朝 45° 象限铺开 7 个采样。
    float intensity =
        uChromatic * ((centered.x * centered.y) / (halfSize.x * halfSize.y));
    vec2 spread = (disp * uWarp) * intensity;

    vec4 color = vec4(0.0);

    vec4 red = sampleDock(dockCoord + spread);
    color.r += red.r / 3.5;
    color.a += red.a / 7.0;

    vec4 orange = sampleDock(dockCoord + spread * (2.0 / 3.0));
    color.r += orange.r / 3.5;
    color.g += orange.g / 7.0;
    color.a += orange.a / 7.0;

    vec4 yellow = sampleDock(dockCoord + spread * (1.0 / 3.0));
    color.r += yellow.r / 3.5;
    color.g += yellow.g / 3.5;
    color.a += yellow.a / 7.0;

    vec4 green = sampleDock(dockCoord);
    color.g += green.g / 3.5;
    color.a += green.a / 7.0;

    vec4 cyan = sampleDock(dockCoord - spread * (1.0 / 3.0));
    color.g += cyan.g / 3.5;
    color.b += cyan.b / 3.0;
    color.a += cyan.a / 7.0;

    vec4 blue = sampleDock(dockCoord - spread * (2.0 / 3.0));
    color.b += blue.b / 3.0;
    color.a += blue.a / 7.0;

    vec4 purple = sampleDock(dockCoord - spread);
    color.r += purple.r / 7.0;
    color.b += purple.b / 3.0;
    color.a += purple.a / 7.0;

    fragColor = color;
}