part of 'main.dart';

enum WatchView { watchlist, recommended, trending }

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

IconData sectorIcon(String sector) => switch (sector) {
      'PCB' => Icons.developer_board_outlined,
      '封测' => Icons.memory_outlined,
      '昇腾' => Icons.cloud_queue,
      '家装' => Icons.home_work_outlined,
      _ => Icons.folder_outlined,
    };

const _up = Color(0xffffa899);
const _down = Color(0xff86dbc2);
const _numbers = TextStyle(fontFeatures: [FontFeature.tabularFigures()]);

class _DeskLink extends StatelessWidget {
  const _DeskLink({
    required this.selected,
    required this.icon,
    required this.text,
    required this.onPressed,
  });

  final bool selected;
  final IconData icon;
  final String text;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      child: TextButton.icon(
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 48),
          backgroundColor: selected ? colors.primaryContainer : null,
          foregroundColor:
              selected ? colors.onPrimaryContainer : colors.onSurfaceVariant,
        ),
        onPressed: onPressed,
        icon: Icon(icon, size: 18),
        label: Text(text),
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
              border: const OutlineInputBorder(),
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
                    border: const OutlineInputBorder(),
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
                    border: const OutlineInputBorder(),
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
          SizedBox(width: 256, child: _accountRail(current)),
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

  Widget _newAccount() => IconButton.outlined(
        tooltip: l.newAccount,
        onPressed: savingAccount ? null : () => unawaited(changeAccountName()),
        icon: const Icon(Icons.add, size: 20),
        style: IconButton.styleFrom(minimumSize: const Size.square(48)),
      );

  Widget _accountRail(ResearchAccount current) => ColoredBox(
        color: colors.surface,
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
                  borderRadius: BorderRadius.circular(12),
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
                              borderRadius: BorderRadius.circular(12)),
                          leading: const Icon(Icons.folder_outlined, size: 21),
                          title: Text(accountLabel(item),
                              maxLines: 2, overflow: TextOverflow.ellipsis),
                          subtitle: Text(l.stockCount(item.stocks.length)),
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
                border: const OutlineInputBorder(),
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
              EdgeInsets.fromLTRB(desktop ? 32 : 16, 24, desktop ? 32 : 16, 32),
          children: [
            if (!desktop) ...[
              _compactAccounts(current),
              const SizedBox(height: 20)
            ],
            _workspaceHeading(current, desktop),
            if (savingAccount) const LinearProgressIndicator(),
            const SizedBox(height: 24),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _viewLink(
                    WatchView.watchlist, l.watchlist, Icons.bookmark_border),
                _viewLink(
                    WatchView.recommended, l.recommendations, Icons.auto_graph),
                _viewLink(WatchView.trending, l.trending,
                    Icons.local_fire_department_outlined),
              ],
            ),
            const SizedBox(height: 20),
            Semantics(
                header: true,
                child: Text(l.sector,
                    style: Theme.of(context).textTheme.titleMedium)),
            const SizedBox(height: 10),
            _sectorCards(),
            const SizedBox(height: 16),
            if (watchView == WatchView.watchlist)
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final filter in [null, unclassified])
                  ChoiceChip(
                    label: Text(sectorLabel(l, filter)),
                    selected: sectorFilter == filter,
                    onSelected: (_) => selectSector(filter),
                  ),
              ])
            else
              _discoveryDetails(),
            const SizedBox(height: 12),
            _stockBoard(),
          ],
        ),
      ),
    );
  }

  Widget _workspaceHeading(ResearchAccount current, bool desktop) {
    final headline = Semantics(
      header: true,
      child: Text(
        desktop ? accountLabel(current) : l.accountDesk,
        style: Theme.of(context).textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: -0.5,
            ),
      ),
    );
    return Container(
      padding: EdgeInsets.all(desktop ? 24 : 16),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: 12,
        spacing: 16,
        children: [
          Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                headline,
                const SizedBox(height: 6),
                Text(l.stockCount(current.stocks.length),
                    style: TextStyle(color: colors.onSurfaceVariant)),
              ]),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 48),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: savingAccount ? null : add,
            icon: const Icon(Icons.add, size: 20),
            label: Text(l.addSymbol),
          ),
        ],
      ),
    );
  }

  Widget _viewLink(WatchView view, String label, IconData icon) => _DeskLink(
        selected: watchView == view,
        icon: icon,
        text: label,
        onPressed: () => setWatchView(view),
      );

  Widget _sectorCards() => LayoutBuilder(
        builder: (context, box) {
          final scaled = MediaQuery.textScalerOf(context).scale(16);
          final columns = box.maxWidth >= 690 && scaled <= 21
              ? 4
              : box.maxWidth >= 280 && scaled <= 25
                  ? 2
                  : 1;
          final width = (box.maxWidth - (columns - 1) * 8) / columns;
          return Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final sector in sectorIds)
                SizedBox(width: width, child: _sectorCard(sector)),
            ],
          );
        },
      );

  Widget _sectorCard(String sector) {
    final watchlist = watchView == WatchView.watchlist;
    final selected = (watchlist ? sectorFilter : discoverySector) == sector;
    final count = watchlist
        ? watch.where((stock) => stock.sector == sector).length
        : catalog[sector]?.length;
    final radius = BorderRadius.circular(12);
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? colors.primaryContainer : colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
              color: selected ? colors.primary : colors.outlineVariant),
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: () => selectSector(sector),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Icon(sectorIcon(sector), size: 23, color: colors.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(sectorLabel(l, sector),
                            style:
                                const TextStyle(fontWeight: FontWeight.w700)),
                        if (count != null)
                          Text(
                              watchlist
                                  ? l.stockCount(count)
                                  : l.sampleCount(count),
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(color: colors.onSurfaceVariant)),
                      ]),
                ),
              ],
            ),
          ),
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
      spacing: 12,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(recommended ? l.recommendationMethod : l.trendingMethod,
            style: TextStyle(color: colors.onSurfaceVariant)),
        if (date != null)
          Text(l.marketDate(date),
              style: _numbers.copyWith(color: colors.primary)),
        if (recommended && widget.connectOnStart)
          IconButton(
            tooltip: l.refresh,
            onPressed: screening.contains(discoverySector)
                ? null
                : () => unawaited(screenSector(discoverySector)),
            icon: const Icon(Icons.refresh, size: 20),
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
    final rows = <Widget Function(bool)>[];
    if (watchlist) {
      for (final stock in watch) {
        if (sectorFilter == null || stock.sector == sectorFilter) {
          rows.add((compact) => _stockRow(stock, compact));
        }
      }
      if (rows.isEmpty)
        state = _empty(Icons.bookmark_border,
            sectorFilter == null ? l.watchEmpty : l.sectorEmpty);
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
          rows.add((compact) => _stockRow(
                WatchStock(signal.symbol, discoverySector),
                compact,
                rank: index + 1,
                signal: signal,
              ));
        }
      }
    } else {
      for (final (index, stock) in _trending.indexed) {
        rows.add((compact) => _stockRow(
              WatchStock(stock.symbol, discoverySector, name: stock.name),
              compact,
              rank: index + 1,
            ));
      }
      if (rows.isEmpty)
        state = _empty(Icons.local_fire_department_outlined,
            catalog.isEmpty ? l.sampleWaiting : l.trendingUnavailable);
    }
    return LayoutBuilder(builder: (context, box) {
      final compact =
          box.maxWidth < 620 || MediaQuery.textScalerOf(context).scale(16) > 23;
      return Material(
        color: colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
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
            if (rows.isNotEmpty && !compact) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 64, 12),
                child: _stockColumns(
                  Text(l.stockColumn),
                  Text(watchlist
                      ? l.sector
                      : recommended
                          ? l.signalColumn
                          : ''),
                  Text(l.priceColumn, textAlign: TextAlign.end),
                  Text(l.changeColumn, textAlign: TextAlign.end),
                ),
              ),
              Divider(height: 1, color: colors.outlineVariant),
            ],
            for (final (index, row) in rows.indexed) ...[
              if (index > 0) Divider(height: 1, color: colors.outlineVariant),
              row(compact),
            ],
          ],
        ),
      );
    });
  }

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
            : const SizedBox.shrink())
        : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (signalLabel != null)
              Text(signalLabel, style: TextStyle(color: colors.primary)),
            Text(l.volumeRatio(numText(signal.relativeVolume)), style: muted),
          ]);
    final cached = quote != null && (quote['stale'] == true || !connected);
    final price = Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(numText(quote?['price']),
            textAlign: TextAlign.end, style: _numbers),
        if (cached)
          Text(l.cached,
              textAlign: TextAlign.end,
              style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12)),
      ],
    );
    final priceChange = Text(
      change is num ? '${change > 0 ? '+' : ''}${numText(change)}%' : '—',
      textAlign: TextAlign.end,
      style: _numbers.copyWith(
        color: change is num && change != 0
            ? (change > 0 ? _up : _down)
            : colors.onSurfaceVariant,
      ),
    );
    final name = rank == null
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
    return Row(
      children: [
        Expanded(
          child: InkWell(
            onTap: () => openStock(stock.symbol),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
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
            ),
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
