part of 'main.dart';

typedef _SortChoice = ({int column, bool descending});

class _SortField<T extends Object> {
  const _SortField(this.label, this.value, {this.descending = false});

  final String label;
  final Comparable<dynamic>? Function(T row) value;
  final bool descending;

  _SortChoice? next(int column, _SortChoice? current) {
    if (current?.column != column) {
      return (column: column, descending: descending);
    }
    return current!.descending == descending
        ? (column: column, descending: !descending)
        : null;
  }
}

List<T> _orderedRows<T extends Object>(
  List<T> rows,
  List<_SortField<T>> fields,
  _SortChoice? choice, {
  int? Function(T row)? sourceIndex,
}) {
  if (choice == null) return rows;
  final valueOf = fields[choice.column].value;
  final indexed = [
    for (final (index, row) in rows.indexed)
      (
        index: sourceIndex?.call(row) ?? rows.length + index,
        row: row,
        value: valueOf(row)
      ),
  ];
  indexed.sort((left, right) {
    final a = left.value;
    final b = right.value;
    // Keep unavailable values last, and keep source order for ties.
    final int compare;
    if (a == null || b == null) {
      compare = a == b
          ? 0
          : a == null
              ? 1
              : -1;
    } else {
      compare = choice.descending ? b.compareTo(a) : a.compareTo(b);
    }
    return compare == 0 ? left.index.compareTo(right.index) : compare;
  });
  return [for (final item in indexed) item.row];
}

num? _sortNumber(Object? value) {
  final number = value is num ? value : null;
  return number != null && number.isFinite ? number : null;
}

IconData _sortIcon(bool? descending) => switch (descending) {
      true => Icons.arrow_downward,
      false => Icons.arrow_upward,
      null => Icons.swap_vert,
    };

String _sortDirection(AppLocalizations l, bool descending) =>
    descending ? l.sortDescending : l.sortAscending;

class _SortHeader<T extends Object> extends StatelessWidget {
  const _SortHeader({
    required this.field,
    required this.index,
    required this.current,
    required this.onChanged,
    this.end = false,
    this.enabled = true,
  });

  final _SortField<T> field;
  final int index;
  final _SortChoice? current;
  final ValueChanged<_SortChoice?> onChanged;
  final bool end;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final active = current?.column == index;
    final color = active ? colors.primary : colors.onSurfaceVariant;
    final label = enabled && active
        ? '${field.label}, ${_sortDirection(l, current!.descending)}'
        : field.label;
    return TextButton(
      onPressed: enabled ? () => onChanged(field.next(index, current)) : null,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
        alignment: end
            ? AlignmentDirectional.centerEnd
            : AlignmentDirectional.centerStart,
        minimumSize: const Size(0, 40),
        foregroundColor: color,
        disabledForegroundColor: colors.onSurfaceVariant,
      ),
      child: Semantics(
        label: label,
        excludeSemantics: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
                child: Text(field.label,
                    textAlign: end ? TextAlign.end : TextAlign.start)),
            if (enabled) ...[
              const SizedBox(width: 2),
              Icon(_sortIcon(active ? current!.descending : null), size: 14),
            ],
          ],
        ),
      ),
    );
  }
}

class _SortMenu<T extends Object> extends StatelessWidget {
  const _SortMenu({
    required this.fields,
    required this.current,
    required this.onChanged,
    this.iconOnly = false,
    this.canReapply = false,
    this.label,
  });

  final List<_SortField<T>> fields;
  final _SortChoice? current;
  final ValueChanged<_SortChoice?> onChanged;
  final bool iconOnly;
  final bool canReapply;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final order = current;
    final controlLabel = label ?? l.sortLabel;
    final selection = order == null
        ? controlLabel
        : '${fields[order.column].label} · ${_sortDirection(l, order.descending)}';
    final colors = Theme.of(context).colorScheme;
    final color = current == null ? colors.onSurfaceVariant : colors.primary;
    return Semantics(
      container: !iconOnly,
      button: !iconOnly,
      child: PopupMenuButton<int>(
        tooltip: order != null ? '$controlLabel: $selection' : controlLabel,
        onSelected: (index) {
          onChanged(switch (index) {
            -1 => null,
            -2 => order,
            _ => fields[index].next(index, order),
          });
        },
        itemBuilder: (_) => [
          if (canReapply) PopupMenuItem(value: -2, child: Text(l.sortReapply)),
          if (order != null)
            PopupMenuItem(value: -1, child: Text(l.sortOriginal)),
          for (final (index, field) in fields.indexed)
            PopupMenuItem(
              value: index,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: order?.column == index
                    ? Text(
                        '${field.label} · ${_sortDirection(l, order!.descending)}',
                        style: TextStyle(color: colors.primary))
                    : Text(field.label),
              ),
            ),
        ],
        icon: iconOnly ? Icon(Icons.sort, size: 19, color: color) : null,
        child: iconOnly
            ? null
            : ExcludeSemantics(
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.sort, size: 17, color: color),
                      const SizedBox(width: 6),
                      Flexible(
                          child:
                              Text(selection, style: TextStyle(color: color))),
                    ],
                  ),
                ),
              ),
      ),
    );
  }
}
