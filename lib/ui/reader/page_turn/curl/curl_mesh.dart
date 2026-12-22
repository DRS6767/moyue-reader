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
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'curl_page.dart';
import 'curl_renderer.dart';

/// CurlMesh —— 原版 `fi.harism.curl.CurlMesh` 的 Dart 移植。
///
/// 网格算法（把一张矩形纸按「卷」切开、卷到半圆柱上、再把翻过去的那半镜像
/// 回来）逐段照搬原版：旋转矩形 → 4 条边索引 → 扫描线 → 三类顶点（未翻 / 卷内 /
/// 完全翻过去）→ triangle strip，临时顶点池、阴影顶点也都保持原样。
///
/// 只有「画」这一步从 GL 换成了 Flutter 的 `Canvas.drawVertices`：
///   · 顶点：原版 glVertexPointer(3) —— 这里取 (x, y) 换算成画布像素（z 只参与
///     正背面判定和阴影计算，不进缓冲）；
///   · 颜色：原版 glColorPointer(4) 的 float —— 这里换算成 ARGB int；
///   · 贴图：原版 GL_NEAREST + GL_MODULATE —— 这里 ImageShader + BlendMode.modulate
///     （贴图 × 顶点色，等价 GL_MODULATE）；贴图坐标在画的时候换算成贴图像素
///     （ImageShader 的 localMatrix 在 drawVertices 里不生效，实测只有「贴图坐标
///     直接给像素 + 单位矩阵」才能把整张贴图铺开）；
///   · 混合：原版 SRC_ALPHA / ONE_MINUS_SRC_ALPHA —— 这里 Paint 默认 srcOver。
///
/// 与原版唯一的算法差异：背面贴图的贴图坐标做了左右翻转（见 [curl] / [reset]
/// 里的注释）。原版约定「背面贴图由宿主预先镜像好」（几何上背面总是被镜像着画），
/// 阅读器的页面截图是正的，所以在网格里翻一次，屏幕上才是正的。
class CurlMesh {
  // Flag for rendering some lines used for developing. Shows
  // curl position and one for the direction from the
  // position given. Comes handy once playing around with different
  // ways for following pointer.
  static const bool drawCurlPosition = false;
  // Flag for drawing polygon outlines. Using this flag crashes on emulator
  // due to reason unknown to me. Leaving it here anyway as seeing polygon
  // outlines gives good insight how original rectangle is divided.
  static const bool drawPolygonOutlines = false;
  // Flag for enabling shadow rendering.
  static const bool drawShadow = true;
  // Flag for texture rendering. While this is likely something you
  // don't want to do it's been used for development purposes as texture
  // rendering is rather slow on emulator.
  static const bool drawTexture = true;

  // Colors for shadow. Inner one is the color drawn next to surface where
  // shadowed area starts and outer one is color shadow ends to.
  static const List<double> shadowInnerColor = <double>[0, 0, 0, .5];
  static const List<double> shadowOuterColor = <double>[0, 0, 0, .0];

  // Let's avoid using 'new' as much as possible. Meaning we introduce arrays
  // once here and reuse them on runtime.
  late final _CurlArray<_ShadowVertex> _arrDropShadowVertices;
  final _CurlArray<_Vertex> _arrIntersections = _CurlArray<_Vertex>(2);
  final _CurlArray<_Vertex> _arrOutputVertices = _CurlArray<_Vertex>(7);
  final _CurlArray<_Vertex> _arrRotatedVertices = _CurlArray<_Vertex>(4);
  final _CurlArray<double> _arrScanLines = _CurlArray<double>(12);
  late final _CurlArray<_ShadowVertex> _arrSelfShadowVertices;
  late final _CurlArray<_ShadowVertex> _arrTempShadowVertices;
  final _CurlArray<_Vertex> _arrTempVertices = _CurlArray<_Vertex>(11);

  // Buffers for feeding rasterizer.
  late Float32List _bufVertices; // xyz
  late Float32List _bufTexCoords; // uv
  late Float32List _bufColors; // rgba (float)
  late Float32List _bufShadowVertices;
  late Float32List _bufShadowColors;
  // 画的时候用：视图坐标 → 画布像素的 2D 位置 / ARGB 颜色 / 贴图像素坐标
  // （复用，避免每帧 new）。
  late Float32List _scratchPositions;
  late Int32List _scratchColors;
  late Float32List _scratchTexCoords;
  late Float32List _scratchShadowPositions;
  late Int32List _scratchShadowColors;

  int _bufCount = 0;
  int _shadowBufCount = 0;
  int _dropShadowCount = 0;

  // Boolean for 'flipping' texture sideways.
  bool _flipTexture = false;

  /// 纸背透印：被翻起那一面（背面）画完贴图后压一层纸色，字透过来是淡的。
  /// 口径照抄仿真翻页 `_paintMirror()` 的 `drawPaint(paperColor alpha .70)`。
  /// 想看清一点 / 完全不要这一层，改这个数就行（0 或 false 即关）。
  static const double backWashAlpha = .70;

  /// 纸色（宿主按主题喂，深色主题下才不会是「白纸压黑字」）。
  ui.Color paperColor = const ui.Color(0xFFFFFFFF);
  // Maximum number of split lines used for creating a curl.
  final int _maxCurlSplits;

  // Bounding rectangle for this mesh. _rectangle[0] = top-left corner,
  // _rectangle[1] = bottom-left, _rectangle[2] = top-right and _rectangle[3]
  // bottom-right.
  final List<_Vertex> _rectangle =
      <_Vertex>[_Vertex(), _Vertex(), _Vertex(), _Vertex()];
  int _selfShadowCount = 0;

  final CurlPage _texturePage = CurlPage();
  // 贴图在 POT 画布里的有效范围（right / bottom）。Flutter 侧不补 POT，恒为 1。
  static const double _textureRectFront = 1.0;
  static const double _textureRectBack = 1.0;

  int _verticesCountBack = 0;
  int _verticesCountFront = 0;

  /// Constructor for mesh object.
  ///
  /// [maxCurlSplits] Maximum number curl can be divided into. The bigger the
  /// value the smoother curl will be. With the cost of having more polygons
  /// for drawing.
  CurlMesh(int maxCurlSplits) : _maxCurlSplits = maxCurlSplits < 1 ? 1 : maxCurlSplits {
    for (int i = 0; i < 7 + 4; ++i) {
      _arrTempVertices.add(_Vertex());
    }

    if (drawShadow) {
      _arrSelfShadowVertices = _CurlArray<_ShadowVertex>((_maxCurlSplits + 2) * 2);
      _arrDropShadowVertices = _CurlArray<_ShadowVertex>((_maxCurlSplits + 2) * 2);
      _arrTempShadowVertices = _CurlArray<_ShadowVertex>((_maxCurlSplits + 2) * 2);
      for (int i = 0; i < (_maxCurlSplits + 2) * 2; ++i) {
        _arrTempShadowVertices.add(_ShadowVertex());
      }
    }

    // Set up shadow penumbra direction to each vertex. We do fake 'self
    // shadow' calculations based on this information.
    _rectangle[0].mPenumbraX = -1;
    _rectangle[1].mPenumbraX = -1;
    _rectangle[1].mPenumbraY = -1;
    _rectangle[3].mPenumbraY = -1;
    _rectangle[0].mPenumbraY = 1;
    _rectangle[2].mPenumbraX = 1;
    _rectangle[2].mPenumbraY = 1;
    _rectangle[3].mPenumbraX = 1;

    // There are 4 vertices from bounding rect, max 2 from adding split line
    // to two corners and curl consists of max _maxCurlSplits lines each
    // outputting 2 vertices.
    final int maxVerticesCount = 4 + 2 + (2 * _maxCurlSplits);
    _bufVertices = Float32List(maxVerticesCount * 3);
    _bufTexCoords = Float32List(maxVerticesCount * 2);
    _bufColors = Float32List(maxVerticesCount * 4);
    _scratchPositions = Float32List(maxVerticesCount * 2);
    _scratchColors = Int32List(maxVerticesCount);
    _scratchTexCoords = Float32List(maxVerticesCount * 2);

    if (drawShadow) {
      final int maxShadowVerticesCount = (_maxCurlSplits + 2) * 2 * 2;
      _bufShadowVertices = Float32List(maxShadowVerticesCount * 3);
      _bufShadowColors = Float32List(maxShadowVerticesCount * 4);
      _scratchShadowPositions = Float32List(maxShadowVerticesCount * 2);
      _scratchShadowColors = Int32List(maxShadowVerticesCount);
      _dropShadowCount = _selfShadowCount = 0;
    }
  }

  /// Adds vertex to buffers.
  void _addVertex(_Vertex vertex) {
    if (_bufCount >= _bufColors.length ~/ 4) {
      _growVertexBuffers();
    }
    final int i = _bufCount;
    _bufVertices[i * 3] = vertex.mPosX;
    _bufVertices[i * 3 + 1] = vertex.mPosY;
    _bufVertices[i * 3 + 2] = vertex.mPosZ;
    _bufColors[i * 4] = vertex.mColorFactor * _red(vertex.mColor) / 255.0;
    _bufColors[i * 4 + 1] = vertex.mColorFactor * _green(vertex.mColor) / 255.0;
    _bufColors[i * 4 + 2] = vertex.mColorFactor * _blue(vertex.mColor) / 255.0;
    _bufColors[i * 4 + 3] = _alpha(vertex.mColor) / 255.0;
    if (drawTexture) {
      _bufTexCoords[i * 2] = vertex.mTexX;
      _bufTexCoords[i * 2 + 1] = vertex.mTexY;
    }
    _bufCount++;
  }

  /// 原版是定长 FloatBuffer，容量按算法上限算死；这里只做兜底扩容，正常不会触发。
  void _growVertexBuffers() {
    final int capacity = _bufColors.length ~/ 4;
    final int next = capacity * 2;
    final Float32List v = Float32List(next * 3)..setAll(0, _bufVertices);
    final Float32List t = Float32List(next * 2)..setAll(0, _bufTexCoords);
    final Float32List c = Float32List(next * 4)..setAll(0, _bufColors);
    final Float32List sp = Float32List(next * 2);
    final Int32List sc = Int32List(next);
    final Float32List st = Float32List(next * 2);
    _bufVertices = v;
    _bufTexCoords = t;
    _bufColors = c;
    _scratchPositions = sp;
    _scratchColors = sc;
    _scratchTexCoords = st;
  }

  void _growShadowBuffers() {
    final int capacity = _bufShadowColors.length ~/ 4;
    final int next = capacity * 2;
    final Float32List v = Float32List(next * 3)..setAll(0, _bufShadowVertices);
    final Float32List c = Float32List(next * 4)..setAll(0, _bufShadowColors);
    final Float32List sp = Float32List(next * 2);
    final Int32List sc = Int32List(next);
    _bufShadowVertices = v;
    _bufShadowColors = c;
    _scratchShadowPositions = sp;
    _scratchShadowColors = sc;
  }

  _Vertex _takeVertex() =>
      _arrTempVertices.size > 0 ? _arrTempVertices.remove(0) : _Vertex();

  _Vertex _peekTempVertex() {
    if (_arrTempVertices.size == 0) {
      _arrTempVertices.add(_Vertex());
    }
    return _arrTempVertices.get(0);
  }

  _ShadowVertex _takeShadowVertex() => _arrTempShadowVertices.size > 0
      ? _arrTempShadowVertices.remove(0)
      : _ShadowVertex();

  /// Sets curl for this mesh.
  ///
  /// [curlPosX] / [curlPosY] Position for curl 'center'. Can be any point on
  /// line collinear to curl.
  /// [curlDirX] / [curlDirY] Curl direction, should be normalized.
  /// [radius] Radius of curl.
  void curl(double curlPosX, double curlPosY, double curlDirX, double curlDirY,
      double radius) {
    // Actual 'curl' implementation starts here.
    _bufCount = 0;

    // Calculate curl angle from direction.
    double curlAngle = math.acos(curlDirX);
    curlAngle = curlDirY > 0 ? -curlAngle : curlAngle;

    // Initiate rotated rectangle which's is translated to curlPos and
    // rotated so that curl direction heads to right (1,0). Vertices are
    // ordered in ascending order based on x -coordinate at the same time.
    // And using y -coordinate in very rare case in which two vertices have
    // same x -coordinate.
    _arrTempVertices.addAll(_arrRotatedVertices);
    _arrRotatedVertices.clear();
    for (int i = 0; i < 4; ++i) {
      final _Vertex v = _takeVertex();
      v.set(_rectangle[i]);
      v.translate(-curlPosX, -curlPosY);
      v.rotateZ(-curlAngle);
      int j = 0;
      for (; j < _arrRotatedVertices.size; ++j) {
        final _Vertex v2 = _arrRotatedVertices.get(j);
        if (v.mPosX > v2.mPosX) {
          break;
        }
        if (v.mPosX == v2.mPosX && v.mPosY > v2.mPosY) {
          break;
        }
      }
      _arrRotatedVertices.addAt(j, v);
    }

    // Rotated rectangle lines/vertex indices. We need to find bounding
    // lines for rotated rectangle. After sorting vertices according to
    // their x -coordinate we don't have to worry about vertices at indices
    // 0 and 1. But due to inaccuracy it's possible vertex 3 is not the
    // opposing corner from vertex 0. So we are calculating distance from
    // vertex 0 to vertices 2 and 3 - and altering line indices if needed.
    // Also vertices/lines are given in an order first one has x -coordinate
    // at least the latter one. This property is used in _getIntersections to
    // see if there is an intersection.
    final List<List<int>> lines = <List<int>>[
      <int>[0, 1],
      <int>[0, 2],
      <int>[1, 3],
      <int>[2, 3],
    ];
    {
      final _Vertex v0 = _arrRotatedVertices.get(0);
      final _Vertex v2 = _arrRotatedVertices.get(2);
      final _Vertex v3 = _arrRotatedVertices.get(3);
      final double dist2 = math.sqrt((v0.mPosX - v2.mPosX) *
              (v0.mPosX - v2.mPosX) +
          (v0.mPosY - v2.mPosY) * (v0.mPosY - v2.mPosY));
      final double dist3 = math.sqrt((v0.mPosX - v3.mPosX) *
              (v0.mPosX - v3.mPosX) +
          (v0.mPosY - v3.mPosY) * (v0.mPosY - v3.mPosY));
      if (dist2 > dist3) {
        lines[1][1] = 3;
        lines[2][1] = 2;
      }
    }

    _verticesCountFront = _verticesCountBack = 0;

    if (drawShadow) {
      _arrTempShadowVertices.addAll(_arrDropShadowVertices);
      _arrTempShadowVertices.addAll(_arrSelfShadowVertices);
      _arrDropShadowVertices.clear();
      _arrSelfShadowVertices.clear();
    }

    // Length of 'curl' curve.
    final double curlLength = math.pi * radius;
    // Calculate scan lines.
    _arrScanLines.clear();
    if (_maxCurlSplits > 0) {
      _arrScanLines.add(0.0);
    }
    for (int i = 1; i < _maxCurlSplits; ++i) {
      _arrScanLines.add((-curlLength * i) / (_maxCurlSplits - 1));
    }
    // As _arrRotatedVertices is ordered regarding x -coordinate, adding
    // this scan line produces scan area picking up vertices which are
    // rotated completely. One could say 'until infinity'.
    _arrScanLines.add(_arrRotatedVertices.get(3).mPosX - 1);

    // Start from right most vertex. Pretty much the same as first scan area
    // is starting from 'infinity'.
    double scanXmax = _arrRotatedVertices.get(0).mPosX + 1;

    for (int i = 0; i < _arrScanLines.size; ++i) {
      // Once we have scanXmin and scanXmax we have a scan area to start
      // working with.
      final double scanXmin = _arrScanLines.get(i);
      // First iterate 'original' rectangle vertices within scan area.
      for (int j = 0; j < _arrRotatedVertices.size; ++j) {
        final _Vertex v = _arrRotatedVertices.get(j);
        // Test if vertex lies within this scan area.
        if (v.mPosX >= scanXmin && v.mPosX <= scanXmax) {
          // Pop out a vertex from temp vertices.
          final _Vertex n = _takeVertex();
          n.set(v);
          // This is done solely for triangulation reasons. Given a
          // rotated rectangle it has max 2 vertices having
          // intersection.
          final _CurlArray<_Vertex> intersections =
              _getIntersections(_arrRotatedVertices, lines, n.mPosX);
          // In a sense one could say we're adding vertices always in
          // two, positioned at the ends of intersecting line. And for
          // triangulation to work properly they are added based on y
          // -coordinate. And this if-else is doing it for us.
          if (intersections.size == 1 && intersections.get(0).mPosY > v.mPosY) {
            // In case intersecting vertex is higher add it first.
            _arrOutputVertices.addAll(intersections);
            _arrOutputVertices.add(n);
          } else if (intersections.size <= 1) {
            // Otherwise add original vertex first.
            _arrOutputVertices.add(n);
            _arrOutputVertices.addAll(intersections);
          } else {
            // There should never be more than 1 intersecting
            // vertex. But if it happens as a fallback simply skip
            // everything.
            _arrTempVertices.add(n);
            _arrTempVertices.addAll(intersections);
          }
        }
      }

      // Search for scan line intersections.
      final _CurlArray<_Vertex> intersections =
          _getIntersections(_arrRotatedVertices, lines, scanXmin);

      // We expect to get 0 or 2 vertices. In rare cases there's only one
      // but in general given a scan line intersecting rectangle there
      // should be 2 intersecting vertices.
      if (intersections.size == 2) {
        // There were two intersections, add them based on y
        // -coordinate, higher first, lower last.
        final _Vertex v1 = intersections.get(0);
        final _Vertex v2 = intersections.get(1);
        if (v1.mPosY < v2.mPosY) {
          _arrOutputVertices.add(v2);
          _arrOutputVertices.add(v1);
        } else {
          _arrOutputVertices.addAll(intersections);
        }
      } else if (intersections.size != 0) {
        // This happens in a case in which there is a original vertex
        // exactly at scan line or something went very much wrong if
        // there are 3+ vertices. What ever the reason just return the
        // vertices to temp vertices for later use.
        _arrTempVertices.addAll(intersections);
      }

      // Add vertices found during this iteration to vertex etc buffers.
      while (_arrOutputVertices.size > 0) {
        final _Vertex v = _arrOutputVertices.remove(0);
        _arrTempVertices.add(v);

        // Local texture front-facing flag.
        bool textureFront;

        // Untouched vertices.
        if (i == 0) {
          textureFront = true;
          _verticesCountFront++;
        }
        // 'Completely' rotated vertices.
        else if (i == _arrScanLines.size - 1 || curlLength == 0) {
          v.mPosX = -(curlLength + v.mPosX);
          v.mPosZ = 2 * radius;
          v.mPenumbraX = -v.mPenumbraX;

          textureFront = false;
          _verticesCountBack++;
        }
        // Vertex lies within 'curl'.
        else {
          // Even though it's not obvious from the if-else clause,
          // here v.mPosX is between [-curlLength, 0]. And we can do
          // calculations around a half cylinder.
          final double rotY = math.pi * (v.mPosX / curlLength);
          v.mPosX = radius * math.sin(rotY);
          v.mPosZ = radius - (radius * math.cos(rotY));
          v.mPenumbraX *= math.cos(rotY);
          // Map color multiplier to [.1f, 1f] range.
          v.mColorFactor = .1 + .9 * math.sqrt(math.sin(rotY) + 1);

          if (v.mPosZ >= radius) {
            textureFront = false;
            _verticesCountBack++;
          } else {
            textureFront = true;
            _verticesCountFront++;
          }
        }

        // We use local textureFront for flipping backside texture
        // locally. Plus additionally if mesh is in flip texture mode,
        // we'll make the procedure "backwards". Also, until this point,
        // texture coordinates are within [0, 1] range so we'll adjust
        // them to final texture coordinates too.
        if (textureFront != _flipTexture) {
          v.mTexX *= _textureRectFront;
          v.mTexY *= _textureRectFront;
          v.mColor = _texturePage.getColor(CurlPage.sideFront);
        } else {
          // 原版这里是 `v.mTexX *= mTextureRectBack.right`。
          //
          // 背面贴图在几何上总是被镜像着画（翻过去的那半张、以及左页 flipTexture
          // 的贴图坐标）。宿主的约定分两种：
          //   · 正反**同一张**图（正在被翻起来的那张纸，见 CurlPage.sideBoth）：
          //     照原版，贴图坐标不翻 —— 于是屏幕上就是「这张纸自己的镜像」，
          //     跟仿真翻页 _paintMirror() 掀起来看到的一样（字是反的）。
          //   · 正反**不同**图（双页静止的左页）：宿主给的是正向的左半页，
          //     第 456 行的注释说的那套，这里翻一次屏幕上才是正的。
          if (_texturePage.hasBackTexture()) {
            v.mTexX = _textureRectBack - v.mTexX;
          } else {
            v.mTexX *= _textureRectBack;
          }
          v.mTexY *= _textureRectBack;
          v.mColor = _texturePage.getColor(CurlPage.sideBack);
        }

        // Move vertex back to 'world' coordinates.
        v.rotateZ(curlAngle);
        v.translate(curlPosX, curlPosY);
        _addVertex(v);

        // Drop shadow is cast 'behind' the curl.
        if (drawShadow && v.mPosZ > 0 && v.mPosZ <= radius) {
          final _ShadowVertex sv = _takeShadowVertex();
          sv.mPosX = v.mPosX;
          sv.mPosY = v.mPosY;
          sv.mPosZ = v.mPosZ;
          sv.mPenumbraX = (v.mPosZ / 2) * -curlDirX;
          sv.mPenumbraY = (v.mPosZ / 2) * -curlDirY;
          sv.mPenumbraColor = v.mPosZ / radius;
          final int idx = (_arrDropShadowVertices.size + 1) ~/ 2;
          _arrDropShadowVertices.addAt(idx, sv);
        }
        // Self shadow is cast partly over mesh.
        if (drawShadow && v.mPosZ > radius) {
          final _ShadowVertex sv = _takeShadowVertex();
          sv.mPosX = v.mPosX;
          sv.mPosY = v.mPosY;
          sv.mPosZ = v.mPosZ;
          sv.mPenumbraX = ((v.mPosZ - radius) / 3) * v.mPenumbraX;
          sv.mPenumbraY = ((v.mPosZ - radius) / 3) * v.mPenumbraY;
          sv.mPenumbraColor = (v.mPosZ - radius) / (2 * radius);
          final int idx = (_arrSelfShadowVertices.size + 1) ~/ 2;
          _arrSelfShadowVertices.addAt(idx, sv);
        }
      }

      // Switch scanXmin as scanXmax for next iteration.
      scanXmax = scanXmin;
    }

    // Add shadow Vertices.
    if (drawShadow) {
      _shadowBufCount = 0;
      _dropShadowCount = 0;
      for (int i = 0; i < _arrDropShadowVertices.size; ++i) {
        _putShadowVertex(_arrDropShadowVertices.get(i));
        _dropShadowCount += 2;
      }
      _selfShadowCount = 0;
      for (int i = 0; i < _arrSelfShadowVertices.size; ++i) {
        _putShadowVertex(_arrSelfShadowVertices.get(i));
        _selfShadowCount += 2;
      }
    }
  }

  void _putShadowVertex(_ShadowVertex sv) {
    if (_shadowBufCount + 2 > _bufShadowColors.length ~/ 4) {
      _growShadowBuffers();
    }
    final int i = _shadowBufCount;
    _bufShadowVertices[i * 3] = sv.mPosX;
    _bufShadowVertices[i * 3 + 1] = sv.mPosY;
    _bufShadowVertices[i * 3 + 2] = sv.mPosZ;
    _bufShadowVertices[i * 3 + 3] = sv.mPosX + sv.mPenumbraX;
    _bufShadowVertices[i * 3 + 4] = sv.mPosY + sv.mPenumbraY;
    _bufShadowVertices[i * 3 + 5] = sv.mPosZ;
    for (int j = 0; j < 4; ++j) {
      final double color = shadowOuterColor[j] +
          (shadowInnerColor[j] - shadowOuterColor[j]) * sv.mPenumbraColor;
      _bufShadowColors[i * 4 + j] = color;
    }
    for (int j = 0; j < 4; ++j) {
      _bufShadowColors[i * 4 + 4 + j] = shadowOuterColor[j];
    }
    _shadowBufCount += 2;
  }

  /// Calculates intersections for given scan line.
  _CurlArray<_Vertex> _getIntersections(
      _CurlArray<_Vertex> vertices, List<List<int>> lineIndices, double scanX) {
    _arrIntersections.clear();
    // Iterate through rectangle lines each re-presented as a pair of
    // vertices.
    for (int j = 0; j < lineIndices.length; j++) {
      final _Vertex v1 = vertices.get(lineIndices[j][0]);
      final _Vertex v2 = vertices.get(lineIndices[j][1]);
      // Here we expect that v1.mPosX >= v2.mPosX and wont do intersection
      // test the opposite way.
      if (v1.mPosX > scanX && v2.mPosX < scanX) {
        // There is an intersection, calculate coefficient telling 'how
        // far' scanX is from v2.
        final double c = (scanX - v2.mPosX) / (v1.mPosX - v2.mPosX);
        final _Vertex n = _takeVertex();
        n.set(v2);
        n.mPosX = scanX;
        n.mPosY += (v1.mPosY - v2.mPosY) * c;
        if (drawTexture) {
          n.mTexX += (v1.mTexX - v2.mTexX) * c;
          n.mTexY += (v1.mTexY - v2.mTexY) * c;
        }
        if (drawShadow) {
          n.mPenumbraX += (v1.mPenumbraX - v2.mPenumbraX) * c;
          n.mPenumbraY += (v1.mPenumbraY - v2.mPenumbraY) * c;
        }
        _arrIntersections.add(n);
      }
    }
    return _arrIntersections;
  }

  /// Getter for textures page for this mesh.
  CurlPage getTexturePage() => _texturePage;

  /// 当前这个网格画出来需要的两张贴图是否都到位。
  /// 平铺（没卷）时只画正面那一道；卷起来时正反两面都要。
  bool get texturesReady {
    final bool hasBack = _texturePage.hasBackTexture();
    final ui.Image? frontPass = (!_flipTexture || !hasBack)
        ? _texturePage.frontTexture
        : _texturePage.backTexture;
    if (frontPass == null) {
      return false;
    }
    if (_verticesCountBack > 0) {
      final ui.Image? backPass = (_flipTexture || !hasBack)
          ? _texturePage.frontTexture
          : _texturePage.backTexture;
      if (backPass == null) {
        return false;
      }
    }
    return true;
  }

  /// Renders our page curl mesh.
  void draw(ui.Canvas canvas, CurlRenderer renderer) {
    final bool textureBack = _texturePage.hasBackTexture();
    final ui.Image? frontImage = (!_flipTexture || !textureBack)
        ? _texturePage.frontTexture
        : _texturePage.backTexture;
    final ui.Image? backImage = (_flipTexture || !textureBack)
        ? _texturePage.frontTexture
        : _texturePage.backTexture;

    // Drop shadow is cast 'behind' the curl —— 原版最先画（在纸的下面）。
    if (drawShadow && _dropShadowCount >= 3) {
      _drawShadowStrip(canvas, renderer, 0, _dropShadowCount);
    }

    // Draw front facing blank vertices + texture.
    if (_verticesCountFront >= 3) {
      _drawStrip(canvas, renderer, 0, _verticesCountFront, frontImage);
    }

    final int backStartIdx = math.max(0, _verticesCountFront - 2);
    final int backCount =
        _verticesCountFront + _verticesCountBack - backStartIdx;
    // Draw back facing blank vertices + texture.
    if (backCount >= 3) {
      // 只有「正反同一张图」（单页：纸背透印）才压纸色；平板双页的背面是
      // 相邻那一页本身，跟真书一样是实的，不能压淡。
      _drawStrip(canvas, renderer, backStartIdx, backCount, backImage,
          wash: !textureBack);
    }

    // Self shadow is cast partly over mesh —— 原版最后画（压在纸的上面）。
    if (drawShadow && _selfShadowCount >= 3) {
      _drawShadowStrip(
          canvas, renderer, _dropShadowCount, _selfShadowCount);
    }
  }

  void _drawStrip(ui.Canvas canvas, CurlRenderer renderer, int start, int count,
      ui.Image? image, {bool wash = false}) {
    final Float32List positions =
        Float32List.sublistView(_scratchPositions, 0, count * 2);
    final Int32List colors = Int32List.sublistView(_scratchColors, 0, count);
    for (int i = 0; i < count; ++i) {
      final int v = start + i;
      positions[i * 2] = renderer.toPixelX(_bufVertices[v * 3]);
      positions[i * 2 + 1] = renderer.toPixelY(_bufVertices[v * 3 + 1]);
      colors[i] = _argbOf(_bufColors, v);
    }
    // 贴图坐标在网格里是 [0,1] 归一化的（原版靠 POT 画布里的有效范围），
    // 这里换算成贴图像素再喂给 ImageShader —— 实测 drawVertices 不吃 shader 的
    // localMatrix，只有「像素坐标 + 单位矩阵」才能把整张贴图铺开。
    Float32List? texCoords;
    if (drawTexture && image != null) {
      final double tw = image.width.toDouble();
      final double th = image.height.toDouble();
      texCoords = Float32List.sublistView(_scratchTexCoords, 0, count * 2);
      for (int i = 0; i < count; ++i) {
        final int v = start + i;
        texCoords[i * 2] = _bufTexCoords[v * 2] * tw;
        texCoords[i * 2 + 1] = _bufTexCoords[v * 2 + 1] * th;
      }
    }
    final ui.Vertices vertices = ui.Vertices.raw(
      ui.VertexMode.triangleStrip,
      positions,
      textureCoordinates: texCoords,
      colors: colors,
    );
    // 原版：glDisable(GL_TEXTURE_2D) + glDrawArrays —— 纯色通道。
    canvas.drawVertices(vertices, ui.BlendMode.dst, _blankPaint);
    if (texCoords != null) {
      // 原版：GL_MODULATE（贴图 × 顶点色）。
      final ui.Paint paint = ui.Paint()..shader = _shaderFor(image!);
      canvas.drawVertices(vertices, ui.BlendMode.modulate, paint);
    }
    if (wash && backWashAlpha > 0) {
      // 纸背透印：同一片三角形再铺一层纸色（drawVertices 无顶点色时用
      // Paint.color 当纯色，实测有效），把背面的字压淡。
      canvas.drawVertices(
        ui.Vertices.raw(ui.VertexMode.triangleStrip, positions),
        ui.BlendMode.srcOver,
        ui.Paint()..color = paperColor.withValues(alpha: backWashAlpha),
      );
    }
  }

  void _drawShadowStrip(
      ui.Canvas canvas, CurlRenderer renderer, int start, int count) {
    final Float32List positions =
        Float32List.sublistView(_scratchShadowPositions, 0, count * 2);
    final Int32List colors =
        Int32List.sublistView(_scratchShadowColors, 0, count);
    for (int i = 0; i < count; ++i) {
      final int v = start + i;
      positions[i * 2] = renderer.toPixelX(_bufShadowVertices[v * 3]);
      positions[i * 2 + 1] = renderer.toPixelY(_bufShadowVertices[v * 3 + 1]);
      colors[i] = _argbOf(_bufShadowColors, v);
    }
    final ui.Vertices vertices = ui.Vertices.raw(
      ui.VertexMode.triangleStrip,
      positions,
      colors: colors,
    );
    canvas.drawVertices(vertices, ui.BlendMode.dst, _shadowPaint);
  }

  static final ui.Paint _blankPaint = ui.Paint();
  static final ui.Paint _shadowPaint = ui.Paint();

  static final Float64List _identityMatrix = Float64List.fromList(<double>[
    1, 0, 0, 0, //
    0, 1, 0, 0, //
    0, 0, 1, 0, //
    0, 0, 0, 1, //
  ]);

  /// 贴图坐标已经在 [_drawStrip] 里换算成贴图像素，这里给单位矩阵就行。
  static ui.Shader _shaderFor(ui.Image image) => ui.ImageShader(
        image,
        ui.TileMode.clamp,
        ui.TileMode.clamp,
        _identityMatrix,
        filterQuality: ui.FilterQuality.medium,
      );

  static int _argbOf(Float32List buf, int v) {
    final int base = v * 4;
    final int r = (buf[base] * 255).round().clamp(0, 255);
    final int g = (buf[base + 1] * 255).round().clamp(0, 255);
    final int b = (buf[base + 2] * 255).round().clamp(0, 255);
    final int a = (buf[base + 3] * 255).round().clamp(0, 255);
    return (a << 24) | (r << 16) | (g << 8) | b;
  }

  static int _red(int color) => (color >> 16) & 0xFF;

  static int _green(int color) => (color >> 8) & 0xFF;

  static int _blue(int color) => color & 0xFF;

  static int _alpha(int color) => (color >> 24) & 0xFF;

  /// Resets mesh to 'initial' state. Meaning this mesh will draw a plain
  /// textured rectangle after call to this method.
  void reset() {
    _bufCount = 0;
    for (int i = 0; i < 4; ++i) {
      final _Vertex tmp = _peekTempVertex();
      tmp.set(_rectangle[i]);

      if (_flipTexture) {
        // 同 [curl]：背面贴图坐标左右翻一次。
        tmp.mTexX = _textureRectBack - tmp.mTexX;
        tmp.mTexY *= _textureRectBack;
        tmp.mColor = _texturePage.getColor(CurlPage.sideBack);
      } else {
        tmp.mTexX *= _textureRectFront;
        tmp.mTexY *= _textureRectFront;
        tmp.mColor = _texturePage.getColor(CurlPage.sideFront);
      }

      _addVertex(tmp);
    }
    _verticesCountFront = 4;
    _verticesCountBack = 0;

    _dropShadowCount = _selfShadowCount = 0;
    _shadowBufCount = 0;
  }

  /// If true, flips texture sideways.
  void setFlipTexture(bool flipTexture) {
    _flipTexture = flipTexture;
    if (flipTexture) {
      _setTexCoords(1, 0, 0, 1);
    } else {
      _setTexCoords(0, 0, 1, 1);
    }
  }

  /// Update mesh bounds.
  void setRect(RectF r) {
    _rectangle[0].mPosX = r.left;
    _rectangle[0].mPosY = r.top;
    _rectangle[1].mPosX = r.left;
    _rectangle[1].mPosY = r.bottom;
    _rectangle[2].mPosX = r.right;
    _rectangle[2].mPosY = r.top;
    _rectangle[3].mPosX = r.right;
    _rectangle[3].mPosY = r.bottom;
  }

  /// Sets texture coordinates to _rectangle vertices.
  void _setTexCoords(double left, double top, double right, double bottom) {
    _rectangle[0].mTexX = left;
    _rectangle[0].mTexY = top;
    _rectangle[1].mTexX = left;
    _rectangle[1].mTexY = bottom;
    _rectangle[2].mTexX = right;
    _rectangle[2].mTexY = top;
    _rectangle[3].mTexX = right;
    _rectangle[3].mTexY = bottom;
  }
}

/// Simple array implementation（原版是定长 + 越界抛异常；这里可增长，正常不会触发）。
class _CurlArray<T> {
  _CurlArray(int capacity) : _list = <T>[];

  final List<T> _list;

  int get size => _list.length;

  void add(T item) => _list.add(item);

  void addAt(int index, T item) => _list.insert(index, item);

  void addAll(_CurlArray<T> array) => _list.addAll(array._list);

  void clear() => _list.clear();

  T get(int index) => _list[index];

  T remove(int index) => _list.removeAt(index);
}

/// Holder for shadow vertex information.
class _ShadowVertex {
  double mPenumbraColor = 0;
  double mPenumbraX = 0;
  double mPenumbraY = 0;
  double mPosX = 0;
  double mPosY = 0;
  double mPosZ = 0;
}

/// Holder for vertex information.
class _Vertex {
  int mColor = 0;
  double mColorFactor = 1.0;
  double mPenumbraX = 0;
  double mPenumbraY = 0;
  double mPosX = 0;
  double mPosY = 0;
  double mPosZ = 0;
  double mTexX = 0;
  double mTexY = 0;

  void rotateZ(double theta) {
    final double cos = math.cos(theta);
    final double sin = math.sin(theta);
    final double x = mPosX * cos + mPosY * sin;
    final double y = mPosX * -sin + mPosY * cos;
    mPosX = x;
    mPosY = y;
    final double px = mPenumbraX * cos + mPenumbraY * sin;
    final double py = mPenumbraX * -sin + mPenumbraY * cos;
    mPenumbraX = px;
    mPenumbraY = py;
  }

  void set(_Vertex vertex) {
    mPosX = vertex.mPosX;
    mPosY = vertex.mPosY;
    mPosZ = vertex.mPosZ;
    mTexX = vertex.mTexX;
    mTexY = vertex.mTexY;
    mPenumbraX = vertex.mPenumbraX;
    mPenumbraY = vertex.mPenumbraY;
    mColor = vertex.mColor;
    mColorFactor = vertex.mColorFactor;
  }

  void translate(double dx, double dy) {
    mPosX += dx;
    mPosY += dy;
  }
}
