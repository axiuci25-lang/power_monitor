import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../data/models/aggregate.dart';
import '../format.dart';

// 功率折线：带坐标轴刻度与鼠标悬停读数，纯 CustomPainter，不引入图表依赖。
final class Sparkline extends StatefulWidget {
  const Sparkline({
    super.key,
    required this.points,
    this.height = 200,
    this.emptyHint = '暂无数据',
  });

  final List<TrendPoint> points;
  final double height;
  final String emptyHint;

  @override
  State<Sparkline> createState() => _SparklineState();
}

class _SparklineState extends State<Sparkline> {
  int? _hover;

  bool get _spanDays =>
      widget.points.isNotEmpty &&
      widget.points.last.time.difference(widget.points.first.time).inDays > 0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (widget.points.length < 2) {
      return SizedBox(
        height: widget.height,
        child: Center(
          child: Text(widget.emptyHint, style: theme.textTheme.bodySmall),
        ),
      );
    }
    return SizedBox(
      height: widget.height,
      width: double.infinity,
      child: LayoutBuilder(builder: (context, c) {
        final geo = _Geometry(widget.points, Size(c.maxWidth, widget.height));
        final idx = _hover;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _SparklinePainter(
                  points: widget.points,
                  geometry: geo,
                  color: theme.colorScheme.primary,
                  gridColor: theme.colorScheme.outlineVariant,
                  labelStyle: theme.textTheme.labelSmall!,
                  hoverIndex: idx,
                  spanDays: _spanDays,
                ),
              ),
            ),
            Positioned.fill(
              child: MouseRegion(
                onHover: (e) => _updateHover(e.localPosition.dx, geo),
                onExit: (_) => setState(() => _hover = null),
                child: const SizedBox.expand(),
              ),
            ),
            if (idx != null) _tooltip(theme, geo, idx),
          ],
        );
      }),
    );
  }

  void _updateHover(double dx, _Geometry geo) {
    final next = geo.nearestIndex(dx);
    if (next != _hover) setState(() => _hover = next);
  }

  Widget _tooltip(ThemeData theme, _Geometry geo, int idx) {
    final p = widget.points[idx];
    final tipWidth = 132.0;
    final x = (geo.xOf(idx) - tipWidth / 2)
        .clamp(0.0, math.max(0.0, geo.size.width - tipWidth))
        .toDouble();
    final y = math.max(0.0, geo.yOf(p.watts) - 44);
    return Positioned(
      left: x,
      top: y,
      width: tipWidth,
      child: IgnorePointer(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: theme.colorScheme.inverseSurface,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(Fmt.stamp(p.time, spanDays: _spanDays),
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: theme.colorScheme.onInverseSurface)),
              Text('${Fmt.watts(p.watts)} W',
                  style: theme.textTheme.labelLarge
                      ?.copyWith(color: theme.colorScheme.onInverseSurface)),
            ],
          ),
        ),
      ),
    );
  }
}

// 绘图坐标系：四周留白给轴标签，值域带 15% 呼吸空间。
final class _Geometry {
  _Geometry(this.points, this.size) {
    var lo = points.first.watts;
    var hi = points.first.watts;
    for (final p in points) {
      lo = math.min(lo, p.watts);
      hi = math.max(hi, p.watts);
    }
    if (hi - lo < 1) {
      hi += 1;
      lo -= 1;
    }
    final pad = (hi - lo) * 0.15;
    // 功耗不可能为负：留白算出的下限必须夹到 0，否则 Y 轴会刻出 -1 这种读数。
    minW = math.max(0.0, lo - pad);
    maxW = hi + pad;
  }

  final List<TrendPoint> points;
  final Size size;
  final double left = 46;
  final double right = 8;
  final double top = 8;
  final double bottom = 22;
  late final double minW;
  late final double maxW;

  double get plotWidth => size.width - left - right;
  double get plotHeight => size.height - top - bottom;
  double get plotRight => size.width - right;
  double get plotBottom => size.height - bottom;

  double xOf(int i) => left + plotWidth * i / (points.length - 1);
  double yOf(double watts) =>
      top + plotHeight * (1 - (watts - minW) / (maxW - minW));

  int nearestIndex(double dx) {
    final ratio = ((dx - left) / plotWidth).clamp(0.0, 1.0);
    return (ratio * (points.length - 1)).round();
  }
}

final class _SparklinePainter extends CustomPainter {
  const _SparklinePainter({
    required this.points,
    required this.geometry,
    required this.color,
    required this.gridColor,
    required this.labelStyle,
    required this.hoverIndex,
    required this.spanDays,
  });

  final List<TrendPoint> points;
  final _Geometry geometry;
  final Color color;
  final Color gridColor;
  final TextStyle labelStyle;
  final int? hoverIndex;
  final bool spanDays;

  @override
  void paint(Canvas canvas, Size size) {
    final g = geometry;
    _paintAxes(canvas, g);
    _paintSeries(canvas, g);
    _paintHover(canvas, g);
  }

  void _paintAxes(Canvas canvas, _Geometry g) {
    final grid = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (var i = 0; i <= 3; i++) {
      final ratio = i / 3;
      final y = g.top + g.plotHeight * ratio;
      canvas.drawLine(Offset(g.left, y), Offset(g.plotRight, y), grid);
      final value = g.maxW - (g.maxW - g.minW) * ratio;
      _label(canvas, value.toStringAsFixed(0),
          Offset(g.left - 8, y - 7), TextAlign.right, 40);
    }
    final first = points.first.time;
    final last = points.last.time;
    _label(canvas, Fmt.stamp(first, spanDays: spanDays),
        Offset(g.left, g.size.height - 16), TextAlign.left, 120);
    _label(canvas, Fmt.stamp(last, spanDays: spanDays),
        Offset(g.plotRight - 120, g.size.height - 16), TextAlign.right, 120);
  }

  void _paintSeries(Canvas canvas, _Geometry g) {
    final line = Path();
    final fill = Path();
    for (var i = 0; i < points.length; i++) {
      final x = g.xOf(i);
      final y = g.yOf(points[i].watts);
      if (i == 0) {
        line.moveTo(x, y);
        fill.moveTo(x, g.top + g.plotHeight);
        fill.lineTo(x, y);
      } else {
        line.lineTo(x, y);
        fill.lineTo(x, y);
      }
    }
    fill.lineTo(g.xOf(points.length - 1), g.top + g.plotHeight);
    fill.close();

    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withValues(alpha: 0.28), color.withValues(alpha: 0.0)],
        ).createShader(Rect.fromLTWH(
            g.left, g.top, g.plotWidth, g.plotHeight)),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round,
    );
  }

  void _paintHover(Canvas canvas, _Geometry g) {
    final i = hoverIndex;
    if (i == null || i < 0 || i >= points.length) return;
    final x = g.xOf(i);
    final y = g.yOf(points[i].watts);
    canvas.drawLine(
      Offset(x, g.top),
      Offset(x, g.top + g.plotHeight),
      Paint()
        ..color = color.withValues(alpha: 0.55)
        ..strokeWidth = 1,
    );
    canvas.drawCircle(Offset(x, y), 4, Paint()..color = color);
    canvas.drawCircle(
      Offset(x, y),
      4,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  void _label(Canvas canvas, String text, Offset origin, TextAlign align,
      double width) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: labelStyle),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: width);
    final dx = switch (align) {
      TextAlign.right => origin.dx - tp.width,
      TextAlign.center => origin.dx - tp.width / 2,
      _ => origin.dx,
    };
    tp.paint(canvas, Offset(dx, origin.dy));
  }

  @override
  bool shouldRepaint(_SparklinePainter old) {
    if (old.color != color ||
        old.gridColor != gridColor ||
        old.hoverIndex != hoverIndex ||
        old.spanDays != spanDays ||
        old.points.length != points.length ||
        old.geometry.size != geometry.size) {
      return true;
    }
    // 逐元素比较：只比末值会让「中间值变化、末值相同」的更新丢失。
    for (var i = 0; i < points.length; i++) {
      if (old.points[i].watts != points[i].watts) return true;
    }
    return false;
  }
}
