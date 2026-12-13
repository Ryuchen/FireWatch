part of '../main.dart';

class Line extends CustomPainter {
  final List<double> v;
  final Color color;
  Line(List<double> values, this.color) : v = List.of(values);
  @override
  void paint(Canvas canvas, Size size) {
    if (v.length < 2) return;
    final lo = v.reduce((a, b) => a < b ? a : b),
        hi = v.reduce((a, b) => a > b ? a : b);
    final p = Path();
    for (var i = 0; i < v.length; i++) {
      final x = size.width * i / (v.length - 1);
      final y = lo == hi
          ? size.height / 2
          : 5 + (size.height - 10) * (1 - (v[i] - lo) / (hi - lo));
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
  }

  @override
  bool shouldRepaint(covariant Line oldDelegate) =>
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
      if (selected == i) {
        final guide = Paint()
          ..color = colors.onSurfaceVariant
          ..strokeWidth = .8;
        for (double dx = 0; dx < size.width; dx += 6) {
          canvas.drawLine(Offset(dx, close),
              Offset((dx + 3).clamp(0, size.width), close), guide);
        }
        canvas.drawCircle(
            Offset(x, close), 4.5, Paint()..color = colors.surface);
        canvas.drawCircle(Offset(x, close), 3, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DayCandles old) =>
      days != old.days || selected != old.selected || colors != old.colors;
}
