#version 460 core

// 圆角矩形透镜折射 + 7 通道色散。
//
// 逐行对齐 Kyant0/Backdrop（Apache-2.0）的 AGSL：
//   RoundedRectRefractionShaderString / RoundedRectRefractionWithDispersionShaderString
// 逻辑完全一致：SDF → circleMap 位移 → 边缘法线方向采样；色散按 45° 象限
// 权重展开成红橙黄绿青蓝紫 7 次采样再按通道加权求和。
//
// uniform 顺序即 setFloat 的槽位顺序，改顺序必须同步 Dart 侧。

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize; // 0,1   组件逻辑尺寸
uniform vec2 uOffset; // 2,3   -padding
uniform vec4 uRadii; // 4..7  左上 / 右上 / 右下 / 左下
uniform float uHeight; // 8    折射高度
uniform float uAmount; // 9    折射位移（负值 = 向内）
uniform float uDepth; // 10    深度项（0/1，越大越像实心凸面）
uniform float uChromatic; // 11 色散强度（0 = 关）
uniform float uScale; // 12    设备像素比
uniform vec2 uContentOffset; // 13,14 组件左上角在快照中的像素坐标
uniform vec2 uContentSize; // 15,16  快照像素尺寸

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
        return sign(coord) * normalize(max(cornerCoord, 0.0));
    } else {
        float gradX = step(cornerCoord.y, cornerCoord.x);
        return sign(coord) * vec2(gradX, 1.0 - gradX);
    }
}

float circleMap(float x) {
    return 1.0 - sqrt(max(0.0, 1.0 - x * x));
}

vec4 sampleContent(vec2 coord) {
    vec2 p = (coord * uScale + uContentOffset) / uContentSize;
    return texture(uContent, clamp(p, vec2(0.0), vec2(1.0)));
}

void main() {
    vec2 coord = FlutterFragCoord().xy;
    if (uHeight <= 0.0 || uAmount == 0.0) {
        fragColor = sampleContent(coord);
        return;
    }

    vec2 halfSize = uSize * 0.5;
    vec2 centeredCoord = (coord + uOffset) - halfSize;
    float radius = radiusAt(centeredCoord, uRadii);

    float sd = sdRoundedRect(centeredCoord, halfSize, radius);
    if (-sd >= uHeight) {
        fragColor = sampleContent(coord);
        return;
    }
    sd = min(sd, 0.0);

    float d = circleMap(1.0 - -sd / uHeight) * uAmount;
    float gradRadius = min(radius * 1.5, min(halfSize.x, halfSize.y));
    vec2 grad =
        normalize(
            gradSdRoundedRect(centeredCoord, halfSize, gradRadius) +
            uDepth * normalize(centeredCoord + vec2(1e-5, 1e-5))
        );

    vec2 refractedCoord = coord + d * grad;

    if (uChromatic <= 0.0) {
        fragColor = sampleContent(refractedCoord);
        return;
    }

    float dispersionIntensity =
        uChromatic * ((centeredCoord.x * centeredCoord.y) / (halfSize.x * halfSize.y));
    vec2 dispersedCoord = d * grad * dispersionIntensity;

    vec4 color = vec4(0.0);

    vec4 red = sampleContent(refractedCoord + dispersedCoord);
    color.r += red.r / 3.5;
    color.a += red.a / 7.0;

    vec4 orange = sampleContent(refractedCoord + dispersedCoord * (2.0 / 3.0));
    color.r += orange.r / 3.5;
    color.g += orange.g / 7.0;
    color.a += orange.a / 7.0;

    vec4 yellow = sampleContent(refractedCoord + dispersedCoord * (1.0 / 3.0));
    color.r += yellow.r / 3.5;
    color.g += yellow.g / 3.5;
    color.a += yellow.a / 7.0;

    vec4 green = sampleContent(refractedCoord);
    color.g += green.g / 3.5;
    color.a += green.a / 7.0;

    vec4 cyan = sampleContent(refractedCoord - dispersedCoord * (1.0 / 3.0));
    color.g += cyan.g / 3.5;
    color.b += cyan.b / 3.0;
    color.a += cyan.a / 7.0;

    vec4 blue = sampleContent(refractedCoord - dispersedCoord * (2.0 / 3.0));
    color.b += blue.b / 3.0;
    color.a += blue.a / 7.0;

    vec4 purple = sampleContent(refractedCoord - dispersedCoord);
    color.r += purple.r / 7.0;
    color.b += purple.b / 3.0;
    color.a += purple.a / 7.0;

    fragColor = color;
}
