part of 'main.dart';

enum WatchView { watchlist, recommended, trending }

typedef _StockTableRow = ({WatchStock stock, int? rank, SectorSignal? signal});
typedef _StockQuoteOrder = ({
  Map<String, num?> values,
  Map<String, int> positions,
});

String tickerLabel(String symbol) {
  if (RegExp(r'^(sh|sz|bj)[0-9]{6}$').hasMatch(symbol)) {
    return '${symbol.substring(2)}.${symbol.substring(0, 2).toUpperCase()}';
  }
  return symbol;
}

String sectorLabel(AppLocalizations l, String? id) => switch (id) {
      'PCB' => l.pcbSector,
      '封测' => l.packagingSector,
      '昇腾' => l.ascendSector,
      '家装' => l.homeSector,
      null => l.allSectors,
      _ => l.unclassified,
    };

Color _quoteColor(ColorScheme colors, num? change) {
  if (change == null || change == 0) return colors.onSurfaceVariant;
  final dark = colors.brightness == Brightness.dark;
  return change > 0
      ? (dark ? const Color(0xffffa4ae) : const Color(0xffaa2747))
      : (dark ? const Color(0xff86dbc2) : const Color(0xff08775b));
}

const _numbers = TextStyle(fontFeatures: [FontFeature.tabularFigures()]);

class _DeskLink extends StatelessWidget {
  const _DeskLink({
    required this.selected,
    this.icon,
    required this.text,
    required this.onPressed,
    this.focusNode,
  });

  final bool selected;
  final IconData? icon;
  final String text;
  final VoidCallback onPressed;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      child: TextButton.icon(
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 44),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          backgroundColor: selected ? colors.primaryContainer : null,
          foregroundColor:
              selected ? colors.onPrimaryContainer : colors.onSurfaceVariant,
        ),
        onPressed: onPressed,
        focusNode: focusNode,
        icon: icon == null ? null : Icon(icon, size: 18),
        label: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .11),
          child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
    );
  }
}

class _AccountNameDialog extends StatefulWidget {
  const _AccountNameDialog({this.initial, required this.isTaken});
  final String? initial;
  final bool Function(String) isTaken;

  @override
  State<_AccountNameDialog> createState() => _AccountNameDialogState();
}

class _AccountNameDialogState extends State<_AccountNameDialog> {
  final form = GlobalKey<FormState>();
  late final controller = TextEditingController(text: widget.initial);

  void submit() {
    if (form.currentState!.validate())
      Navigator.pop(context, controller.text.trim());
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return AlertDialog(
      scrollable: true,
      title: Text(widget.initial == null ? l.newAccount : l.renameAccount),
      content: SizedBox(
        width: 360,
        child: Form(
          key: form,
          child: TextFormField(
            controller: controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => submit(),
            decoration: InputDecoration(
              labelText: l.accountName,
              hintText: l.accountNameHint,
            ),
            validator: (value) {
              final name = value?.trim() ?? '';
              if (name.isEmpty) return l.accountNameRequired;
              if (name.characters.length > 32) return l.accountNameTooLong;
              if (widget.isTaken(name)) return l.accountNameExists;
              return null;
            },
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: Text(l.cancel)),
        FilledButton(onPressed: submit, child: Text(l.save)),
      ],
    );
  }
}

class _StockDialog extends StatefulWidget {
  const _StockDialog({
    this.stock,
    this.initialSector,
    required this.watched,
    required this.resolveSymbol,
    required this.resolveSector,
    required this.resolveName,
  });

  final WatchStock? stock;
  final String? initialSector;
  final Set<String> watched;
  final String? Function(String) resolveSymbol;
  final String Function(String) resolveSector;
  final String? Function(String) resolveName;

  @override
  State<_StockDialog> createState() => _StockDialogState();
}

class _StockDialogState extends State<_StockDialog> {
  final form = GlobalKey<FormState>();
  final controller = TextEditingController();
  late String? selected = widget.stock?.sector ?? widget.initialSector;
  String get sector {
    final symbol = widget.resolveSymbol(controller.text);
    return selected ??
        (symbol == null ? unclassified : widget.resolveSector(symbol));
  }

  void submit() {
    if (!form.currentState!.validate()) return;
    final old = widget.stock;
    final symbol = old?.symbol ?? widget.resolveSymbol(controller.text)!;
    Navigator.pop(
        context,
        WatchStock(symbol, sector,
            name: old?.name ?? widget.resolveName(symbol)));
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final editing = widget.stock != null;
    return AlertDialog(
      scrollable: true,
      title: Text(editing ? l.moveStock : l.addSymbol),
      content: SizedBox(
        width: 360,
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (editing)
                Text(tickerLabel(widget.stock!.symbol), style: _numbers)
              else
                TextFormField(
                  controller: controller,
                  autofocus: true,
                  autocorrect: false,
                  onChanged: (_) {
                    if (selected == null) setState(() {});
                  },
                  onFieldSubmitted: (_) => submit(),
                  decoration: InputDecoration(
                    labelText: l.symbolField,
                    hintText: l.symbolHint,
                    errorMaxLines: 3,
                  ),
                  validator: (value) {
                    final symbol = widget.resolveSymbol(value ?? '');
                    if (symbol == null) return l.badTicker;
                    if (widget.watched.contains(symbol))
                      return l.symbolAlreadyAdded;
                    return null;
                  },
                ),
              const SizedBox(height: 16),
              InputDecorator(
                decoration: InputDecoration(
                    labelText: l.sector,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12)),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: sectorIds.contains(sector) ? sector : unclassified,
                    isExpanded: true,
                    onChanged: (value) => setState(() => selected = value),
                    items: [
                      for (final id in [...sectorIds, unclassified])
                        DropdownMenuItem(
                            value: id, child: Text(sectorLabel(l, id))),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: Text(l.cancel)),
        FilledButton(onPressed: submit, child: Text(editing ? l.save : l.add)),
      ],
    );
  }
}

extension _Workspace on _Desk {
  ColorScheme get colors => Theme.of(context).colorScheme;

  Widget workspace() {
    final current = account;
    if (current == null) {
      return Center(
        child: accountLoadFailed
            ? _empty(Icons.folder_off_outlined, l.accountLoadFailed,
                action:
                    TextButton(onPressed: loadAccounts, child: Text(l.retry)))
            : const CircularProgressIndicator(),
      );
    }
    return LayoutBuilder(builder: (context, box) {
      final desktop = box.maxWidth >= 850;
      final content = _workspaceContent(current, desktop);
      if (!desktop) return content;
      return Row(
        children: [
          SizedBox(width: 228, child: _accountRail(current)),
          VerticalDivider(width: 1, color: colors.outlineVariant),
          Expanded(child: content),
        ],
      );
    });
  }

  Widget _accountOptions() => PopupMenuButton<String>(
        tooltip: l.accountMenu,
        enabled: !savingAccount,
        icon: const Icon(Icons.more_horiz),
        onSelected: (choice) {
          if (choice == 'rename') {
            unawaited(changeAccountName(rename: true));
          } else {
            unawaited(deleteAccount());
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem(value: 'rename', child: Text(l.renameAccount)),
          PopupMenuItem(
            value: 'delete',
            enabled: book!.accounts.length > 1,
            child: Text(
                book!.accounts.length > 1 ? l.deleteAccount : l.lastAccount),
          ),
        ],
      );

  Widget _newAccount() => IconButton(
        tooltip: l.newAccount,
        onPressed: savingAccount ? null : () => unawaited(changeAccountName()),
        icon: const Icon(Icons.add, size: 20),
        style: IconButton.styleFrom(minimumSize: const Size.square(48)),
      );

  Widget _accountRail(ResearchAccount current) => ColoredBox(
        color: colors.surfaceContainerLow,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
          children: [
            Row(
              children: [
                Expanded(
                    child: Text(l.accounts,
                        style: Theme.of(context).textTheme.titleMedium)),
                _newAccount(),
              ],
            ),
            const SizedBox(height: 16),
            for (final item in book!.accounts)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  borderRadius: BorderRadius.circular(6),
                  color: item.id == current.id
                      ? colors.primaryContainer
                      : colors.surfaceContainerLow,
                  child: Row(
                    children: [
                      Expanded(
                        child: ListTile(
                          selected: item.id == current.id,
                          selectedColor: colors.onPrimaryContainer,
                          enabled: !savingAccount,
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 12),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(6)),
                          minLeadingWidth: 20,
                          horizontalTitleGap: 8,
                          leading: const Icon(Icons.folder_outlined, size: 20),
                          title: Text(accountLabel(item),
                              maxLines: 2, overflow: TextOverflow.ellipsis),
                          onTap: () => selectAccount(item.id),
                        ),
                      ),
                      if (item.id == current.id) _accountOptions(),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 12),
            Text(l.accountScope,
                style: TextStyle(color: colors.onSurfaceVariant)),
          ],
        ),
      );

  Widget _compactAccounts(ResearchAccount current) => Row(
        children: [
          Expanded(
            child: InputDecorator(
              decoration: InputDecoration(
                labelText: l.accounts,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: current.id,
                  onChanged: savingAccount
                      ? null
                      : (value) {
                          if (value != null) selectAccount(value);
                        },
                  items: [
                    for (final item in book!.accounts)
                      DropdownMenuItem(
                        value: item.id,
                        child: Text(accountLabel(item),
                            overflow: TextOverflow.ellipsis),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          _newAccount(),
          _accountOptions(),
        ],
      );

  Widget _workspaceContent(ResearchAccount current, bool desktop) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1250),
        child: ListView(
          key: const PageStorageKey('account-workspace'),
          padding:
              EdgeInsets.fromLTRB(desktop ? 28 : 16, 20, desktop ? 28 : 16, 24),
          children: [
            if (!desktop) ...[
              _compactAccounts(current),
              const SizedBox(height: 16),
            ],
            _workspaceHeading(current, desktop),
            if (savingAccount) const LinearProgressIndicator(),
            const SizedBox(height: 16),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: SizedBox(
                width: 430,
                child: _SlidingSegments(
                  items: {
                    WatchView.watchlist: l.watchlist,
                    WatchView.recommended: l.recommendations,
                    WatchView.trending: l.trending,
                  },
                  selected: watchView,
                  onChanged: setWatchView,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _sectorPicker(),
                if (watchView != WatchView.watchlist) _discoveryDetails(),
              ],
            ),
            const SizedBox(height: 8),
            _stockBoard(),
            if (watchView != WatchView.watchlist)
              _Disclosure(
                key: PageStorageKey(watchView),
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 12),
                title: Text(l.rankingMethod),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(watchView == WatchView.recommended
                      ? l.recommendationMethod
                      : l.trendingMethod),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _workspaceHeading(ResearchAccount current, bool desktop) {
    final heading = Theme.of(context).textTheme.titleLarge;
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      runSpacing: 8,
      spacing: 16,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (desktop) ...[
              Semantics(
                header: true,
                child: Text(accountLabel(current),
                    style: heading?.copyWith(fontWeight: FontWeight.w700)),
              ),
              const SizedBox(height: 4),
            ],
            Text(l.stockCount(watch.length),
                style: TextStyle(color: colors.onSurfaceVariant)),
          ],
        ),
        FilledButton.icon(
          onPressed: savingAccount ? null : add,
          icon: const Icon(Icons.add, size: 18),
          label: Text(l.addSymbol),
        ),
      ],
    );
  }

  Widget _sectorPicker() {
    final watchlist = watchView == WatchView.watchlist;
    final selected = watchlist ? sectorFilter : discoverySector;
    final sectors = [
      if (watchlist) null,
      ...sectorIds,
      if (watchlist) unclassified,
    ];
    return PopupMenuButton<String>(
      initialValue: selected ?? '',
      tooltip: l.sector,
      onSelected: (sector) => selectSector(sector.isEmpty ? null : sector),
      itemBuilder: (_) => [
        for (final sector in sectors)
          PopupMenuItem(
            value: sector ?? '',
            child: Text(sectorLabel(l, sector)),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.filter_list, size: 18, color: colors.onSurfaceVariant),
            const SizedBox(width: 8),
            Flexible(child: Text(sectorLabel(l, selected))),
            const SizedBox(width: 4),
            Icon(Icons.expand_more, size: 16, color: colors.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  String? _quoteDay(String symbol) {
    final raw = quotes[symbol]?['as_of'];
    if (raw is! String) return null;
    final stamp = DateTime.tryParse(raw);
    if (stamp == null) return null;
    final china = stamp.toUtc().add(const Duration(hours: 8));
    return china.toIso8601String().split('T').first;
  }

  List<SectorStock> get _trending {
    final candidates = (catalog[discoverySector] ?? const <SectorStock>[])
        .where((stock) =>
            quotes[stock.symbol]?['change_pct'] is num &&
            _quoteDay(stock.symbol) != null)
        .toList();
    candidates.sort((a, b) {
      final date = _quoteDay(b.symbol)!.compareTo(_quoteDay(a.symbol)!);
      if (date != 0) return date;
      final delta = (quotes[b.symbol]!['change_pct'] as num)
          .abs()
          .compareTo((quotes[a.symbol]!['change_pct'] as num).abs());
      return delta != 0 ? delta : a.symbol.compareTo(b.symbol);
    });
    if (candidates.isEmpty) return candidates;
    final date = _quoteDay(candidates.first.symbol);
    return candidates
        .where((stock) => _quoteDay(stock.symbol) == date)
        .toList();
  }

  Widget _discoveryDetails() {
    final recommended = watchView == WatchView.recommended;
    final ranked = recommended ? const <SectorStock>[] : _trending;
    final date = recommended
        ? signalDates[discoverySector]
        : ranked.isEmpty
            ? null
            : _quoteDay(ranked.first.symbol);
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (date != null)
          Text(l.marketDate(date),
              style: _numbers.copyWith(color: colors.onSurfaceVariant)),
        if (recommended && widget.connectOnStart)
          IconButton(
            tooltip: l.refresh,
            onPressed: screening.contains(discoverySector)
                ? null
                : () => unawaited(screenSector(discoverySector)),
            icon: const Icon(Icons.refresh, size: 18),
          ),
      ],
    );
  }

  Widget _empty(IconData icon, String text, {Widget? action}) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: colors.primary, size: 28),
            const SizedBox(height: 10),
            Text(text,
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.onSurfaceVariant)),
            if (action != null) ...[const SizedBox(height: 8), action],
          ],
        ),
      );

  Widget _stockBoard() {
    final watchlist = watchView == WatchView.watchlist;
    final recommended = watchView == WatchView.recommended;
    final screen = signals[discoverySector];
    Widget? state;
    final rows = <_StockTableRow>[];
    if (watchlist) {
      for (final stock in watch) {
        if (sectorFilter == null || stock.sector == sectorFilter) {
          rows.add((stock: stock, rank: null, signal: null));
        }
      }
      if (rows.isEmpty) {
        state = _empty(Icons.bookmark_border,
            sectorFilter == null ? l.watchEmpty : l.sectorEmpty);
      }
    } else if (recommended) {
      if (screening.contains(discoverySector) && screen == null) {
        state = _empty(Icons.auto_graph, l.waitingRanking,
            action: const LinearProgressIndicator());
      } else if (screenErrors.contains(discoverySector) && screen == null) {
        state = _empty(Icons.cloud_off_outlined, l.screenFailed);
      } else if (!widget.connectOnStart && screen == null) {
        state = _empty(Icons.cloud_off_outlined, l.sampleWaiting);
      } else if (screen == null || screen.isEmpty) {
        state = _empty(Icons.auto_graph, l.rankUnavailable);
      } else {
        for (final (index, signal) in screen.indexed) {
          rows.add((
            stock: WatchStock(signal.symbol, discoverySector),
            rank: index + 1,
            signal: signal,
          ));
        }
      }
    } else {
      for (final (index, stock) in _trending.indexed) {
        rows.add((
          stock: WatchStock(stock.symbol, discoverySector, name: stock.name),
          rank: index + 1,
          signal: null,
        ));
      }
      if (rows.isEmpty) {
        state = _empty(Icons.local_fire_department_outlined,
            catalog.isEmpty ? l.sampleWaiting : l.trendingUnavailable);
      }
    }
    final order = stockOrders[watchView];
    final frozen = stockQuoteOrders[watchView];
    num? quoteValue(_StockTableRow row, String key, int index) {
      final symbol = row.stock.symbol;
      if (order?.column == index && frozen != null) {
        return frozen.values[symbol];
      }
      return _sortNumber(quotes[symbol]?[key]);
    }

    final fields = <_SortField<_StockTableRow>>[
      _SortField(
          l.stockNameColumn,
          (row) =>
              label(row.stock.symbol, savedName: row.stock.name).toLowerCase()),
      if (watchlist)
        _SortField(
            l.sector,
            (row) => row.stock.sector == unclassified
                ? null
                : sectorLabel(l, row.stock.sector).toLowerCase())
      else if (recommended)
        _SortField(
            l.volumeColumn, (row) => _sortNumber(row.signal?.relativeVolume),
            descending: true)
      else
        _SortField(l.rankColumn, (row) => row.rank),
      _SortField(l.priceColumn, (row) => quoteValue(row, 'price', 2),
          descending: true),
      _SortField(l.changeColumn, (row) => quoteValue(row, 'change_pct', 3),
          descending: true),
      _SortField(l.tickerColumn, (row) => tickerLabel(row.stock.symbol)),
      if (recommended) ...[
        _SortField(l.rankColumn, (row) => row.rank),
        _SortField(l.signalColumn, (row) {
          final signal = row.signal;
          if (signal == null) return null;
          if (signal.volumeConfirmed) return 3;
          if (signal.closeBreakout) return 2;
          if (signal.strictIntervals >= 2) return 1;
          return null;
        }, descending: true),
      ],
    ];
    void changeOrder(_SortChoice? next) {
      final column = next?.column;
      final key = column == 2
          ? 'price'
          : column == 3
              ? 'change_pct'
              : null;
      // Use the quote snapshot the user sorted, so later ticks cannot move
      // the row being read or operated on underneath the user.
      _changeStockOrder(
          next,
          key == null
              ? null
              : (
                  values: {
                    for (final row in rows)
                      row.stock.symbol:
                          _sortNumber(quotes[row.stock.symbol]?[key]),
                  },
                  positions: {
                    for (final (index, row) in rows.indexed)
                      row.stock.symbol: index,
                  },
                ));
    }

    final presented = _orderedRows<_StockTableRow>(
      rows,
      fields,
      order,
      sourceIndex:
          frozen == null ? null : (row) => frozen.positions[row.stock.symbol],
    );
    final sortMenu = _SortMenu(
      fields: fields,
      current: order,
      onChanged: changeOrder,
      canReapply: frozen != null,
    );
    return LayoutBuilder(builder: (context, box) {
      final compact =
          box.maxWidth < 620 || MediaQuery.textScalerOf(context).scale(16) > 23;
      return Material(
        color: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: colors.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (recommended &&
                screening.contains(discoverySector) &&
                screen != null)
              const LinearProgressIndicator(),
            if (recommended &&
                screenErrors.contains(discoverySector) &&
                screen != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child:
                    Text(l.screenFailed, style: TextStyle(color: colors.error)),
              ),
            if (state != null) state,
            if (rows.length > 1 && compact) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Align(
                    alignment: AlignmentDirectional.centerEnd, child: sortMenu),
              ),
              Divider(height: 1, color: colors.outlineVariant),
            ],
            if (rows.isNotEmpty && !compact) ...[
              Row(children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 8, 0),
                    child: _stockColumns(
                      _stockHeader(
                          0, fields, order, changeOrder, rows.length > 1),
                      _stockHeader(
                          1, fields, order, changeOrder, rows.length > 1),
                      _stockHeader(
                          2, fields, order, changeOrder, rows.length > 1,
                          end: true),
                      _stockHeader(
                          3, fields, order, changeOrder, rows.length > 1,
                          end: true),
                    ),
                  ),
                ),
                if (rows.length > 1)
                  SizedBox.square(
                    dimension: 48,
                    child: _SortMenu(
                      fields: fields,
                      current: order,
                      onChanged: changeOrder,
                      iconOnly: true,
                      canReapply: frozen != null,
                    ),
                  )
                else
                  const SizedBox(width: 48),
                const SizedBox(width: 8),
              ]),
              Divider(height: 1, color: colors.outlineVariant),
            ],
            for (final (index, row) in presented.indexed) ...[
              if (index > 0) Divider(height: 1, color: colors.outlineVariant),
              KeyedSubtree(
                key: ValueKey(row.stock.symbol),
                child: _stockRow(row.stock, compact,
                    rank: row.rank, signal: row.signal),
              ),
            ],
          ],
        ),
      );
    });
  }

  Widget _stockHeader(
    int index,
    List<_SortField<_StockTableRow>> fields,
    _SortChoice? order,
    ValueChanged<_SortChoice?> onChanged,
    bool enabled, {
    bool end = false,
  }) =>
      _SortHeader(
        field: fields[index],
        index: index,
        current: order,
        onChanged: onChanged,
        enabled: enabled,
        end: end,
      );

  Widget _stockColumns(
          Widget stock, Widget sector, Widget price, Widget change) =>
      Row(
        children: [
          Expanded(flex: 5, child: stock),
          const SizedBox(width: 8),
          Expanded(flex: 4, child: sector),
          const SizedBox(width: 8),
          Expanded(flex: 2, child: price),
          const SizedBox(width: 8),
          Expanded(flex: 2, child: change),
        ],
      );

  Widget _stockRow(WatchStock stock, bool compact,
      {int? rank, SectorSignal? signal}) {
    final quote = quotes[stock.symbol];
    final change = quote?['change_pct'];
    final followed = watch.any((item) => item.symbol == stock.symbol);
    final muted = TextStyle(color: colors.onSurfaceVariant, fontSize: 13);
    final ticker = tickerLabel(stock.symbol);
    final stockName = label(stock.symbol, savedName: stock.name);
    final identity = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(stockName,
            style: const TextStyle(fontWeight: FontWeight.w700),
            maxLines: 2,
            overflow: TextOverflow.ellipsis),
        if (stockName != ticker) Text(ticker, style: muted.merge(_numbers)),
        if (compact) Text(sectorLabel(l, stock.sector), style: muted),
      ],
    );
    final signalLabel = switch (signal) {
      final SectorSignal s when s.volumeConfirmed => l.confirmedBreakout,
      final SectorSignal s when s.closeBreakout => l.closingBreakout,
      final SectorSignal s when s.strictIntervals >= 2 => l.multiTrend,
      _ => null,
    };
    final detail = signal == null
        ? (rank == null
            ? Text(sectorLabel(l, stock.sector), style: muted)
            : Text('$rank', style: _numbers.copyWith(color: colors.primary)))
        : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l.volumeRatio(numText(signal.relativeVolume)), style: muted),
            if (signalLabel != null)
              Text(signalLabel, style: TextStyle(color: colors.primary)),
          ]);
    final cached = quote != null && (quote['stale'] == true || !connected);
    final price = Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(numText(quote?['price']),
            textAlign: TextAlign.end, style: _numbers),
        if (quote?['price'] is num)
          Text([currencyOf(stock.symbol), if (cached) l.cached].join(' · '),
              textAlign: TextAlign.end,
              style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12)),
      ],
    );
    final priceChange = Text(
      change is num ? '${change > 0 ? '+' : ''}${numText(change)}%' : '—',
      textAlign: TextAlign.end,
      style: _numbers.copyWith(
        color: _quoteColor(colors, change is num ? change : null),
      ),
    );
    final name = rank == null || (!compact && signal == null)
        ? identity
        : Row(
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: Text('$rank',
                    style: _numbers.copyWith(
                        color: colors.primary, fontWeight: FontWeight.w700)),
              ),
              Expanded(child: identity),
            ],
          );
    FocusNode? stockAction;
    return Row(
      children: [
        Expanded(
          child: InkWell(
            onTap: () => openStock(stock.symbol, trigger: stockAction),
            child: Builder(builder: (context) {
              stockAction = Focus.maybeOf(context);
              return Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                child: compact
                    ? Row(children: [
                        Expanded(
                            flex: 3,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [name, if (signal != null) detail],
                            )),
                        const SizedBox(width: 8),
                        Expanded(
                            flex: 2,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [price, priceChange],
                            )),
                      ])
                    : _stockColumns(name, detail, price, priceChange),
              );
            }),
          ),
        ),
        if (rank == null)
          PopupMenuButton<String>(
            tooltip: l.stockMenu,
            enabled: !savingAccount,
            onSelected: (choice) {
              if (choice == 'sector') {
                unawaited(moveStock(stock));
              } else {
                remove(stock.symbol);
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(value: 'sector', child: Text(l.moveStock)),
              PopupMenuItem(value: 'remove', child: Text(l.remove)),
            ],
          )
        else if (followed)
          Tooltip(
              message: l.onWatch,
              child: SizedBox.square(
                  dimension: 48,
                  child: Icon(Icons.bookmark_added_outlined,
                      size: 20, color: colors.primary)))
        else
          IconButton(
            tooltip: l.addToWatch,
            onPressed: savingAccount
                ? null
                : () => unawaited(addStock(WatchStock(
                      stock.symbol,
                      stock.sector,
                      name: stock.name ?? knownName(stock.symbol),
                    ))),
            icon: const Icon(Icons.bookmark_add_outlined, size: 20),
          ),
        const SizedBox(width: 8),
      ],
    );
  }
}

extension _AccountContent on _Desk {
  Future<void> loadAccounts() async {
    if (accountLoadFailed) updateState(() => accountLoadFailed = false);
    try {
      final loaded = await AccountBook.load();
      if (!mounted) return;
      updateState(() {
        book = loaded;
        active = account!.stocks.firstOrNull?.symbol;
      });
      subscribe();
    } catch (_) {
      if (mounted) updateState(() => accountLoadFailed = true);
    }
  }

  Future<void> saveAccounts(AccountBook updated,
      {String? selectedStock}) async {
    if (savingAccount) return;
    updateState(() => savingAccount = true);
    try {
      await updated.save();
      if (!mounted) return;
      final switched = account?.id != updated.activeId;
      if (switched) {
        unawaited(chat?.sink.close());
        chat = null;
        editor.clear();
      }
      updateState(() {
        book = updated;
        if (switched) {
          messages.clear();
          researchStopped = false;
          busy = false;
          err = '';
          sectorFilter = null;
        }
        if (selectedStock != null) {
          active = selectedStock;
        } else if (switched || !watch.any((stock) => stock.symbol == active)) {
          active = watch.firstOrNull?.symbol;
        }
      });
      subscribe();
    } catch (_) {
      if (mounted) notice(l.accountSaveFailed);
    } finally {
      if (mounted) updateState(() => savingAccount = false);
    }
  }

  String accountLabel(ResearchAccount account) =>
      account.name ?? l.defaultAccount;

  void selectAccount(String id) {
    if (book == null || id == book!.activeId) return;
    unawaited(saveAccounts(AccountBook(book!.accounts, id)));
  }

  Future<void> changeAccountName({bool rename = false}) async {
    final current = account;
    if (current == null || savingAccount) return;
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _AccountNameDialog(
        initial: rename ? accountLabel(current) : null,
        isTaken: (value) => book!.accounts.any((item) =>
            (!rename || item.id != current.id) &&
            accountLabel(item).toLowerCase() == value.toLowerCase()),
      ),
    );
    if (!mounted || name == null) return;
    if (rename) {
      await saveAccounts(
          book!.replace(ResearchAccount(current.id, name, current.stocks)));
    } else {
      final id = DateTime.now().microsecondsSinceEpoch.toString();
      await saveAccounts(AccountBook(
          [...book!.accounts, ResearchAccount(id, name, const [])], id));
      if (mounted && account?.id == id) setWatchView(WatchView.watchlist);
    }
  }

  Future<void> deleteAccount() async {
    final current = account;
    if (current == null || savingAccount || book!.accounts.length < 2) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.deleteAccount),
        content: Text('${accountLabel(current)}\n\n${l.accountDeleteBody}'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: Text(l.cancel)),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.delete),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final remaining =
        book!.accounts.where((item) => item.id != current.id).toList();
    await saveAccounts(AccountBook(remaining, remaining.first.id));
  }

  String? inputSymbol(String input) {
    final query = input.trim().toLowerCase();
    if (query.isEmpty) return null;
    for (final stock in sectorStocks) {
      if (stock.name.toLowerCase() == query ||
          stock.nameEn?.toLowerCase() == query) {
        return stock.symbol;
      }
    }
    for (final stock in AccountBook.initial.active.stocks) {
      if (stock.name == query) return stock.symbol;
    }
    return watchSymbol(input);
  }

  String knownSector(String symbol) {
    for (final key in sectorIds) {
      if (catalog[key]?.any((stock) => stock.symbol == symbol) == true)
        return key;
    }
    return AccountBook.initial.active.stocks
            .where((stock) => stock.symbol == symbol)
            .firstOrNull
            ?.sector ??
        unclassified;
  }

  String? knownName(String symbol) =>
      sectorStocks.where((stock) => stock.symbol == symbol).firstOrNull?.name ??
      AccountBook.initial.active.stocks
          .where((stock) => stock.symbol == symbol)
          .firstOrNull
          ?.name;

  Future<void> add() async {
    if (account == null || savingAccount) return;
    if (watch.length >= maxWatchlistSize) {
      notice(l.watchlistFull);
      return;
    }
    final current = account!;
    final stock = await showDialog<WatchStock>(
      context: context,
      builder: (_) => _StockDialog(
        initialSector:
            watchView == WatchView.watchlist ? sectorFilter : discoverySector,
        watched: current.stocks.map((stock) => stock.symbol).toSet(),
        resolveSymbol: inputSymbol,
        resolveSector: knownSector,
        resolveName: knownName,
      ),
    );
    if (!mounted || stock == null || account?.id != current.id) return;
    await addStock(stock);
  }

  /// A bound device keeps its watchlist on the brokerage account; the local book
  /// stays as an offline mirror so quotes and screening still work.
  Future<bool> pushWatch(WatchStock stock, {bool remove = false}) async {
    final broker = chain?.broker;
    if (!bound || broker == null) return false;
    final snapshot = chain!;
    try {
      final described = await chainApi().post(
        '/api/identity/accounts/${broker.id}/watch/${normalSymbol(stock.symbol)}',
        remove ? const {} : {'name': stock.name ?? '', 'sector': stock.sector},
        method: remove ? 'delete' : 'put',
      );
      if (!mounted) return false;
      updateState(() => chain = ChainSnapshot(
          bound: true,
          broker: BrokerAccount.fromJson(described),
          wallets: snapshot.wallets,
          transfers: snapshot.transfers,
          cash: snapshot.cash,
          positions: snapshot.positions,
          fills: snapshot.fills));
      return true;
    } on ApiFailure catch (failure) {
      notice(failure.message);
      return false;
    } catch (_) {
      notice(l.chainUnavailable);
      return false;
    }
  }

  Future<void> addStock(WatchStock stock) async {
    final current = account;
    if (current == null ||
        savingAccount ||
        watch.any((item) => item.symbol == stock.symbol)) return;
    if (watch.length >= maxWatchlistSize) {
      notice(l.watchlistFull);
      return;
    }
    if (bound && !await pushWatch(stock)) return;
    await saveAccounts(
        book!.replace(ResearchAccount(
            current.id, current.name, [...current.stocks, stock])),
        selectedStock: stock.symbol);
    if (mounted && watch.any((item) => item.symbol == stock.symbol)) {
      notice(l.onWatch);
    }
  }

  Future<void> moveStock(WatchStock stock) async {
    final current = account;
    if (current == null || savingAccount) return;
    final updated = await showDialog<WatchStock>(
      context: context,
      builder: (_) => _StockDialog(
        stock: stock,
        watched: const {},
        resolveSymbol: inputSymbol,
        resolveSector: knownSector,
        resolveName: knownName,
      ),
    );
    if (!mounted ||
        updated == null ||
        account?.id != current.id ||
        updated.sector == stock.sector) return;
    if (bound && !await pushWatch(updated)) return;
    await saveAccounts(book!.replace(ResearchAccount(current.id, current.name, [
      for (final item in current.stocks)
        item.symbol == stock.symbol ? updated : item,
    ])));
  }

  void remove(String symbol) {
    final current = account;
    if (current == null) return;
    if (bound) {
      unawaited(pushWatch(WatchStock(symbol, unclassified), remove: true));
    }
    unawaited(saveAccounts(book!.replace(ResearchAccount(
        current.id,
        current.name,
        current.stocks.where((stock) => stock.symbol != symbol).toList()))));
  }
}
