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

import 'curl_mesh.dart';

/// 原版 `android.graphics.RectF` 的等价物。
///
/// 注意 `height` 是 `bottom - top`（原版 view rect 的 bottom = -1、top = 1，
/// 所以 height 是负数），`translate` / `updatePageRects` 正是靠这个符号算出来的，
/// 不能换成 `dart:ui` 的 `Rect`（它会把上下归一化）。
class RectF {
  RectF({
    this.left = 0,
    this.top = 0,
    this.right = 0,
    this.bottom = 0,
  });

  double left;
  double top;
  double right;
  double bottom;

  double get width => right - left;

  double get height => bottom - top;

  void set(RectF o) {
    left = o.left;
    top = o.top;
    right = o.right;
    bottom = o.bottom;
  }

  void offset(double dx, double dy) {
    left += dx;
    right += dx;
    top += dy;
    bottom += dy;
  }
}

/// 原版 `android.graphics.PointF` 的等价物。
class PointF {
  PointF([this.x = 0, this.y = 0]);

  double x;
  double y;

  void set(PointF o) {
    x = o.x;
    y = o.y;
  }
}

/// Observer for waiting render engine/state updates.
abstract class CurlRendererObserver {
  /// Called once page size is changed. Width and height tell the page size
  /// in pixels making it possible to update textures accordingly.
  void onPageSizeChanged(int width, int height);
}

/// CurlRenderer —— 原版 `fi.harism.curl.CurlRenderer` 的 Dart 移植。
///
/// 坐标系：view rect `x ∈ [-ratio, ratio]`、`y ∈ [-1, 1]`（y 向上，
/// `ratio = 宽 / 高`），原版用 `glOrtho2D` 把这个矩形铺满屏幕；
/// 这里 [toPixelX] / [toPixelY] 做同一件事（屏幕像素 ← view 坐标）。
class CurlRenderer {
  // Constant for requesting left page rect.
  static const int pageLeft = 1;
  // Constant for requesting right page rect.
  static const int pageRight = 2;
  // Constants for changing view mode.
  static const int showOnePage = 1;
  static const int showTwoPages = 2;

  // Background fill color.
  int _backgroundColor = 0xFF000000;
  // Curl meshes used for static and dynamic rendering.
  final List<CurlMesh> _curlMeshes = <CurlMesh>[];
  final RectF _margins = RectF();
  CurlRendererObserver? _observer;
  // Page rectangles.
  final RectF _pageRectLeft = RectF();
  final RectF _pageRectRight = RectF();
  // View mode.
  int _viewMode = showOnePage;
  // Screen size.
  int _viewportWidth = 1;
  int _viewportHeight = 1;
  // Rect for render area.
  final RectF _viewRect = RectF();

  CurlRenderer([CurlRendererObserver? observer]) : _observer = observer;

  void setObserver(CurlRendererObserver observer) => _observer = observer;

  /// Adds CurlMesh to this renderer.
  void addCurlMesh(CurlMesh mesh) {
    removeCurlMesh(mesh);
    _curlMeshes.add(mesh);
  }

  /// Removes CurlMesh from this renderer.
  void removeCurlMesh(CurlMesh mesh) {
    while (_curlMeshes.remove(mesh)) {}
  }

  List<CurlMesh> get meshes => List<CurlMesh>.unmodifiable(_curlMeshes);

  /// Returns rect reserved for left or right page. Value page should be
  /// pageLeft or pageRight.
  RectF getPageRect(int page) =>
      page == pageLeft ? _pageRectLeft : _pageRectRight;

  /// Change background/clear color.
  void setBackgroundColor(int color) {
    _backgroundColor = color;
  }

  int get backgroundColor => _backgroundColor;

  /// Set margins or padding. Note: margins are proportional. Meaning a value
  /// of .1f will produce a 10% margin.
  void setMargins(double left, double top, double right, double bottom) {
    _margins.left = left;
    _margins.top = top;
    _margins.right = right;
    _margins.bottom = bottom;
    _updatePageRects();
  }

  /// Sets visible page count to one or two. Should be either showOnePage or
  /// showTwoPages.
  void setViewMode(int viewmode) {
    if (viewmode == showOnePage || viewmode == showTwoPages) {
      _viewMode = viewmode;
      _updatePageRects();
    }
  }

  /// 原版 `onSurfaceChanged`：屏幕尺寸变了。
  void setViewport(int width, int height) {
    _viewportWidth = width < 1 ? 1 : width;
    _viewportHeight = height < 1 ? 1 : height;

    final double ratio = _viewportWidth / _viewportHeight;
    _viewRect.top = 1.0;
    _viewRect.bottom = -1.0;
    _viewRect.left = -ratio;
    _viewRect.right = ratio;
    _updatePageRects();
  }

  int get viewportWidth => _viewportWidth;

  int get viewportHeight => _viewportHeight;

  /// Translates screen coordinates into view coordinates.
  void translate(PointF pt) {
    pt.x = _viewRect.left + (_viewRect.width * pt.x / _viewportWidth);
    pt.y = _viewRect.top - (-_viewRect.height * pt.y / _viewportHeight);
  }

  /// view 坐标 → 画布像素（原版靠 glOrtho2D，这里显式换算）。
  double toPixelX(double x) =>
      (x - _viewRect.left) / _viewRect.width * _viewportWidth;

  double toPixelY(double y) =>
      (_viewRect.top - y) / (_viewRect.top - _viewRect.bottom) * _viewportHeight;

  /// 某一页在画布上的像素矩形（给 deck 里的页面 widget 定位用）。
  ui.Rect pageRectPixels(int page) {
    final RectF r = getPageRect(page);
    return ui.Rect.fromLTRB(
      toPixelX(r.left),
      toPixelY(r.top),
      toPixelX(r.right),
      toPixelY(r.bottom),
    );
  }

  /// Recalculates page rectangles.
  void _updatePageRects() {
    if (_viewRect.width == 0 || _viewRect.height == 0) {
      return;
    } else if (_viewMode == showOnePage) {
      _pageRectRight.set(_viewRect);
      _pageRectRight.left += _viewRect.width * _margins.left;
      _pageRectRight.right -= _viewRect.width * _margins.right;
      _pageRectRight.top += _viewRect.height * _margins.top;
      _pageRectRight.bottom -= _viewRect.height * _margins.bottom;

      _pageRectLeft.set(_pageRectRight);
      _pageRectLeft.offset(-_pageRectRight.width, 0);

      final int bitmapW =
          ((_pageRectRight.width * _viewportWidth) / _viewRect.width).toInt();
      final int bitmapH =
          ((_pageRectRight.height * _viewportHeight) / _viewRect.height)
              .toInt();
      _observer?.onPageSizeChanged(bitmapW, bitmapH);
    } else if (_viewMode == showTwoPages) {
      _pageRectRight.set(_viewRect);
      _pageRectRight.left += _viewRect.width * _margins.left;
      _pageRectRight.right -= _viewRect.width * _margins.right;
      _pageRectRight.top += _viewRect.height * _margins.top;
      _pageRectRight.bottom -= _viewRect.height * _margins.bottom;

      _pageRectLeft.set(_pageRectRight);
      _pageRectLeft.right = (_pageRectLeft.right + _pageRectLeft.left) / 2;
      _pageRectRight.left = _pageRectLeft.right;

      final int bitmapW =
          ((_pageRectRight.width * _viewportWidth) / _viewRect.width).toInt();
      final int bitmapH =
          ((_pageRectRight.height * _viewportHeight) / _viewRect.height)
              .toInt();
      _observer?.onPageSizeChanged(bitmapW, bitmapH);
    }
  }

  /// 原版 `onDrawFrame`：先清背景，再按加入顺序画每个网格。
  ///
  /// 原版在这一步开头会调 `observer.onDrawFrame()` 推进动画；Flutter 侧不能
  /// 在 paint 里改状态，改成由 widget 的 Ticker 每帧调 `engine.onDrawFrame()`。
  void draw(ui.Canvas canvas) {
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, _viewportWidth.toDouble(), _viewportHeight.toDouble()),
      ui.Paint()..color = ui.Color(_backgroundColor),
    );
    for (int i = 0; i < _curlMeshes.length; ++i) {
      _curlMeshes[i].draw(canvas, this);
    }
  }
}
