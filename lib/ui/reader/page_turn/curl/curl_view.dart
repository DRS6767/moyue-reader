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

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'curl_mesh.dart';
import 'curl_page.dart';
import 'curl_renderer.dart';

/// Provider for feeding 'book' with bitmaps which are used for rendering
/// pages.
abstract class CurlPageProvider {
  /// Return number of pages available.
  int getPageCount();

  /// Called once new bitmaps/textures are needed. Width and height are in
  /// pixels telling the size it will be drawn on screen and following them
  /// ensures that aspect ratio remains. But it's possible to return bitmap
  /// of any size though. You should use provided CurlPage for storing page
  /// information for requested page number.
  ///
  /// Index is a number between 0 and getPageCount() - 1.
  void updatePage(CurlPage page, int width, int height, int index);
}

/// Simple holder for pointer position.
class _PointerPosition {
  final PointF mPos = PointF();
  double mPressure = 0.8;
}

/// CurlViewEngine —— 原版 `fi.harism.curl.CurlView` 的 Dart 移植。
///
/// 状态机（onTouch / startCurl / updateCurlPos / setCurlPos / updatePages /
/// onDrawFrame）逐段照搬原版。原版是 GLSurfaceView：这里没有 GL 线程，
/// 改成
///   · [onTouch] 由 widget 的手势回调驱动；
///   · [onDrawFrame] 由 widget 的 Ticker 每帧调用（原版由 renderer 在每帧
///     开头调用）；
///   · [draw] 画到 Canvas 上。
/// 另外补了两个宿主需要的东西：[turn]（模拟一次拖拽，用来驱动点击翻页）和
/// [onIndexChanged]（原版是宿主自己 getCurrentIndex() 轮询）。
class CurlViewEngine implements CurlRendererObserver {
  // Curl state. We are curling none / left page / right page.
  static const int curlNone = 0;
  static const int curlLeft = 1;
  static const int curlRight = 2;

  // Constants for mAnimationTargetEvent.
  static const int setCurlToLeft = 1;
  static const int setCurlToRight = 2;

  // Touch actions（对应 MotionEvent.ACTION_*）。
  static const int actionDown = 0;
  static const int actionMove = 1;
  static const int actionUp = 2;
  static const int actionCancel = 3;

  // Allow to change the curl animation duration.
  final int _animationDurationTime = 300;

  // True means animations are in progress.
  bool _animate = false;
  final PointF _animationSource = PointF();
  int _animationStartTime = 0;
  final PointF _animationTarget = PointF();
  int _animationTargetEvent = 0;

  // Allow to curl from last page.
  bool _allowLastPageCurl = true;

  final PointF _curlDir = PointF();
  final PointF _curlPos = PointF();
  int _curlState = curlNone;

  // Current bitmap index. This is always showed as front of right page.
  int _currentIndex = 0;

  // Start position for dragging.
  final PointF _dragStartPos = PointF();

  bool _enableTouchPressure = false;
  // Bitmap size. These are updated from renderer once it's initialized.
  int _pageBitmapHeight = -1;
  int _pageBitmapWidth = -1;

  // Page meshes. Left and right meshes are 'static' while curl is used to
  // show page flipping.
  late CurlMesh _pageCurl;
  late CurlMesh _pageLeft;
  CurlPageProvider? _pageProvider;
  late CurlMesh _pageRight;

  final _PointerPosition _pointerPos = _PointerPosition();

  final CurlRenderer _renderer = CurlRenderer();
  bool _renderLeftPage = true;

  // One page is the default.
  int _viewMode = CurlRenderer.showOnePage;

  /// 原版 requestRender()：请求重画一帧。
  void Function()? onRequestRender;

  /// 动画结束、页码真的变了时回调（原版是宿主自己 getCurrentIndex()）。
  void Function(int index)? onIndexChanged;

  CurlViewEngine(CurlPageProvider provider) {
    _pageProvider = provider;
    _renderer.setObserver(this);

    // Even though left and right pages are static we have to allocate room
    // for curl on them too as we are switching meshes. Another way would be
    // to swap texture ids only.
    _pageLeft = CurlMesh(10);
    _pageRight = CurlMesh(10);
    _pageCurl = CurlMesh(10);
    _pageLeft.setFlipTexture(true);
    _pageRight.setFlipTexture(false);
  }

  void _requestRender() => onRequestRender?.call();

  /// Get current page index. Page indices are zero based values presenting
  /// page being shown on right side of the book.
  int get currentIndex => _currentIndex;

  int get curlState => _curlState;

  bool get animate => _animate;

  /// 正在翻（拖拽中或动画中）。
  bool get busy => _animate || _curlState != curlNone;

  CurlRenderer get renderer => _renderer;

  int get pageCount => _pageProvider?.getPageCount() ?? 0;

  /// 所有要画的网格贴图是否都到位。
  bool get texturesReady {
    for (final CurlMesh mesh in _renderer.meshes) {
      if (!mesh.texturesReady) {
        return false;
      }
    }
    return true;
  }

  /// 三张网格当前还引用着的贴图（宿主回收贴图时不能把这些扔掉）。
  Set<ui.Image> get referencedTextures {
    final Set<ui.Image> out = <ui.Image>{};
    for (final CurlMesh mesh in <CurlMesh>[_pageCurl, _pageLeft, _pageRight]) {
      final CurlPage page = mesh.getTexturePage();
      if (page.frontTexture != null) {
        out.add(page.frontTexture!);
      }
      if (page.backTexture != null) {
        out.add(page.backTexture!);
      }
    }
    return out;
  }

  /// 把三张网格手里的贴图全部清掉（宿主换章节 / 换单双页、要整批重抓贴图时用，
  /// 免得网格继续引用已经被 dispose 的图）。
  void clearTextures() {
    for (final CurlMesh mesh in <CurlMesh>[_pageCurl, _pageLeft, _pageRight]) {
      mesh.getTexturePage().recycle();
    }
  }

  @override
  void onPageSizeChanged(int width, int height) {
    _pageBitmapWidth = width;
    _pageBitmapHeight = height;
    updatePages();
    _requestRender();
  }

  /// 原版 onSurfaceChanged。
  void setSize(int width, int height) => _renderer.setViewport(width, height);

  void draw(ui.Canvas canvas) => _renderer.draw(canvas);

  /// 原版由 renderer 在每帧开头调用；这里由 widget 的 Ticker 每帧调用。
  void onDrawFrame() {
    // We are not animating.
    if (_animate == false) {
      return;
    }

    final int currentTime = DateTime.now().millisecondsSinceEpoch;
    // If animation is done.
    if (currentTime >= _animationStartTime + _animationDurationTime) {
      bool indexChanged = false;
      if (_animationTargetEvent == setCurlToRight) {
        // Switch curled page to right.
        final CurlMesh right = _pageCurl;
        final CurlMesh curl = _pageRight;
        right.setRect(_renderer.getPageRect(CurlRenderer.pageRight));
        right.setFlipTexture(false);
        right.reset();
        _renderer.removeCurlMesh(curl);
        _pageCurl = curl;
        _pageRight = right;
        // If we were curling left page update current index.
        if (_curlState == curlLeft) {
          --_currentIndex;
          indexChanged = true;
        }
      } else if (_animationTargetEvent == setCurlToLeft) {
        // Switch curled page to left.
        final CurlMesh left = _pageCurl;
        final CurlMesh curl = _pageLeft;
        left.setRect(_renderer.getPageRect(CurlRenderer.pageLeft));
        left.setFlipTexture(true);
        left.reset();
        _renderer.removeCurlMesh(curl);
        if (!_renderLeftPage) {
          _renderer.removeCurlMesh(left);
        }
        _pageCurl = curl;
        _pageLeft = left;
        // If we were curling right page update current index.
        if (_curlState == curlRight) {
          ++_currentIndex;
          indexChanged = true;
        }
      }
      _curlState = curlNone;
      _animate = false;
      _requestRender();
      if (indexChanged) {
        onIndexChanged?.call(_currentIndex);
      }
    } else {
      _pointerPos.mPos.set(_animationSource);
      double t =
          1.0 - ((currentTime - _animationStartTime) / _animationDurationTime);
      t = 1.0 - (t * t * t * (3 - 2 * t));
      _pointerPos.mPos.x += (_animationTarget.x - _animationSource.x) * t;
      _pointerPos.mPos.y += (_animationTarget.y - _animationSource.y) * t;
      _updateCurlPos(_pointerPos);
    }
  }

  /// 原版 onTouch。x / y 是画布（widget）内的逻辑像素。
  bool onTouch(int action, double x, double y) {
    // No dragging during animation at the moment.
    if (_animate || _pageProvider == null) {
      return false;
    }

    // We need page rects quite extensively so get them for later use.
    final RectF rightRect = _renderer.getPageRect(CurlRenderer.pageRight);
    final RectF leftRect = _renderer.getPageRect(CurlRenderer.pageLeft);

    // Store pointer position.
    _pointerPos.mPos.x = x;
    _pointerPos.mPos.y = y;
    _renderer.translate(_pointerPos.mPos);
    _pointerPos.mPressure = _enableTouchPressure ? 0.8 : 0.8;

    if (action == actionDown) {
      // Once we receive pointer down event its position is mapped to
      // right or left edge of page and that'll be the position from where
      // user is holding the paper to make curl happen.
      _dragStartPos.set(_pointerPos.mPos);

      // First we make sure it's not over or below page. Pages are
      // supposed to be same height so it really doesn't matter do we use
      // left or right one.
      if (_dragStartPos.y > rightRect.top) {
        _dragStartPos.y = rightRect.top;
      } else if (_dragStartPos.y < rightRect.bottom) {
        _dragStartPos.y = rightRect.bottom;
      }

      // Then we have to make decisions for the user whether curl is going
      // to happen from left or right, and on which page.
      if (_viewMode == CurlRenderer.showTwoPages) {
        // If we have an open book and pointer is on the left from right
        // page we'll mark drag position to left edge of left page.
        // Additionally checking _currentIndex is higher than zero tells
        // us there is a visible page at all.
        if (_dragStartPos.x < rightRect.left && _currentIndex > 0) {
          _dragStartPos.x = leftRect.left;
          _startCurl(curlLeft);
        }
        // Otherwise check pointer is on right page's side.
        else if (_dragStartPos.x >= rightRect.left &&
            _currentIndex < _pageProvider!.getPageCount()) {
          _dragStartPos.x = rightRect.right;
          if (!_allowLastPageCurl &&
              _currentIndex >= _pageProvider!.getPageCount() - 1) {
            return false;
          }
          _startCurl(curlRight);
        }
      } else if (_viewMode == CurlRenderer.showOnePage) {
        final double halfX = (rightRect.right + rightRect.left) / 2;
        if (_dragStartPos.x < halfX && _currentIndex > 0) {
          _dragStartPos.x = rightRect.left;
          _startCurl(curlLeft);
        } else if (_dragStartPos.x >= halfX &&
            _currentIndex < _pageProvider!.getPageCount()) {
          _dragStartPos.x = rightRect.right;
          if (!_allowLastPageCurl &&
              _currentIndex >= _pageProvider!.getPageCount() - 1) {
            return false;
          }
          _startCurl(curlRight);
        }
      }
      // If we are in curl state, let this case clause flow through
      // to next one. We have pointer position and drag position defined
      // and this will create first render request given these points.
      if (_curlState == curlNone) {
        return false;
      }
    }

    if (action == actionDown || action == actionMove) {
      _updateCurlPos(_pointerPos);
      return true;
    }

    if (action == actionUp || action == actionCancel) {
      if (_curlState == curlLeft || _curlState == curlRight) {
        // Animation source is the point from where animation starts.
        // Also it's handled in a way we actually simulate touch events
        // meaning the output is exactly the same as if user drags the
        // page to other side.
        _animationSource.set(_pointerPos.mPos);
        _animationStartTime = DateTime.now().millisecondsSinceEpoch;

        // Given the explanation, here we decide whether to simulate
        // drag to left or right end.
        if ((_viewMode == CurlRenderer.showOnePage &&
                _pointerPos.mPos.x > (rightRect.left + rightRect.right) / 2) ||
            _viewMode == CurlRenderer.showTwoPages &&
                _pointerPos.mPos.x > rightRect.left) {
          // On right side target is always right page's right border.
          _animationTarget.set(_dragStartPos);
          _animationTarget.x =
              _renderer.getPageRect(CurlRenderer.pageRight).right;
          _animationTargetEvent = setCurlToRight;
        } else {
          // On left side target depends on visible pages.
          _animationTarget.set(_dragStartPos);
          if (_curlState == curlRight ||
              _viewMode == CurlRenderer.showTwoPages) {
            _animationTarget.x = leftRect.left;
          } else {
            _animationTarget.x = rightRect.left;
          }
          _animationTargetEvent = setCurlToLeft;
        }
        _animate = true;
        _requestRender();
      }
      return true;
    }

    return true;
  }

  /// 模拟一次「从页边按下 → 一路拖到对侧」的触摸：点击翻页 / 音量键翻页用。
  /// 动画本身还是走原版 onDrawFrame 那套（源点 = 按下点，目标 = 对侧边缘，300ms）。
  void turn(bool next) {
    if (_animate || _pageProvider == null) {
      return;
    }
    final RectF rightRect = _renderer.getPageRect(CurlRenderer.pageRight);
    final RectF leftRect = _renderer.getPageRect(CurlRenderer.pageLeft);
    final double midY = (rightRect.top + rightRect.bottom) / 2;

    if (next) {
      if (_currentIndex >= _pageProvider!.getPageCount() - 1) {
        return;
      }
      _pointerPos.mPos.x = rightRect.right;
      _pointerPos.mPos.y = midY;
      _dragStartPos.set(_pointerPos.mPos);
      _startCurl(curlRight);
      _animationSource.set(_dragStartPos);
      _animationTarget.set(_dragStartPos);
      _animationTarget.x = leftRect.left;
      _animationTargetEvent = setCurlToLeft;
    } else {
      if (_currentIndex <= 0) {
        return;
      }
      _pointerPos.mPos.x = _viewMode == CurlRenderer.showTwoPages
          ? leftRect.left
          : rightRect.left;
      _pointerPos.mPos.y = midY;
      _dragStartPos.set(_pointerPos.mPos);
      _startCurl(curlLeft);
      _animationSource.set(_dragStartPos);
      _animationTarget.set(_dragStartPos);
      _animationTarget.x = rightRect.right;
      _animationTargetEvent = setCurlToRight;
    }
    _animationStartTime = DateTime.now().millisecondsSinceEpoch;
    _animate = true;
    _requestRender();
  }

  /// 外部直接改页码时，先把正在进行的翻页收掉。
  void cancelCurl() {
    _curlState = curlNone;
    _animate = false;
  }

  /// Allow the last page to curl.
  void setAllowLastPageCurl(bool allowLastPageCurl) {
    _allowLastPageCurl = allowLastPageCurl;
  }

  /// Sets background color - or OpenGL clear color to be more precise. Color
  /// is a 32bit value consisting of 0xAARRGGBB.
  void setBackgroundColor(int color) {
    _renderer.setBackgroundColor(color);
    _requestRender();
  }

  /// 纸色：背面「纸背透印」那层纸色用它（见 CurlMesh.backWashAlpha）。
  void setPaperColor(ui.Color color) {
    for (final CurlMesh mesh in <CurlMesh>[_pageCurl, _pageLeft, _pageRight]) {
      mesh.paperColor = color;
    }
    _requestRender();
  }

  /// Sets _pageCurl curl position.
  void _setCurlPos(PointF curlPos, PointF curlDir, double radius) {
    // First reposition curl so that page doesn't 'rip off' from book.
    if (_curlState == curlRight ||
        (_curlState == curlLeft && _viewMode == CurlRenderer.showOnePage)) {
      final RectF pageRect = _renderer.getPageRect(CurlRenderer.pageRight);
      if (curlPos.x >= pageRect.right) {
        _pageCurl.reset();
        _requestRender();
        return;
      }
      if (curlPos.x < pageRect.left) {
        curlPos.x = pageRect.left;
      }
      if (curlDir.y != 0) {
        final double diffX = curlPos.x - pageRect.left;
        final double leftY = curlPos.y + (diffX * curlDir.x / curlDir.y);
        if (curlDir.y < 0 && leftY < pageRect.top) {
          curlDir.x = curlPos.y - pageRect.top;
          curlDir.y = pageRect.left - curlPos.x;
        } else if (curlDir.y > 0 && leftY > pageRect.bottom) {
          curlDir.x = pageRect.bottom - curlPos.y;
          curlDir.y = curlPos.x - pageRect.left;
        }
      }
    } else if (_curlState == curlLeft) {
      final RectF pageRect = _renderer.getPageRect(CurlRenderer.pageLeft);
      if (curlPos.x <= pageRect.left) {
        _pageCurl.reset();
        _requestRender();
        return;
      }
      if (curlPos.x > pageRect.right) {
        curlPos.x = pageRect.right;
      }
      if (curlDir.y != 0) {
        final double diffX = curlPos.x - pageRect.right;
        final double rightY = curlPos.y + (diffX * curlDir.x / curlDir.y);
        if (curlDir.y < 0 && rightY < pageRect.top) {
          curlDir.x = pageRect.top - curlPos.y;
          curlDir.y = curlPos.x - pageRect.right;
        } else if (curlDir.y > 0 && rightY > pageRect.bottom) {
          curlDir.x = curlPos.y - pageRect.bottom;
          curlDir.y = pageRect.right - curlPos.x;
        }
      }
    }

    // Finally normalize direction vector and do rendering.
    final double dist = math.sqrt(curlDir.x * curlDir.x + curlDir.y * curlDir.y);
    if (dist != 0) {
      curlDir.x /= dist;
      curlDir.y /= dist;
      _pageCurl.curl(curlPos.x, curlPos.y, curlDir.x, curlDir.y, radius);
    } else {
      _pageCurl.reset();
    }

    _requestRender();
  }

  /// Set current page index. Page indices are zero based values presenting
  /// page being shown on right side of the book.
  void setCurrentIndex(int index) {
    if (_pageProvider == null || index < 0) {
      _currentIndex = 0;
    } else {
      if (_allowLastPageCurl) {
        _currentIndex = math.min(index, _pageProvider!.getPageCount());
      } else {
        _currentIndex = math.min(index, _pageProvider!.getPageCount() - 1);
      }
    }
    updatePages();
    _requestRender();
  }

  /// If set to true, touch event pressure information is used to adjust curl
  /// radius.
  void setEnableTouchPressure(bool enableTouchPressure) {
    _enableTouchPressure = enableTouchPressure;
  }

  /// Set margins (or padding). Note: margins are proportional. Meaning a value
  /// of .1f will produce a 10% margin.
  void setMargins(double left, double top, double right, double bottom) {
    _renderer.setMargins(left, top, right, bottom);
  }

  /// Update/set page provider.
  void setPageProvider(CurlPageProvider pageProvider) {
    _pageProvider = pageProvider;
    _currentIndex = 0;
    updatePages();
    _requestRender();
  }

  /// Setter for whether left side page is rendered. This is useful mostly for
  /// situations where right (main) page is aligned to left side of screen and
  /// left page is not visible anyway.
  void setRenderLeftPage(bool renderLeftPage) {
    _renderLeftPage = renderLeftPage;
  }

  /// Sets view mode. Value can be either showOnePage or showTwoPages. In
  /// former case right page is made size of display, and in latter case two
  /// pages are laid on visible area.
  void setViewMode(int viewMode) {
    switch (viewMode) {
      case CurlRenderer.showOnePage:
        _viewMode = viewMode;
        _renderLeftPage = false;
        _pageLeft.setFlipTexture(true);
        _renderer.setViewMode(CurlRenderer.showOnePage);
        break;
      case CurlRenderer.showTwoPages:
        _viewMode = viewMode;
        _renderLeftPage = true;
        _pageLeft.setFlipTexture(false);
        _renderer.setViewMode(CurlRenderer.showTwoPages);
        break;
    }
  }

  /// Switches meshes and loads new bitmaps if available. Updated to support 2
  /// pages in landscape.
  void _startCurl(int page) {
    switch (page) {
      // Once right side page is curled, first right page is assigned into
      // curled page. And if there are more bitmaps available new bitmap is
      // loaded into right side mesh.
      case curlRight:
        // Remove meshes from renderer.
        _renderer.removeCurlMesh(_pageLeft);
        _renderer.removeCurlMesh(_pageRight);
        _renderer.removeCurlMesh(_pageCurl);

        // We are curling right page.
        final CurlMesh curl = _pageRight;
        _pageRight = _pageCurl;
        _pageCurl = curl;

        if (_currentIndex > 0) {
          _pageLeft.setFlipTexture(true);
          _pageLeft.setRect(_renderer.getPageRect(CurlRenderer.pageLeft));
          _pageLeft.reset();
          if (_renderLeftPage) {
            _renderer.addCurlMesh(_pageLeft);
          }
        }
        if (_currentIndex < _pageProvider!.getPageCount() - 1) {
          _updatePage(_pageRight.getTexturePage(), _currentIndex + 1);
          _pageRight.setRect(_renderer.getPageRect(CurlRenderer.pageRight));
          _pageRight.setFlipTexture(false);
          _pageRight.reset();
          _renderer.addCurlMesh(_pageRight);
        }

        // Add curled page to renderer.
        _pageCurl.setRect(_renderer.getPageRect(CurlRenderer.pageRight));
        _pageCurl.setFlipTexture(false);
        _pageCurl.reset();
        _renderer.addCurlMesh(_pageCurl);

        _curlState = curlRight;
        break;

      // On left side curl, left page is assigned to curled page. And if
      // there are more bitmaps available before currentIndex, new bitmap
      // is loaded into left page.
      case curlLeft:
        // Remove meshes from renderer.
        _renderer.removeCurlMesh(_pageLeft);
        _renderer.removeCurlMesh(_pageRight);
        _renderer.removeCurlMesh(_pageCurl);

        // We are curling left page.
        final CurlMesh curl = _pageLeft;
        _pageLeft = _pageCurl;
        _pageCurl = curl;

        if (_currentIndex > 1) {
          _updatePage(_pageLeft.getTexturePage(), _currentIndex - 2);
          _pageLeft.setFlipTexture(true);
          _pageLeft.setRect(_renderer.getPageRect(CurlRenderer.pageLeft));
          _pageLeft.reset();
          if (_renderLeftPage) {
            _renderer.addCurlMesh(_pageLeft);
          }
        }

        // If there is something to show on right page add it to renderer.
        if (_currentIndex < _pageProvider!.getPageCount()) {
          _pageRight.setFlipTexture(false);
          _pageRight.setRect(_renderer.getPageRect(CurlRenderer.pageRight));
          _pageRight.reset();
          _renderer.addCurlMesh(_pageRight);
        }

        // How dragging previous page happens depends on view mode.
        if (_viewMode == CurlRenderer.showOnePage ||
            (_curlState == curlLeft &&
                _viewMode == CurlRenderer.showTwoPages)) {
          _pageCurl.setRect(_renderer.getPageRect(CurlRenderer.pageRight));
          _pageCurl.setFlipTexture(false);
        } else {
          _pageCurl.setRect(_renderer.getPageRect(CurlRenderer.pageLeft));
          _pageCurl.setFlipTexture(true);
        }
        _pageCurl.reset();
        _renderer.addCurlMesh(_pageCurl);

        _curlState = curlLeft;
        break;
    }
  }

  /// Updates curl position.
  void _updateCurlPos(_PointerPosition pointerPos) {
    // Default curl radius.
    double radius = _renderer.getPageRect(CurlRenderer.pageRight).width / 3;
    radius *= math.max(1 - pointerPos.mPressure, 0);
    // NOTE: Here we set pointerPos to _curlPos. It might be a bit confusing
    // later to see e.g "_curlPos.x - _dragStartPos.x" used.
    _curlPos.set(pointerPos.mPos);

    // If curl happens on right page, or on left page on two page mode,
    // we'll calculate curl position from pointerPos.
    if (_curlState == curlRight ||
        (_curlState == curlLeft &&
            _viewMode == CurlRenderer.showTwoPages)) {
      _curlDir.x = _curlPos.x - _dragStartPos.x;
      _curlDir.y = _curlPos.y - _dragStartPos.y;
      final double dist = math.sqrt(
          _curlDir.x * _curlDir.x + _curlDir.y * _curlDir.y);

      // Adjust curl radius so that if page is dragged far enough on
      // opposite side, radius gets closer to zero.
      final double pageWidth =
          _renderer.getPageRect(CurlRenderer.pageRight).width;
      double curlLen = radius * math.pi;
      if (dist > (pageWidth * 2) - curlLen) {
        curlLen = math.max((pageWidth * 2) - dist, 0.0);
        radius = curlLen / math.pi;
      }

      // Actual curl position calculation.
      // （原版这里 dist==0 会 0/0 出 NaN —— 恰好从页边按下、还没拖动时；
      //   模拟翻页的起点正好就是这种情况，所以加了个 dist>0 的保护。）
      if (dist >= curlLen) {
        final double translate = (dist - curlLen) / 2;
        if (_viewMode == CurlRenderer.showTwoPages) {
          if (dist > 0) {
            _curlPos.x -= _curlDir.x * translate / dist;
          }
        } else {
          final double pageLeftX =
              _renderer.getPageRect(CurlRenderer.pageRight).left;
          radius = math.max(math.min(_curlPos.x - pageLeftX, radius), 0.0);
        }
        if (dist > 0) {
          _curlPos.y -= _curlDir.y * translate / dist;
        }
      } else {
        if (dist > 0) {
          final double angle = math.pi * math.sqrt(dist / curlLen);
          final double translate = radius * math.sin(angle);
          _curlPos.x += _curlDir.x * translate / dist;
          _curlPos.y += _curlDir.y * translate / dist;
        }
      }
    }
    // Otherwise we'll let curl follow pointer position.
    else if (_curlState == curlLeft) {
      // Adjust radius regarding how close to page edge we are.
      final double pageLeftX =
          _renderer.getPageRect(CurlRenderer.pageRight).left;
      radius = math.max(math.min(_curlPos.x - pageLeftX, radius), 0.0);

      final double pageRightX =
          _renderer.getPageRect(CurlRenderer.pageRight).right;
      _curlPos.x -= math.min(pageRightX - _curlPos.x, radius);
      _curlDir.x = _curlPos.x + _dragStartPos.x;
      _curlDir.y = _curlPos.y - _dragStartPos.y;
    }

    _setCurlPos(_curlPos, _curlDir, radius);
  }

  /// Updates given CurlPage via PageProvider for page located at index.
  void _updatePage(CurlPage page, int index) {
    // First reset page to initial state.
    page.reset();
    // Ask page provider to fill it up with bitmaps and colors.
    _pageProvider!.updatePage(page, _pageBitmapWidth, _pageBitmapHeight, index);
  }

  /// Updates bitmaps for page meshes.
  void updatePages() {
    if (_pageProvider == null ||
        _pageBitmapWidth <= 0 ||
        _pageBitmapHeight <= 0) {
      return;
    }

    // Remove meshes from renderer.
    _renderer.removeCurlMesh(_pageLeft);
    _renderer.removeCurlMesh(_pageRight);
    _renderer.removeCurlMesh(_pageCurl);

    int leftIdx = _currentIndex - 1;
    int rightIdx = _currentIndex;
    int curlIdx = -1;
    if (_curlState == curlLeft) {
      curlIdx = leftIdx;
      --leftIdx;
    } else if (_curlState == curlRight) {
      curlIdx = rightIdx;
      ++rightIdx;
    }

    if (rightIdx >= 0 && rightIdx < _pageProvider!.getPageCount()) {
      _updatePage(_pageRight.getTexturePage(), rightIdx);
      _pageRight.setFlipTexture(false);
      _pageRight.setRect(_renderer.getPageRect(CurlRenderer.pageRight));
      _pageRight.reset();
      _renderer.addCurlMesh(_pageRight);
    }
    if (leftIdx >= 0 && leftIdx < _pageProvider!.getPageCount()) {
      _updatePage(_pageLeft.getTexturePage(), leftIdx);
      _pageLeft.setFlipTexture(true);
      _pageLeft.setRect(_renderer.getPageRect(CurlRenderer.pageLeft));
      _pageLeft.reset();
      if (_renderLeftPage) {
        _renderer.addCurlMesh(_pageLeft);
      }
    }
    if (curlIdx >= 0 && curlIdx < _pageProvider!.getPageCount()) {
      _updatePage(_pageCurl.getTexturePage(), curlIdx);

      if (_curlState == curlRight) {
        _pageCurl.setFlipTexture(true);
        _pageCurl.setRect(_renderer.getPageRect(CurlRenderer.pageRight));
      } else {
        _pageCurl.setFlipTexture(false);
        _pageCurl.setRect(_renderer.getPageRect(CurlRenderer.pageLeft));
      }

      _pageCurl.reset();
      _renderer.addCurlMesh(_pageCurl);
    }
  }
}
