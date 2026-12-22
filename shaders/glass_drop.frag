#version 460 core

// 水膜的第二层：把水滴**底下的页面内容**按同一套透镜数学折进来。
//
// 为什么需要两个着色器：
//   · `glass_water.frag` 采样的是 Dart 侧显式传入的**图标层抓图**（透明底），
//     负责图标被放大、向内弯折、四角色散；
//   · 这个采样的是引擎每帧注入的 backdrop（整帧画面），负责页面内容与容器
//     玻璃被同样地折弯。两层叠起来，水滴里同时有「图标在折」和「内容在折」。
//
// 坐标系：`ImageFilter.shader` 下 `FlutterFragCoord()` 是整块 backdrop 的
// **物理像素**坐标（实测，与 `Paint..shader` 的逻辑坐标不同），所以
// uSize / uOrigin / uLens 全部按 dpr 折算后传入，位移与边带也乘 dpr。

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;         // 0,1   backdrop 物理尺寸（整屏）
uniform vec2 uOrigin;       // 2,3   水滴左上角（物理）
uniform vec2 uLens;         // 4,5   水滴尺寸（物理）
uniform float uRadius;      // 6     圆角半径（物理）
uniform float uBand;        // 7     折射边带厚度（物理）
uniform float uAmount;      // 8     边带位移（物理，负 = 向内）
uniform float uDepth;       // 9     内部放大倍率
uniform float uChromatic;   // 10    色散强度（0 = 关）

uniform sampler2D uBackdrop; // sampler 0（引擎注入）

out vec4 fragColor;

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

vec4 tap(vec2 p) {
    vec2 uv = p / uSize;
    return texture(uBackdrop, clamp(uv, vec2(0.0), vec2(1.0)));
}

void main() {
    vec2 p = FlutterFragCoord().xy;
    vec2 halfSize = uLens * 0.5;
    vec2 center = uOrigin + halfSize;
    vec2 c = p - center;

    float radius = min(uRadius, min(halfSize.x, halfSize.y));
    float sd = sdRoundedRect(c, halfSize, radius);
    if (sd >= 0.0) {
        // 轮廓外（正常情况下已被 ClipPath 裁掉）。
        fragColor = vec4(0.0);
        return;
    }

    // ① 内部放大：以水滴中心为原点收缩采样坐标，等于把内容放大 1/(1-uDepth)。
    vec2 sc = c * (1.0 - uDepth);

    // ② 边缘弯折：贴边处沿法线向内取样，内容被卷向滴心。
    float band = 0.0;
    vec2 dir = vec2(0.0);
    if (uBand > 0.0) {
        band = clamp(1.0 - (-min(sd, 0.0)) / uBand, 0.0, 1.0);
        if (band > 0.0) {
            float gradRadius = min(radius * 1.5, min(halfSize.x, halfSize.y));
            dir = normalize(
                gradSdRoundedRect(c, halfSize, gradRadius) + vec2(1e-6)
            );
            sc += dir * (circleMap(band) * uAmount);
        }
    }

    vec2 sampleP = center + sc;

    if (uChromatic <= 0.0 || band <= 0.0) {
        fragColor = tap(sampleP);
        return;
    }

    // ③ 7 通道色散：`(c.x*c.y)/(hx*hy)` 四角极值、边中为零 —— 与
    //    `glass_water.frag` 同一公式，两层的彩虹落在同一批位置上。
    float intensity =
        uChromatic * ((c.x * c.y) / (halfSize.x * halfSize.y));
    vec2 dispersed = dir * (circleMap(band) * uAmount) * intensity;

    vec4 color = vec4(0.0);
    vec4 s;

    s = tap(sampleP + dispersed);              color.r += s.r / 3.5; color.a += s.a / 7.0;
    s = tap(sampleP + dispersed * (2.0 / 3.0)); color.r += s.r / 3.5; color.g += s.g / 7.0; color.a += s.a / 7.0;
    s = tap(sampleP + dispersed * (1.0 / 3.0)); color.r += s.r / 3.5; color.g += s.g / 3.5; color.a += s.a / 7.0;
    s = tap(sampleP);                           color.g += s.g / 3.5; color.a += s.a / 7.0;
    s = tap(sampleP - dispersed * (1.0 / 3.0)); color.g += s.g / 3.5; color.b += s.b / 3.0; color.a += s.a / 7.0;
    s = tap(sampleP - dispersed * (2.0 / 3.0)); color.b += s.b / 3.0; color.a += s.a / 7.0;
    s = tap(sampleP - dispersed);               color.r += s.r / 7.0; color.b += s.b / 3.0; color.a += s.a / 7.0;

    fragColor = color;
}
