#version 460 core
#include <flutter/runtime_effect.glsl>

// 卷曲着色器 —— 移植自 TaleTin（罐头阅读，lolipop54/TaleTin，GPL-3.0-only）的
// `assets/shaders/page_curl.frag`。几何、判据、明暗系数与原作者一致：
//   · 折痕是 uMid / uNormal 决定的直线，卷曲带半宽 uRadius；
//   · 带外两侧各读一次纹理（正面 / 反射后），带内按半圆柱弧长反解回纸面坐标；
//   · 纸背投影按抬起高度向下偏移，用距离衰减代替逐帧模糊。
// 几何统一在**设备像素**里算：uPageSize / uMid / uRadius 在 Dart 侧都乘以
// dpr 传入，uPixel = dpr（逻辑 1px 的设备像素数）。注意 FlutterFragCoord()
// 在两个后端里单位不同 —— Skia 是设备像素，Impeller 是画布逻辑坐标 ——
// 所以 main() 里按后端把坐标换算到设备像素（见下方 IMPELLER 分支）。
// 去掉了原作的「墨迹（ink）」采样：本项目卷曲不带高亮墨迹，省两次采样。

uniform vec2 uPageSize; // 0,1   设备像素尺寸
uniform vec2 uMid; // 2,3        折痕中点（设备像素）
uniform vec2 uNormal; // 4,5     折痕法向（单位向量）
uniform float uRadius; // 6      卷曲带半宽（设备像素）
uniform float uPixel; // 7        逻辑 1px 的设备像素数（抗锯齿）
uniform vec3 uPaper; // 8,9,10   纸张底色
uniform sampler2D uTurning; // 11 翻动页
uniform sampler2D uUnder; // 12   底页

out vec4 fragColor;

const float pi = 3.14159265;

// 小于零表示仍在纸内。
float edge(vec2 source) {
  vec2 outside = max(-source, source - uPageSize);
  return max(outside.x, outside.y);
}

float coverage(float distance) {
  return clamp(0.5 - distance / uPixel, 0.0, 1.0);
}

vec3 page(vec2 source) {
  return texture(uTurning, source / uPageSize).rgb;
}

vec3 underPage(vec2 source) {
  return texture(uUnder, source / uPageSize).rgb;
}

void main() {
  // 【v1.33.x 修「上一页内容放大到左上角」】Impeller 的 FlutterFragCoord()
  // 是顶点 position 的原样值，也就是画布逻辑坐标；uPageSize/uMid/uRadius
  // 却是设备像素。两边不相乘 dpr 的话，source / uPageSize 只覆盖纹理左上角
  // 1/dpr 的区域 —— 屏上就是整页正文缩进左上角并放大。Skia 的 gl_FragCoord
  // 本来就是设备像素，保持原样。
#if defined(IMPELLER_GRAPHICS_BACKEND)
  vec2 p = FlutterFragCoord().xy * uPixel;
#else
  vec2 p = FlutterFragCoord().xy;
#endif
  float d = dot(p - uMid, uNormal);
  float r = max(uRadius, 0.0001);
  vec2 reflected = p - 2.0 * d * uNormal;

  // 折痕以左为未弯的正面。如果纸背和它的投影都够不到，只需读一次正面。
  float backEdge = max(d + r, edge(reflected));
  if (d < -r - uPixel && backEdge > 2.5 * r + uPixel) {
    fragColor = vec4(page(p), 1.0);
    return;
  }
  vec3 color = underPage(p);
  color *= 1.0 - (48.0 / 255.0) * clamp((0.65 * r - d) / (1.65 * r), 0.0, 1.0);
  if (d < -r + uPixel) {
    color = mix(color, page(p), coverage(d + r));
  }

  // 纸背投影随抬起高度向下偏移。直接根据纸边距离衰减，无须逐帧模糊整张纸。
  vec2 light = p - vec2(0.0, 0.5 * r);
  float dl = dot(light - uMid, uNormal);
  float shadowEdge = max(dl + r, edge(light - 2.0 * dl * uNormal));
  color *= 1.0 - 0.125 * (1.0 - smoothstep(-r, r, shadowEdge));
  float back = coverage(backEdge);
  if (back > 0.0) {
    color = mix(color, mix(page(reflected), uPaper, 0.90), back);
  }

  // 半圆柱的两面落在同一窄条内。倒算回书页的位置，正、背两面仍分别裁到原纸边界。
  float arc = (d + r) * pi / (2.0 * r);
  if (arc >= 0.0 && arc <= 1.0 && uRadius > 0.001) {
    float angle = asin(arc);
    float frontD = r * (2.0 * angle / pi - 1.0);
    vec2 frontSource = p + (frontD - d) * uNormal;
    vec2 backSource = p + (-frontD - d) * uNormal;
    color = mix(color, page(frontSource) * (1.0 - 0.24 * arc),
                coverage(edge(frontSource)));
    vec3 backColor =
        mix(mix(page(backSource), uPaper, 0.90), vec3(1.0), 0.18 * arc);
    color = mix(color, backColor, coverage(edge(backSource)));
  }
  fragColor = vec4(color, 1.0);
}