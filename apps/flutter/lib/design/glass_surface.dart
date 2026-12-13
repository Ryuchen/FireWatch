import 'dart:ui' show ImageFilter;
import 'package:flutter/widgets.dart';

/// The chromatic bands stay behind the glass and never repaint with a chart.
class GlassBackdrop extends StatelessWidget {
  const GlassBackdrop({super.key, required this.dark, required this.child});
  final bool dark;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
        RepaintBoundary(child: CustomPaint(painter: _LightField(dark))),
        child,
      ]);
}

class _LightField extends CustomPainter {
  const _LightField(this.dark);
  final bool dark;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
        rect,
        Paint()
          ..shader = LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: dark
                  ? const [
                      Color(0xff183556),
                      Color(0xff0a1020),
                      Color(0xff222340)
                    ]
                  : const [
                      Color(0xffbddffd),
                      Color(0xffeff5ff),
                      Color(0xffe6e5fc)
                    ],
              stops: const [0, .48, 1]).createShader(rect));
    final w = size.width, h = size.height;
    void ribbon(double y, Color tint, double slope) {
      final path = Path()
        ..moveTo(0, h * y)
        ..cubicTo(
            w * .27, h * (y + slope), w * .56, h * (y - .74), w, h * (y - .45))
        ..lineTo(w, h)
        ..lineTo(0, h)
        ..close();
      canvas.drawPath(
          path,
          Paint()
            ..shader = LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  tint.withValues(alpha: dark ? .28 : .42),
                  tint.withValues(alpha: 0)
                ],
                stops: const [
                  0,
                  .8
                ]).createShader(rect));
      canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.3
            ..color = const Color(0x35ffffff));
    }

    ribbon(.47, const Color(0xff66cdfa), -.62);
    ribbon(.32, const Color(0xffb3a0ff), .46);
    ribbon(.85, const Color(0xff597cf9), -.11);
    ribbon(1.02, const Color(0xff77fbe4), -.67);
  }

  @override
  bool shouldRepaint(_LightField old) => dark != old.dark;
}

/// Frost the backdrop once per panel. Keep text and data out of the filter.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    required this.base,
    required this.accent,
    this.radius = 16,
    this.padding = EdgeInsets.zero,
    this.width,
    this.height,
    this.blur = true,
  });
  final Widget child;
  final Color base, accent;
  final double radius;
  final EdgeInsetsGeometry padding;
  final double? width, height;
  final bool blur;

  @override
  Widget build(BuildContext context) {
    final solid = MediaQuery.highContrastOf(context);
    final dark = base.computeLuminance() < .32;
    final corners = BorderRadius.circular(radius);
    final tint =
        Color.alphaBlend(accent.withValues(alpha: dark ? .22 : .09), base);
    final panel = DecoratedBox(
        decoration: BoxDecoration(
            borderRadius: corners,
            color: solid ? base : null,
            border: solid ? Border.all(color: accent, width: 1.5) : null,
            gradient: solid
                ? null
                : LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                        base.withValues(alpha: .88),
                        tint.withValues(alpha: dark ? .69 : .48),
                        base.withValues(alpha: dark ? .73 : .58),
                        tint.withValues(alpha: .77),
                      ],
                    stops: const [
                        0,
                        .27,
                        .68,
                        1
                      ])),
        child: Padding(padding: padding, child: child));
    return Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
            borderRadius: corners,
            boxShadow: solid || radius == 0
                ? null
                : const [
                    BoxShadow(
                        color: Color(0x130c284f),
                        blurRadius: 28,
                        offset: Offset(0, 9)),
                    BoxShadow(
                        color: Color(0x0d15284b),
                        blurRadius: 4,
                        offset: Offset(0, 2))
                  ]),
        foregroundDecoration: solid
            ? null
            : BoxDecoration(
                borderRadius: corners,
                border: Border.all(
                    color: Color(dark ? 0x48ffffff : 0xbfffffff), width: 1)),
        child: ClipRRect(
            borderRadius: corners,
            child: _GlassEdge(
                radius: solid ? 0 : radius,
                dark: dark,
                child: !blur || solid
                    ? panel
                    : BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                        child: panel))));
  }
}

// A separate paint layer keeps cursor updates out of the backdrop filter.
class _GlassEdge extends StatefulWidget {
  const _GlassEdge(
      {required this.radius, required this.dark, required this.child});
  final double radius;
  final bool dark;
  final Widget child;
  @override
  State<_GlassEdge> createState() => _GlassEdgeState();
}

class _GlassEdgeState extends State<_GlassEdge> {
  final pointer = ValueNotifier<Offset?>(null);
  @override
  void dispose() {
    pointer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.radius == 0) return widget.child;
    final reduced = MediaQuery.disableAnimationsOf(context);
    return MouseRegion(
        opaque: false,
        onHover:
            reduced ? null : (event) => pointer.value = event.localPosition,
        onExit: (_) => pointer.value = null,
        child: Stack(
            alignment: Alignment.topLeft,
            fit: StackFit.passthrough,
            children: [
              widget.child,
              Positioned.fill(
                  child: IgnorePointer(
                      child: RepaintBoundary(
                          child: CustomPaint(
                              painter: _Rim(widget.radius, widget.dark,
                                  reduced ? null : pointer))))),
            ]));
  }
}

/// Specular highlights alternate around the bevel, brightest at two corners.
class _Rim extends CustomPainter {
  _Rim(this.radius, this.dark, this.pointer) : super(repaint: pointer);
  final ValueNotifier<Offset?>? pointer;
  final double radius;
  final bool dark;
  @override
  void paint(Canvas canvas, Size size) {
    if (size.shortestSide < 6) return;
    final rect = Offset.zero & size;
    final edge = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(dark ? 0x88ffffff : 0xffffffff),
            const Color(0x00ffffff),
            const Color(0x227abdf9),
            const Color(0x00ffffff),
            Color(dark ? 0x66ffffff : 0xf0ffffff)
          ],
          stops: const [
            0,
            .22,
            .52,
            .78,
            1
          ]).createShader(rect);
    canvas.drawRRect(edge.deflate(1.5), paint..strokeWidth = 1.25);
    final location = pointer?.value;
    if (location == null) return;
    final lens = Rect.fromCircle(center: location, radius: 124);
    paint.shader = RadialGradient(colors: [
      Color(dark ? 0xbfffffff : 0xffffffff),
      const Color(0x55ffffff),
      const Color(0x00ffffff)
    ]).createShader(lens);
    canvas.drawRRect(edge.deflate(2), paint..strokeWidth = 3.5);
  }

  @override
  bool shouldRepaint(_Rim old) =>
      radius != old.radius || dark != old.dark || pointer != old.pointer;
}
