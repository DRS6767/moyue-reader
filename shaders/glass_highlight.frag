#version 460 core

// 方向性边缘高光：与 Kyant0/Backdrop 的 DefaultHighlightShaderString 同构。
//
// 用 SDF 梯度在 45° 方向上取点积，pow(abs(d), falloff) 得到沿光方向渐弱、
// 背光侧渐强的环形亮度；由 Dart 侧以 1~2px 描边 + 轻微 blur 画在形状上。

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize; // 0,1
uniform vec4 uRadii; // 2..5
uniform vec4 uColor; // 6..9  （预乘）
uniform float uAngle; // 10  弧度
uniform float uFalloff; // 11
uniform float uBackFill; // 12  背光侧强度（0.4 = 上亮下暗的双峰）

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
        // 加 1e-6 防零向量：矩形正中央那一行 cornerCoord 恰好是 (x, 0)，
        // max(...,0) 在 x<=0 时归一化零向量出 NaN，NaN 穿到 pow() 后各后端
        // 取值不一（Skia 上表现为整块 alpha 在 0 / 255 之间跳）。
        return sign(coord) * normalize(max(cornerCoord, 0.0) + vec2(1e-6));
    } else {
        float gradX = step(cornerCoord.y, cornerCoord.x);
        return sign(coord) * vec2(gradX, 1.0 - gradX);
    }
}

void main() {
    vec2 coord = FlutterFragCoord().xy;
    vec2 halfSize = uSize * 0.5;
    vec2 centeredCoord = coord - halfSize;
    float radius = radiusAt(centeredCoord, uRadii);

    float gradRadius = min(radius * 1.5, min(halfSize.x, halfSize.y));
    vec2 grad = gradSdRoundedRect(centeredCoord, halfSize, gradRadius);
    vec2 normal = vec2(cos(uAngle), sin(uAngle));
    float d = dot(grad, normal);
    // 迎光侧满强度，背光侧按 uBackFill 压暗：上下亮边不一样，玻璃才有厚度。
    float front = max(d, 0.0);
    float back = max(-d, 0.0) * uBackFill;
    float intensity = pow(max(front, back), uFalloff);
    fragColor = uColor * intensity;
}
