part of '../main.dart';

class PriceTrace extends StatefulWidget {
  const PriceTrace({super.key, required this.values, required this.color});
  final List<double> values;
  final Color color;
  @override
  State<PriceTrace> createState() => _PriceTraceState();
}

class _PriceTraceState extends State<PriceTrace> {
  double? position;
  @override
  Widget build(BuildContext context) {
    final values = widget.values;
    if (values.length < 2) return const SizedBox.shrink();
    final index =
        position == null ? null : (position! * (values.length - 1)).round();
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, box) {
      void inspect(double x) {
        if (box.maxWidth <= 0) return;
        setState(() => position = (x / box.maxWidth).clamp(0, 1));
      }

      return MouseRegion(
        cursor: SystemMouseCursors.precise,
        onHover: (event) => inspect(event.localPosition.dx),
        onExit: (_) => setState(() => position = null),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (details) => inspect(details.localPosition.dx),
          child: Stack(fit: StackFit.expand, children: [
            CustomPaint(painter: Line(values, widget.color, selected: index)),
            if (index != null)
              Align(
                alignment:
                    position! > .5 ? Alignment.topLeft : Alignment.topRight,
                child: DecoratedBox(
                    decoration: BoxDecoration(
                        color: scheme.onSurface,
                        borderRadius: BorderRadius.circular(6)),
                    child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        child: Text(values[index].toString(),
                            style: _numbers.copyWith(
                                color: scheme.surface, fontSize: 12)))),
              ),
          ]),
        ),
      );
    });
  }
}

class Line extends CustomPainter {
  final List<double> v;
  final Color color;
  final int? selected;
  Line(List<double> values, this.color, {this.selected}) : v = List.of(values);
  @override
  void paint(Canvas canvas, Size size) {
    if (v.length < 2) return;
    final lo = v.reduce((a, b) => a < b ? a : b),
        hi = v.reduce((a, b) => a > b ? a : b);
    if (size.height > 90) {
      final grid = Paint()
        ..color = color.withValues(alpha: .12)
        ..strokeWidth = .7;
      for (final level in [0.0, .25, .5, .75, 1.0]) {
        final y = 5 + level * (size.height - 10);
        canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
      }
    }
    final p = Path();
    Offset? marker;
    for (var i = 0; i < v.length; i++) {
      final x = size.width * i / (v.length - 1);
      final y = lo == hi
          ? size.height / 2
          : 5 + (size.height - 10) * (1 - (v[i] - lo) / (hi - lo));
      if (i == selected) marker = Offset(x, y);
      if (i == 0) {
        p.moveTo(x, y);
      } else {
        p.lineTo(x, y);
      }
    }
    final area = Path.from(p)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
        area,
        Paint()
          ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                color.withValues(alpha: .24),
                color.withValues(alpha: 0)
              ]).createShader(Offset.zero & size));
    canvas.drawPath(
        p,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 1.8);
    if (size.height > 90 && marker == null) {
      final end = Offset(
          size.width,
          lo == hi
              ? size.height / 2
              : 5 + (size.height - 10) * (1 - (v.last - lo) / (hi - lo)));
      canvas.drawCircle(end, 7, Paint()..color = color.withValues(alpha: .15));
      canvas.drawCircle(end, 3.5, Paint()..color = color);
    }
    if (marker != null) {
      canvas.drawLine(
          Offset(marker.dx, 0),
          Offset(marker.dx, size.height),
          Paint()
            ..color = color.withValues(alpha: .42)
            ..strokeWidth = 1);
      canvas.drawCircle(marker, 4, Paint()..color = color);
      canvas.drawCircle(marker, 1.8, Paint()..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(covariant Line oldDelegate) =>
      selected != oldDelegate.selected ||
      color != oldDelegate.color ||
      v.length != oldDelegate.v.length ||
      v.indexed.any((value) => value.$2 != oldDelegate.v[value.$1]);
}

class _DayCandles extends CustomPainter {
  const _DayCandles(this.days, this.selected, this.colors);
  final List<_Payload> days;
  final int? selected;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final lows = days.map((r) => (r['low'] as num).toDouble());
    final highs = days.map((r) => (r['high'] as num).toDouble());
    final min = lows.reduce((a, b) => a < b ? a : b);
    final max = highs.reduce((a, b) => a > b ? a : b);
    double y(dynamic value) => max == min
        ? size.height / 2
        : 4 + (max - (value as num)) / (max - min) * (size.height - 8);
    final paint = Paint()
      ..color = colors.outlineVariant.withValues(alpha: .65)
      ..strokeWidth = .7;
    for (final level in [0.0, .25, 0.5, .75, 1.0]) {
      canvas.drawLine(Offset(0, size.height * level),
          Offset(size.width, size.height * level), paint);
    }
    final step = size.width / days.length;
    for (final (i, row) in days.indexed) {
      final x = step * (i + .5);
      if (selected == i) {
        paint.color = colors.primary.withValues(alpha: .12);
        canvas.drawRect(
            Rect.fromLTWH(x - step / 2, 0, step, size.height), paint);
      }
      final open = y(row['open']), close = y(row['close']);
      paint.color = _quoteColor(colors, open - close);
      canvas.drawLine(
          Offset(x, y(row['high'])), Offset(x, y(row['low'])), paint);
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromCenter(
                  center: Offset(x, (open + close) / 2),
                  width: (step * .68).clamp(1, 12),
                  height: (open - close).abs().clamp(1, size.height)),
              const Radius.circular(1.3)),
          paint);
    }
    final index = selected;
    if (index != null) {
      final row = days[index];
      final x = step * (index + .5), close = y(row['close']);
      paint.color = _quoteColor(colors, y(row['open']) - close);
      final guide = Paint()
        ..color = colors.onSurfaceVariant
        ..strokeWidth = .8;
      for (double dx = 0; dx < size.width; dx += 6) {
        canvas.drawLine(Offset(dx, close),
            Offset((dx + 3).clamp(0, size.width), close), guide);
      }
      canvas.drawCircle(Offset(x, close), 4.5, Paint()..color = colors.surface);
      canvas.drawCircle(Offset(x, close), 3, paint);
    }
  }

  @override
  bool shouldRepaint(_DayCandles old) =>
      days != old.days || selected != old.selected || colors != old.colors;
}
