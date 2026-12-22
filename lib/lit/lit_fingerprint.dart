/// 文献落盘名的「指纹」计算。
///
/// 【为什么单独抽出来】
/// 同一条命中必须永远落到同一个路径（重复点下载不产生副本、`hasFile` 判定
/// 才有效）；不同命中**绝不能**撞到同一个路径。后者比前者重要得多 ——
/// 撞了就是「先下的被后下的静默覆盖」，用户打开的是另一篇论文。
///
/// 【为什么不能用「去掉非字母数字后截前 12 位」】
/// 那个做法对 DOI 是**系统性碰撞**：`10.1038/nature12373` / `…374` / `…375`
/// 去掉标点后都是 `101038nature1237x`，截 12 位全部变成 `101038nature`。
/// 同一期刊相近编号（Nature 的 article number、Elsevier 的
/// `j.cell.2020.01.001/002`）是常态，不是边缘情况：
///
/// ```
/// 10.1016/j.cell.2020.01.001  →  101016jcell2
/// 10.1016/j.cell.2020.01.002  →  101016jcell2   ← 撞车
/// ```
///
/// 【做法】
/// - LibreGen 的 md5 本就是 32 位定长十六进制 → 前 12 位够用，保持不变；
/// - 其它（DOI / slug / arXiv id）→ 用 **sha1 前 12 位**。定长、分布均匀、
///   与 id 一一对应（碰撞概率 16^12 分之一，实际等于不会发生）。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

final RegExp _kMd5Re = RegExp(r'^[a-fA-F0-9]{32}$');

/// 定长指纹（12 位小写十六进制）。
String litFingerprint(String id) {
  final raw = id.trim();
  // Libgen / Anna 的 md5：本身就是定长 32 位十六进制，直接取前 12 位。
  // 不走 sha1 是为了让**已经下载过的旧文件仍然能被认出来** —— 换算法等于
  // 让用户之前下过的书变成「未下载」。
  // 大小写都认：个别源返回大写 md5，归一化成小写再取前缀，否则会误走 sha1，
  // 同一本书跨源（或与旧的小写文件名）指纹对不上，导致重复下载 / 认不出已下载。
  if (_kMd5Re.hasMatch(raw)) {
    return raw.toLowerCase().substring(0, 12);
  }
  final digest = sha1.convert(utf8.encode(raw)).toString();
  return digest.substring(0, 12);
}
