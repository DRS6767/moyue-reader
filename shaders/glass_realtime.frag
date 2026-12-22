#version 460 core

// 实时背景折射 + 7 通道色散 —— 供 BackdropFilter(imageFilter: ImageFilter.shader) 使用。
//
// 与 Kyant0/AndroidLiquidGlass 的 RoundedRectRefractionWithDispersionShaderString
// （AGSL）逐行同构；区别只在输入来源：
//   · AGSL  : uniform shader content; content.eval(coord)
//   · Flutter: uniform sampler2D uInput; texture(uInput, uv)（引擎每帧注入真实背景）
// 因此移动时看到的是背后内容的**实时**折射，而不是一次性截图。
//
// ImageFilter.shader 的硬性约定（见 sky_engine/painting.dart:4426）：
//   · 第一个 uniform 必须是 vec2，引擎填入 bound texture 尺寸（像素）；
//   · 第一个 sampler2D 由引擎填入 filter input（实时背景）；
//   · setFloat 的下标忽略 sampler，按声明顺序：uSize=0,1 / uRadii=2..5 /
//     uHeight=6 / uAmount=7 / uDepth=8 / uChromatic=9。
//     顺序错 = release 直接崩（setFloat 越界），单测 glass_shader_test 会抓。
//   · uv = coord / uSize 要求两者同单位：作为 imageFilter 时 fragCoord 与
//     uSize 都是纹理像素（引擎 runtime_effect_filter_contents.cc 里
//     `geom = Rect::MakeSize(texture_size)` 且 uniform 写的是 texture size），
//     Dart 侧半径 / 折射量按 dpr 放大即可，shader 里不再二次换算。
//   · Flutter <= 3.44 的 GLES 后端 y 轴相反，仅在旧引擎条件分支里翻转 uv.y；
//     3.45+ 引擎已统一为 top-down，并定义 `IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED`。

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;       // 0,1  引擎填：输入纹理像素尺寸（整屏，不是玻璃尺寸）
uniform vec4 uRadii;      // 2..5 四角半径（像素）TL / TR / BR / BL
uniform float uHeight;    // 6    折射高度（像素）
uniform float uAmount;    // 7    折射位移（像素，负 = 向内）
uniform float uDepth;     // 8    内部放大倍率（0.06 → 内容看大 6%；0 = 只弯边缘）
uniform float uChromatic; // 9    色散强度（0 = 关）
uniform float uSaturation; // 10  提饱和（1 = 原样，1.5 = vibrancy）
uniform vec2 uOrigin;     // 11,12 玻璃左上角在输入纹理中的位置（像素）
uniform vec2 uLens;       // 13,14 玻璃自身尺寸（像素）；0 = 退化为整块纹理

uniform sampler2D uInput; // 引擎填：实时背景

out vec4 fragColor;

// 提饱和：模糊后的背景向灰收敛，玻璃会发闷，按亮度做一次饱和度校正。
vec4 saturate(vec4 c) {
    float luma = dot(c.rgb, vec3(0.213, 0.715, 0.072));
    // 未设置（=0）时按 1 处理，否则整块玻璃会变成灰度。
    float sat = uSaturation <= 0.0 ? 1.0 : uSaturation;
    c.rgb = mix(vec3(luma), c.rgb, sat);
    return c;
}

float radiusAt(vec2 centeredCoord, vec4 radii) {
    if (centeredCoord.x >= 0.0) {
        if (centeredCoord.y <= 0.0) return radii.y;
        else return radii.z;
    } else {
        if (centeredCoord.y <= 0.0) return radii.x;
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

vec4 sampleAt(vec2 coord) {
    vec2 uv = coord / uSize;
#if defined(IMPELLER_TARGET_OPENGLES) && !defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)
    uv.y = 1.0 - uv.y;
#endif
    return texture(uInput, clamp(uv, vec2(0.0), vec2(1.0)));
}

void main() {
    // 统一到**像素**空间：后面所有 SDF / 边带都按像素算。
    vec2 coord = FlutterFragCoord().xy;

    // 玻璃**自身**的矩形。引擎注入的 uSize 是输入纹理（BackdropFilter 下 =
    // 整块 backdrop，即整屏）的尺寸，不是玻璃尺寸；早期版本拿它当玻璃尺寸，
    // 于是 centeredCoord 是「相对屏幕中心」、sd 永远 >= 0，整块玻璃走
    // pass-through —— Dock 容器上写了 refractionHeight = 24 却一点弯折都
    // 没有，只剩白色模糊。
    //
    // uLens 未传（<= 0）时退回旧行为（= 整块纹理），保证没接入 rect 的
    // 调用点渲染结果与本改动之前逐像素一致。
    bool hasRect = uLens.x > 0.0 && uLens.y > 0.0;
    vec2 lensSize = hasRect ? uLens : uSize;
    vec2 lensOrigin = hasRect ? uOrigin : vec2(0.0);

    // 两条通道全关：原样返回（等价于一块透明玻璃）。
    if (uHeight <= 0.0 && uDepth == 0.0) {
        fragColor = sampleAt(coord);
        return;
    }

    vec2 halfSize = lensSize * 0.5;
    vec2 centeredCoord = coord - lensOrigin - halfSize;
    // 半径收敛到短边一半：胶囊、小方块、超大圆角都走同一条路径，
    // 否则 radius > halfSize 时 SDF 会算出负距离，整块玻璃变成一圈色带。
    float radius = min(radiusAt(centeredCoord, uRadii), min(halfSize.x, halfSize.y));

    float sd = sdRoundedRect(centeredCoord, halfSize, radius);
    if (sd >= 0.0) {
        // 轮廓外（正常情况下已经被 ClipPath 裁掉了）。
        fragColor = sampleAt(coord);
        return;
    }
    sd = min(sd, 0.0);

    // ① 内部放大：水滴是一块凸透镜，**中间**也在把图标放大，不只是边缘弯。
    //    以中心为原点把采样坐标收缩 (1-uDepth)，等效于背后内容放大
    //    1/(1-uDepth) 倍。注意 sampleAt 吃的是**纹理绝对坐标**，所以收缩完
    //    要加回玻璃中心。
    vec2 refractedCoord = coord;
    if (uDepth != 0.0) {
        refractedCoord = lensOrigin + halfSize + centeredCoord * (1.0 - uDepth);
    }

    // ② 边缘弯折：uHeight 厚的边带里按 circleMap 向内收，越贴边越狠，
    //    形成一圈「水膜」凸边。中心（-sd >= uHeight）d = 0，不受影响。
    float band = uHeight > 0.0 ? (1.0 - (-sd) / uHeight) : 0.0;
    float d = 0.0;
    vec2 grad = vec2(0.0);
    if (band > 0.0) {
        d = circleMap(clamp(band, 0.0, 1.0)) * uAmount;
        float gradRadius = min(radius * 1.5, min(halfSize.x, halfSize.y));
        grad = normalize(gradSdRoundedRect(centeredCoord, halfSize, gradRadius));
        refractedCoord += d * grad;
    }

    if (uChromatic <= 0.0) {
        fragColor = saturate(sampleAt(refractedCoord));
        return;
    }

    float dispersionIntensity =
        uChromatic * ((centeredCoord.x * centeredCoord.y) / (halfSize.x * halfSize.y));
    vec2 dispersedCoord = d * grad * dispersionIntensity;

    vec4 color = vec4(0.0);

    vec4 red = sampleAt(refractedCoord + dispersedCoord);
    color.r += red.r / 3.5;
    color.a += red.a / 7.0;

    vec4 orange = sampleAt(refractedCoord + dispersedCoord * (2.0 / 3.0));
    color.r += orange.r / 3.5;
    color.g += orange.g / 7.0;
    color.a += orange.a / 7.0;

    vec4 yellow = sampleAt(refractedCoord + dispersedCoord * (1.0 / 3.0));
    color.r += yellow.r / 3.5;
    color.g += yellow.g / 3.5;
    color.a += yellow.a / 7.0;

    vec4 green = sampleAt(refractedCoord);
    color.g += green.g / 3.5;
    color.a += green.a / 7.0;

    vec4 cyan = sampleAt(refractedCoord - dispersedCoord * (1.0 / 3.0));
    color.g += cyan.g / 3.5;
    color.b += cyan.b / 3.0;
    color.a += cyan.a / 7.0;

    vec4 blue = sampleAt(refractedCoord - dispersedCoord * (2.0 / 3.0));
    color.b += blue.b / 3.0;
    color.a += blue.a / 7.0;

    vec4 purple = sampleAt(refractedCoord - dispersedCoord);
    color.r += purple.r / 7.0;
    color.b += purple.b / 3.0;
    color.a += purple.a / 7.0;

    fragColor = saturate(color);
}
