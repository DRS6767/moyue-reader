/*
   Copyright 2012 Harri Smatt

   Licensed under the Apache License, Version 2.0 (the "License");
   you may not use this file except in compliance with the License.
   You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.
 */

import 'dart:ui' as ui;

/// 原版 `fi.harism.curl.CurlPage` 的 Dart 移植。
///
/// 一张「纸」的正反两面：各一张贴图 + 各一个着色（贴图会乘上这个颜色）。
/// 原版贴图要补齐到 2 的幂（POT）再上传 GL；这里贴图直接就是页面截图，
/// 没有 POT 这一层，所以 `getTextureRect` 恒为 (0,0,1,1)。
class CurlPage {
  static const int sideFront = 1;
  static const int sideBack = 2;
  static const int sideBoth = 3;

  ui.Image? _textureFront;
  ui.Image? _textureBack;
  int _colorFront = 0xFFFFFFFF;
  int _colorBack = 0xFFFFFFFF;
  bool _texturesChanged = false;

  CurlPage() {
    reset();
  }

  /// 某一面的着色（0xAARRGGBB）。
  int getColor(int side) => side == sideFront ? _colorFront : _colorBack;

  ui.Image? getTexture(int side) =>
      side == sideBack ? _textureBack : _textureFront;

  ui.Image? get frontTexture => _textureFront;

  ui.Image? get backTexture => _textureBack;

  /// 贴图在 POT 画布里的有效范围（right / bottom）。Flutter 侧不补 POT，恒为 1。
  double getTextureRect(int side) => 1.0;

  bool getTexturesChanged() => _texturesChanged;

  /// 原版：正反不是同一张 bitmap 时才算「有背面贴图」。
  bool hasBackTexture() =>
      _textureBack != null && !identical(_textureBack, _textureFront);

  /// 原版在这里造两张 1×1 的占位 bitmap（没有贴图时画纯色）；
  /// 这里直接置空，网格那边没贴图就只走纯色通道。
  void recycle() {
    _textureFront = null;
    _textureBack = null;
    _texturesChanged = false;
  }

  void reset() {
    _colorBack = 0xFFFFFFFF;
    _colorFront = 0xFFFFFFFF;
    recycle();
  }

  void setColor(int color, int side) {
    if (side == sideFront || side == sideBoth) {
      _colorFront = color;
    }
    if (side == sideBack || side == sideBoth) {
      _colorBack = color;
    }
  }

  /// 原版传 null 会 `recycle()`（两面一起清空）。这里只清掉这一面：
  /// 宿主某一面截图还没抓到时，另一面仍然要正常显示。
  void setTexture(ui.Image? texture, int side) {
    if (side == sideFront || side == sideBoth) {
      _textureFront = texture;
      _texturesChanged = true;
    }
    if (side == sideBack || side == sideBoth) {
      _textureBack = texture;
      _texturesChanged = true;
    }
  }
}
