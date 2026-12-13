import 'dart:ui' show ImageFilter;
import 'package:flutter/widgets.dart';

/// Keep the filter inside the chrome. Scrolling content and chart marks
/// are painted above the filter and remain sharp.
class GlassSurface extends StatelessWidget {
  const GlassSurface(
      {super.key,
      required this.child,
      required this.base,
      required this.accent,
      this.radius = 14,
      this.padding = EdgeInsets.zero,
      this.width,
      this.height,
      this.blur = true});
  final Widget child;
  final Color base, accent;
  final double radius;
  final EdgeInsetsGeometry padding;
  final double? width, height;
  final bool blur;

  @override
  Widget build(BuildContext context) {
    final contrast = MediaQuery.highContrastOf(context);
    final dark = base.computeLuminance() < .32;
    final edge = BorderRadius.circular(radius);
    final tint =
        Color.alphaBlend(accent.withValues(alpha: dark ? .13 : .07), base);
    final highlight = const Color(0xffffffff);
    final content = Container(
      padding: padding,
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: edge,
        color: contrast ? base : null,
        gradient: contrast
            ? null
            : LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                    tint.withValues(alpha: .94),
                    base.withValues(alpha: blur ? .80 : 1),
                    tint.withValues(alpha: .94)
                  ],
                stops: const [
                    0,
                    .54,
                    1
                  ]),
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: edge,
        border: Border.all(
            width: contrast ? 1.5 : .8,
            color: contrast
                ? accent
                : (dark ? highlight : const Color(0xff223147))
                    .withValues(alpha: dark ? .17 : .12)),
        gradient: contrast
            ? null
            : LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                    highlight.withValues(alpha: dark ? .16 : .55),
                    highlight.withValues(alpha: 0)
                  ],
                stops: const [
                    0,
                    .035
                  ]),
      ),
      child: child,
    );
    return ClipRRect(
        borderRadius: edge,
        child: !blur || contrast
            ? content
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                child: content));
  }
}
