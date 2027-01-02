/// 全界面「同心圆角」的几何口径回归（v1.36）。
///
/// 规则（主人 2027-01-02 追加）：外层半径减去从外沿到内层外沿的实际内缩，
/// 扣出来太小时保留一个最小圆角（默认 4），且任何半径不超过自身短边的一半。
/// 本文件钉住 `Ios27Radii.inner` / `insetCorners` / `nested` 与
/// `AppleSquircleBorder.resolved` 的纯算术结果，防止以后把公式改坏。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/ios27.dart';

void main() {
  group('Ios27Radii.inner', () {
    test('外层半径减内缩', () {
      expect(Ios27Radii.inner(16, 6), 10);
      expect(Ios27Radii.inner(26, 12), 14);
      expect(Ios27Radii.inner(16, 0), 16);
    });

    test('扣到太小或负数时保留最小圆角 4', () {
      expect(Ios27Radii.inner(16, 12), 4);
      expect(Ios27Radii.inner(16, 16), 4);
      expect(Ios27Radii.inner(16, 40), 4);
      expect(Ios27Radii.inner(2, 0), 4);
    });

    test('最小圆角可配，且不超过短边的一半', () {
      expect(Ios27Radii.inner(16, 15, minimum: 2), 2);
      // 短边 40 → 上限 20：半径 30 被钳到 20。
      expect(Ios27Radii.inner(30, 2, shortSide: 40), 20);
      // 扣完 24，但短边 30 → 上限 15。
      expect(Ios27Radii.inner(36, 12, shortSide: 30), 15);
      // 短边极小（6 → 上限 3）时，连保底 4 也要服从「不超过短边一半」。
      expect(Ios27Radii.inner(16, 15, shortSide: 6), 3);
    });
  });

  group('Ios27Radii.insetCorners', () {
    test('四边等距内缩：每角半径 = 外半径 − 内缩', () {
      const outer = BorderRadius.all(Radius.circular(18));
      final r = Ios27Radii.insetCorners(
        outer,
        const EdgeInsets.all(10),
        size: const Size(200, 100),
      );
      expect(r.topLeft, const Radius.circular(8));
      expect(r.topRight, const Radius.circular(8));
      expect(r.bottomLeft, const Radius.circular(8));
      expect(r.bottomRight, const Radius.circular(8));
    });

    test('横竖内缩不同：x / y 半轴分别扣减（边框厚、上下间距小的场景）', () {
      const outer = BorderRadius.all(Radius.circular(24));
      final r = Ios27Radii.insetCorners(
        outer,
        const EdgeInsets.fromLTRB(10, 4, 10, 4),
        size: const Size(200, 100),
      );
      expect(r.topLeft, const Radius.elliptical(14, 20));
      expect(r.topRight, const Radius.elliptical(14, 20));
      expect(r.bottomLeft, const Radius.elliptical(14, 20));
      expect(r.bottomRight, const Radius.elliptical(14, 20));
    });

    test('四角各用自己那两条边的内缩（左/右、上/下分别取）', () {
      const outer = BorderRadius.all(Radius.circular(30));
      final r = Ios27Radii.insetCorners(
        outer,
        const EdgeInsets.fromLTRB(4, 6, 8, 10),
        size: const Size(200, 200),
      );
      // 左上 = (左 4, 上 6)；右上 = (右 8, 上 6)；左下 = (左 4, 下 10)；右下 = (右 8, 下 10)。
      expect(r.topLeft, const Radius.elliptical(26, 24));
      expect(r.topRight, const Radius.elliptical(22, 24));
      expect(r.bottomLeft, const Radius.elliptical(26, 20));
      expect(r.bottomRight, const Radius.elliptical(22, 20));
    });

    test('原本是零半径的角（方角）保持方角，不强行加最小圆角', () {
      const outer = BorderRadius.only(
        topLeft: Radius.circular(16),
        topRight: Radius.circular(16),
      );
      final r = Ios27Radii.insetCorners(
        outer,
        const EdgeInsets.all(10),
        size: const Size(200, 200),
      );
      expect(r.topLeft, const Radius.circular(6));
      expect(r.topRight, const Radius.circular(6));
      expect(r.bottomLeft, Radius.zero);
      expect(r.bottomRight, Radius.zero);
    });

    test('扣出来太小的角保底 4，而不是变成小尖角', () {
      const outer = BorderRadius.all(Radius.circular(16));
      final r = Ios27Radii.insetCorners(
        outer,
        const EdgeInsets.all(15),
        size: const Size(200, 200),
      );
      expect(r.topLeft, const Radius.circular(4));
      expect(r.bottomRight, const Radius.circular(4));
    });

    test('一次扣完不超过内层短边的一半', () {
      const outer = BorderRadius.all(Radius.circular(40));
      // 内层可用尺寸 200×30 → 短边 30 → 上限 15。
      final r = Ios27Radii.insetCorners(
        outer,
        const EdgeInsets.all(2),
        size: const Size(200, 30),
      );
      expect(r.topLeft, const Radius.circular(15));
    });

    test('逐层推导：上一层的结果直接作为下一层的外半径', () {
      const outer = BorderRadius.all(Radius.circular(26));
      var r = Ios27Radii.insetCorners(
        outer,
        const EdgeInsets.all(4),
        size: const Size(300, 300),
      );
      expect(r.topLeft, const Radius.circular(22));
      r = Ios27Radii.insetCorners(
        r,
        const EdgeInsets.all(4),
        size: const Size(290, 290),
      );
      expect(r.topLeft, const Radius.circular(18));
      r = Ios27Radii.insetCorners(
        r,
        const EdgeInsets.all(8),
        size: const Size(280, 280),
      );
      expect(r.topLeft, const Radius.circular(10));
      // 26 − 4 − 4 − 8 − 12 = −2 → 保底 4。
      r = Ios27Radii.insetCorners(
        r,
        const EdgeInsets.all(12),
        size: const Size(260, 260),
      );
      expect(r.topLeft, const Radius.circular(4));
    });

    test('椭圆外半径（横竖不同）按各自半轴扣', () {
      const outer = BorderRadius.all(Radius.elliptical(30, 16));
      final r = Ios27Radii.insetCorners(
        outer,
        const EdgeInsets.fromLTRB(8, 2, 8, 2),
        size: const Size(200, 100),
      );
      expect(r.topLeft, const Radius.elliptical(22, 14));
    });
  });

  group('AppleSquircleBorder.resolved', () {
    test('半径不超过自身半短边', () {
      final b = AppleSquircleBorder(radius: 30).resolved(const Size(100, 20));
      expect(b.topLeft, const Radius.circular(10));
      expect(b.bottomRight, const Radius.circular(10));
    });

    test('topOnly 时下两角归零', () {
      final b = AppleSquircleBorder(
        radius: 16,
        topOnly: true,
      ).resolved(const Size(100, 100));
      expect(b.topLeft, const Radius.circular(16));
      expect(b.topRight, const Radius.circular(16));
      expect(b.bottomLeft, Radius.zero);
      expect(b.bottomRight, Radius.zero);
    });

    test('显式 corners 优先于 radius，椭圆半轴各自受短边一半约束', () {
      final b = AppleSquircleBorder(
        radius: 2,
        corners: const BorderRadius.only(
          topLeft: Radius.elliptical(80, 5),
          bottomRight: Radius.circular(16),
        ),
      ).resolved(const Size(100, 40));
      // 短边 40 → 上限 20。
      expect(b.topLeft, const Radius.elliptical(20, 5));
      expect(b.bottomRight, const Radius.circular(16));
      expect(b.topRight, Radius.zero);
    });
  });

  group('Ios27Radii.nested', () {
    test('按父尺寸与内缩直接得到内层四角', () {
      final inner = Ios27Radii.nested(
        16,
        const EdgeInsets.all(10),
        parent: const Size(200, 100),
      );
      expect(inner.corners, const BorderRadius.all(Radius.circular(6)));
    });

    test('父形状被短边钳过之后再做减法（外半径 60 在 100×50 的父上只有 25）', () {
      final inner = Ios27Radii.nested(
        60,
        const EdgeInsets.all(5),
        parent: const Size(100, 50),
      );
      // 父短边 50 → 外半径 25；内缩 5 → 20；内层尺寸 90×40 短边 40 → 上限 20。
      expect(inner.corners, const BorderRadius.all(Radius.circular(20)));
    });

    test('内缩后保底 4', () {
      final inner = Ios27Radii.nested(
        16,
        const EdgeInsets.all(20),
        parent: const Size(200, 200),
      );
      expect(inner.corners, const BorderRadius.all(Radius.circular(4)));
    });
  });
}
