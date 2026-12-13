part of 'main.dart';

// Adapted from Lucian UX/UI Prompt #047 · MIT (c) Seokwoooo.
// https://lucianlabs.dev/uxui-prompt/#047
class _SlidingSegments<T> extends StatelessWidget {
  const _SlidingSegments({
    required this.items,
    required this.selected,
    required this.onChanged,
  });

  final Map<T, String> items;
  final T selected;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final options = items.entries.toList();
    final index = options.indexWhere((item) => item.key == selected);
    final direction = Directionality.of(context);
    final position =
        options.length > 1 ? -1 + 2 * index / (options.length - 1) : 0.0;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 220);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainer.withValues(alpha: .56),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Stack(
          children: [
            Positioned.fill(
              child: AnimatedAlign(
                duration: duration,
                curve: Curves.easeOutCubic,
                alignment: AlignmentDirectional(position, 0).resolve(direction),
                child: FractionallySizedBox(
                  widthFactor: 1 / options.length,
                  heightFactor: 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            colors.surface,
                            Color.alphaBlend(
                                colors.primary.withValues(alpha: .045),
                                colors.surface)
                          ]),
                      boxShadow: [
                        BoxShadow(
                            color: colors.shadow.withValues(alpha: .07),
                            blurRadius: 4,
                            offset: const Offset(0, 1))
                      ],
                      border: Border.all(color: colors.outlineVariant),
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
              ),
            ),
            Row(children: [
              for (final item in options)
                Expanded(
                  child: Semantics(
                    selected: item.key == selected,
                    child: TextButton(
                      onPressed: () => onChanged(item.key),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 34),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 6),
                        foregroundColor: item.key == selected
                            ? colors.primary
                            : colors.onSurfaceVariant,
                      ),
                      child: Text(item.value, textAlign: TextAlign.center),
                    ),
                  ),
                ),
            ]),
          ],
        ),
      ),
    );
  }
}

// Adapted from Lucian UX/UI Prompt #453 · MIT (c) Seokwoooo.
// https://lucianlabs.dev/uxui-prompt/#453
class _ReadingStatus extends StatefulWidget {
  const _ReadingStatus(this.label);
  final String label;

  @override
  State<_ReadingStatus> createState() => _ReadingStatusState();
}

class _ReadingStatusState extends State<_ReadingStatus>
    with SingleTickerProviderStateMixin {
  late final AnimationController shimmer = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1560),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      shimmer.stop();
    } else {
      shimmer.repeat();
    }
  }

  @override
  void dispose() {
    shimmer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final content = Text(widget.label,
        style: theme.textTheme.bodyMedium
            ?.copyWith(color: colors.onSurfaceVariant));
    return Semantics(
      liveRegion: true,
      child: MediaQuery.disableAnimationsOf(context)
          ? content
          : AnimatedBuilder(
              animation: shimmer,
              child: content,
              builder: (context, child) {
                final position = shimmer.value * 2 - 1;
                return ShaderMask(
                  blendMode: BlendMode.srcIn,
                  shaderCallback: (bounds) => LinearGradient(
                    begin: Alignment(position - .65, 0),
                    end: Alignment(position + .65, 0),
                    colors: [
                      colors.onSurfaceVariant,
                      colors.primary,
                      colors.onSurfaceVariant
                    ],
                  ).createShader(bounds),
                  child: child,
                );
              },
            ),
    );
  }
}

// Adapted from Lucian UX/UI Prompt #044 · MIT (c) Seokwoooo.
// https://lucianlabs.dev/uxui-prompt/#044
class _Disclosure extends StatefulWidget {
  const _Disclosure({
    super.key,
    required this.title,
    required this.child,
    this.tilePadding,
    this.childrenPadding,
  });

  final Widget title;
  final Widget child;
  final EdgeInsetsGeometry? tilePadding;
  final EdgeInsetsGeometry? childrenPadding;

  @override
  State<_Disclosure> createState() => _DisclosureState();
}

class _DisclosureState extends State<_Disclosure> {
  final controller = ExpansibleController();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final reduced = MediaQuery.disableAnimationsOf(context);
    return ExpansionTile(
      controller: controller,
      tilePadding: widget.tilePadding,
      childrenPadding: widget.childrenPadding,
      title: widget.title,
      expansionAnimationStyle: reduced ? AnimationStyle.noAnimation : null,
      trailing: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => DecoratedBox(
          decoration: BoxDecoration(
            color: controller.isExpanded
                ? colors.primaryContainer
                : colors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(5),
          ),
          child: SizedBox.square(
            dimension: 28,
            child: AnimatedSwitcher(
              duration:
                  reduced ? Duration.zero : const Duration(milliseconds: 150),
              child: Icon(
                controller.isExpanded ? Icons.remove : Icons.add,
                key: ValueKey(controller.isExpanded),
                size: 16,
                color: controller.isExpanded
                    ? colors.primary
                    : colors.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
      children: [widget.child],
    );
  }
}
