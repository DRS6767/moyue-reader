/// 数字滚动：数值变化时逐位上下滚（里程表），首次出现时从 0 数上来。
///
/// Apple 的做法有两层，这里都做了：
///
/// * **逐位滚动**（odometer）—— 位数不变时每一位在自己的格子里上/下滚，
///   数字不左右抖动。配合等宽数字（tabular figures），整串宽度不变，
///   旁边的文字不会被顶来顶去。
/// * **count-up** —— 统计数字第一次出现时从 0 快速数到目标值，
///   强 ease-out 收尾。这是「这个数在增长」最直观的表达。
///
/// 三条实现约束：
///
/// 1. **静止态就是一个普通 `Text`**。动画结束后（以及从未开始动画时）
///    渲染的是 `Text('前缀123后缀')`，`find.text('…')` 照旧命中，
///    全量测试不会因为「数字被拆成 3 个 widget」而挂。
/// 2. **不用 Timer**。延迟编码在 `AnimationController` 的时间轴里，
///    `pumpAndSettle` 能跑完，dispose 后没有悬挂定时器。
/// 3. **尊重「减弱动态效果」**：开启时直接给终值，不滚。
library;

import 'package:flutter/material.dart';

import 'apple_motion.dart';

/// 等宽数字：滚动的每一位占同一个宽度，整串宽度不随数值变化。
const List<FontFeature> _kTabular = <FontFeature>[FontFeature.tabularFigures()];

TextStyle? _withTabular(TextStyle? style) {
  if (style == null) return const TextStyle(fontFeatures: _kTabular);
  final existing = style.fontFeatures;
  if (existing != null && existing.any((f) => f.feature == 'tnum')) {
    return style;
  }
  return style.copyWith(
    fontFeatures: <FontFeature>[...?existing, ..._kTabular],
  );
}

enum _Mode { idle, countUp, roll }

/// 滚动里的某一列。
class _Col {
  const _Col(this.a, this.b, this.order);

  /// 旧字符 / 新字符。
  final String a;
  final String b;

  /// 这一列在「会动的列」里从右往左排第几（决定它晚多少毫秒起跳）。
  final int order;

  bool get still => a == b;
}

/// 数字滚动。
///
/// ```dart
/// RollingNumber(value: 128, suffix: ' 章')      // 128 章
/// RollingNumber(value: 0.42, fractionDigits: 2, suffix: '%')
/// ```
///
/// [value] 变化时逐位滚；[countUp] 为 true 时首次出现从 0 数上来。
class RollingNumber extends StatefulWidget {
  const RollingNumber({
    super.key,
    required this.value,
    this.style,
    this.prefix = '',
    this.suffix = '',
    this.fractionDigits = 0,
    this.countUp = false,
    this.enabled = true,
    this.textAlign,
    this.maxLines = 1,
    this.overflow = TextOverflow.ellipsis,
  });

  final num value;
  final TextStyle? style;
  final String prefix;
  final String suffix;
  final int fractionDigits;

  /// 首次出现时是否从 0 数上来。
  final bool countUp;

  /// false = 不滚动（直接显示终值）。
  final bool enabled;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow? overflow;

  @override
  State<RollingNumber> createState() => _RollingNumberState();
}

class _RollingNumberState extends State<RollingNumber>
    with TickerProviderStateMixin {
  _Mode _mode = _Mode.idle;
  AnimationController? _controller;
  TextStyle? _style;

  late num _from;
  late num _to;

  /// count-up 进行到一半时的当前值（被新的变化打断时从这里接着走）。
  double _shown = 0;

  bool _decided = false;
  bool _animate = false;

  /// 逐位滚动的列（左→右）与本轮总时长。
  List<_Col> _cols = const <_Col>[];
  Duration _rollTotal = AppleMotion.roll;

  /// 太长的数字不滚：滚起来要建十几个列，收益为零，还可能撑破单元格。
  static const int _maxDigits = 12;

  @override
  void initState() {
    super.initState();
    _to = widget.value;
    _from = widget.value;
    _shown = widget.value.toDouble();
    _style = _withTabular(widget.style);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_decided) return;
    _decided = true;
    _animate =
        widget.enabled &&
        !AppleMotion.reduceMotionOf(context) &&
        _format(widget.value).length <= _maxDigits;
    if (_animate && widget.countUp && widget.value != 0) {
      _from = 0;
      _shown = 0;
      _start(_Mode.countUp);
    }
  }

  @override
  void didUpdateWidget(covariant RollingNumber old) {
    super.didUpdateWidget(old);
    if (old.style != widget.style) _style = _withTabular(widget.style);
    if (widget.value == _to) return;
    // 从上一个目标值接着滚（中途被打断时也是从屏幕上看得到的那个值出发）。
    _from = _mode == _Mode.countUp ? _shown : _to;
    _to = widget.value;
    _shown = _from.toDouble();
    if (!_animate || !widget.enabled) {
      _mode = _Mode.idle;
      return;
    }
    _start(_Mode.roll);
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  String _format(num v) => widget.fractionDigits > 0
      ? v.toStringAsFixed(widget.fractionDigits)
      : v.round().toString();

  void _start(_Mode mode) {
    _controller?.dispose();
    Duration duration;
    if (mode == _Mode.countUp) {
      duration = AppleMotion.countUp;
    } else {
      _cols = _alignColumns(_format(_from), _format(_to));
      final moving = _cols.where((c) => !c.still).length;
      _rollTotal =
          AppleMotion.roll +
          AppleMotion.rollStep * (moving > 0 ? moving - 1 : 0);
      duration = _rollTotal;
    }
    final c = AnimationController(vsync: this, duration: duration);
    c.addStatusListener(_onStatus);
    _controller = c;
    _mode = mode;
    c.forward();
  }

  /// 把新旧两串右对齐（短的左边补空格），保证「位」一一对应。
  List<_Col> _alignColumns(String a, String b) {
    final n = a.length > b.length ? a.length : b.length;
    final old = a.padLeft(n, ' ');
    final neu = b.padLeft(n, ' ');
    // 先从右往左数「会动的列」，确定每列的起跳次序。
    final orders = List<int>.filled(n, 0);
    var k = 0;
    for (var i = n - 1; i >= 0; i--) {
      if (old[i] != neu[i]) orders[i] = k++;
    }
    return <_Col>[for (var i = 0; i < n; i++) _Col(old[i], neu[i], orders[i])];
  }

  void _onStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    final c = _controller;
    if (c != null) c.removeStatusListener(_onStatus);
    if (!mounted || _mode == _Mode.idle) return;
    setState(() => _mode = _Mode.idle);
  }

  Widget _plain(String number) => Text(
    '${widget.prefix}$number${widget.suffix}',
    style: _style,
    textAlign: widget.textAlign,
    maxLines: widget.maxLines,
    overflow: widget.overflow,
  );

  Widget _column(_Col col, double t, double dir) {
    final style = _style;
    return ClipRect(
      child: Stack(
        children: <Widget>[
          FractionalTranslation(
            translation: Offset(0, -t * dir),
            child: Text(col.a, style: style, maxLines: 1),
          ),
          FractionalTranslation(
            translation: Offset(0, (1 - t) * dir),
            child: Text(col.b, style: style, maxLines: 1),
          ),
        ],
      ),
    );
  }

  Widget _odometer(double v) {
    final dir = _to >= _from ? 1.0 : -1.0;
    final totalUs = _rollTotal.inMicroseconds;
    final rollUs = AppleMotion.roll.inMicroseconds;
    final align = switch (widget.textAlign) {
      TextAlign.right || TextAlign.end => MainAxisAlignment.end,
      TextAlign.center => MainAxisAlignment.center,
      _ => MainAxisAlignment.start,
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: align,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        if (widget.prefix.isNotEmpty)
          Flexible(
            child: Text(
              widget.prefix,
              style: _style,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        for (final col in _cols)
          if (col.still)
            Text(col.b, style: _style, maxLines: 1)
          else
            _column(
              col,
              Curves.easeOutCubic.transform(
                ((v * totalUs -
                            AppleMotion.rollStep.inMicroseconds * col.order) /
                        rollUs)
                    .clamp(0.0, 1.0),
              ),
              dir,
            ),
        if (widget.suffix.isNotEmpty)
          Flexible(
            child: Text(
              widget.suffix,
              style: _style,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    final mode = _mode;
    if (mode == _Mode.idle || c == null) return _plain(_format(_to));

    if (mode == _Mode.countUp) {
      return AnimatedBuilder(
        animation: c,
        builder: (context, _) {
          final t = AppleMotion.enter.transform(c.value.clamp(0.0, 1.0));
          final v = _from + (_to - _from) * t;
          _shown = v.toDouble();
          return _plain(_format(v));
        },
      );
    }

    return AnimatedBuilder(
      animation: c,
      builder: (context, _) => _odometer(c.value),
    );
  }
}

/// 给「一段带前后缀的文字」自动套上数字滚动。
///
/// 只认**单个**数字段（`已下载 12 本 · 8.4 MB` 这种含多个数字的整串不滚，
/// 避免把版本号 `1.31.4`、时间 `12:34` 滚成乱码）。认不出来时原样返回
/// 一个 `Text`，调用点不需要自己判断。
///
/// 静止态渲染的就是 `Text(text)` 本身 —— 与调用点原来写的完全一致。
class RollingText extends StatelessWidget {
  const RollingText(
    this.text, {
    super.key,
    this.style,
    this.textAlign,
    this.maxLines = 1,
    this.overflow = TextOverflow.ellipsis,
    this.countUp = false,
    this.enabled = true,
  });

  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow? overflow;
  final bool countUp;
  final bool enabled;

  /// `前缀 + 数字 + 后缀`，且前后缀都不含数字。
  static final RegExp _pattern = RegExp(r'^([^0-9]*)(\d+(?:\.\d+)?)([^0-9]*)$');

  @override
  Widget build(BuildContext context) {
    final m = _pattern.firstMatch(text);
    if (m == null) return _plainText();

    final number = m.group(2)!;
    // 前导零（"007"）滚完会变成 "7"，和原文对不上：这种不滚。
    if (number.length > 1 &&
        number.startsWith('0') &&
        !number.startsWith('0.')) {
      return _plainText();
    }

    final dot = number.indexOf('.');
    final fractionDigits = dot < 0 ? 0 : number.length - dot - 1;
    final value = fractionDigits > 0
        ? double.tryParse(number)
        : int.tryParse(number);
    if (value == null) return _plainText();

    return RollingNumber(
      value: value,
      prefix: m.group(1)!,
      suffix: m.group(3)!,
      fractionDigits: fractionDigits,
      style: style,
      textAlign: textAlign,
      maxLines: maxLines,
      overflow: overflow,
      countUp: countUp,
      enabled: enabled,
    );
  }

  Widget _plainText() => Text(
    text,
    style: style,
    textAlign: textAlign,
    maxLines: maxLines,
    overflow: overflow,
  );
}
