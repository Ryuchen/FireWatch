part of 'main.dart';

/// Amount typed into a wallet or transfer step.
class AmountInput {
  const AmountInput(this.currency, this.amount);
  final String currency;
  final String amount;
}

/// Credentials for binding this device to a server-side account.
class AuthInput {
  const AuthInput(this.username, this.password, this.broker, this.accountName);
  final String username;
  final String password;
  final String broker;
  final String accountName;
}

/// A submitted order ticket.
class OrderTicket {
  const OrderTicket(this.symbol, this.side, this.quantity, this.price);
  final String symbol;
  final String side;
  final int quantity;
  final String price;
}

class _MoneySection extends StatelessWidget {
  const _MoneySection({required this.title, required this.body});

  final String title;
  final Widget body;

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                container: true,
                header: true,
                child:
                    Text(title, style: Theme.of(context).textTheme.titleMedium),
              ),
              const SizedBox(height: 10),
              body,
            ],
          ),
        ),
      );
}

enum _LedgerTableId {
  balances,
  cash,
  holdings,
  transfers,
  fills,
  statementFills,
  statementCash,
  statementPositions,
  mergedFills,
  mergedCash,
}

class _LedgerColumn<T extends Object> {
  const _LedgerColumn(this.field, this.text, {this.numeric = false});

  final _SortField<T> field;
  final String Function(T row) text;
  final bool numeric;
}

extension _LedgerContent on _Desk {
  Widget _ledgerTable<T extends Object>(
      _LedgerTableId id, List<T> rows, List<_LedgerColumn<T>> columns) {
    final fields = [for (final column in columns) column.field];
    final order = ledgerOrders[id];
    final presented = _orderedRows(rows, fields, order);
    final type = Theme.of(context).textTheme;
    final sortable = rows.length > 1;

    void changeOrder(_SortChoice? next) => _changeLedgerOrder(id, next);

    return LayoutBuilder(builder: (context, box) {
      final compact = box.maxWidth < columns.length * 94 ||
          MediaQuery.textScalerOf(context).scale(14) > 20;
      final line = BorderSide(color: colors.outlineVariant);
      if (compact) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (sortable)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: _SortMenu(
                  fields: fields,
                  current: order,
                  onChanged: changeOrder,
                  label: l.sortLedger(_ledgerLabel(id)),
                ),
              ),
            for (final (index, row) in presented.indexed) ...[
              if (index > 0) Divider(height: 1, color: colors.outlineVariant),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(columns.first.text(row),
                        style: type.titleSmall?.merge(_numbers)),
                    ...[
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 12,
                        runSpacing: 4,
                        children: [
                          for (final column in columns.skip(1))
                            Text.rich(
                              TextSpan(
                                style: type.bodySmall
                                    ?.copyWith(color: colors.onSurfaceVariant),
                                children: [
                                  TextSpan(text: '${column.field.label} '),
                                  TextSpan(
                                    text: column.text(row),
                                    style: _numbers.copyWith(
                                        color: colors.onSurface),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      }
      return Table(
        border: TableBorder(horizontalInside: line),
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        children: [
          TableRow(
            children: [
              for (final (index, column) in columns.indexed)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: _SortHeader(
                    field: column.field,
                    index: index,
                    current: order,
                    onChanged: changeOrder,
                    enabled: sortable,
                    end: column.numeric,
                  ),
                ),
            ],
          ),
          for (final row in presented)
            TableRow(children: [
              for (final column in columns)
                Padding(
                  padding:
                      const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
                  child: Text(
                    column.text(row),
                    textAlign: column.numeric ? TextAlign.end : TextAlign.start,
                    style: type.bodySmall?.merge(_numbers),
                  ),
                ),
            ]),
        ],
      );
    });
  }

  String _ledgerLabel(_LedgerTableId id) => switch (id) {
        _LedgerTableId.balances => l.stepWallet,
        _LedgerTableId.cash => l.accountCashTitle,
        _LedgerTableId.holdings => l.positionsTitle,
        _LedgerTableId.transfers => l.walletActivity,
        _LedgerTableId.fills => l.fillsTitle,
        _LedgerTableId.statementFills ||
        _LedgerTableId.mergedFills =>
          l.fillsTitle,
        _LedgerTableId.statementCash ||
        _LedgerTableId.mergedCash =>
          l.ledgerCashFlows,
        _LedgerTableId.statementPositions => l.positionsTitle,
      };

  String _ledgerTime(DateTime? date) {
    if (date == null) return '—';
    final time = date.toLocal();
    final material = MaterialLocalizations.of(context);
    return '${material.formatCompactDate(time)} '
        '${material.formatTimeOfDay(TimeOfDay.fromDateTime(time), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context))}';
  }

  Widget _walletRows(List<WalletRow> rows) =>
      _ledgerTable<WalletRow>(_LedgerTableId.balances, rows, [
        _LedgerColumn(_SortField(l.currencyLabel, (row) => row.currency),
            (row) => row.currency),
        _LedgerColumn(
            _SortField(l.balanceColumn, (row) => row.balance, descending: true),
            (row) => moneyText(row.balance, row.currency),
            numeric: true),
        _LedgerColumn(
            _SortField(l.contributedColumn, (row) => row.contributed,
                descending: true),
            (row) => moneyText(row.contributed, row.currency),
            numeric: true),
      ]);

  Widget _cashRows(List<AccountCash> rows) =>
      _ledgerTable<AccountCash>(_LedgerTableId.cash, rows, [
        _LedgerColumn(_SortField(l.currencyLabel, (row) => row.currency),
            (row) => row.currency),
        _LedgerColumn(
            _SortField(l.availableLabel, (row) => row.cash, descending: true),
            (row) => moneyText(row.cash, row.currency),
            numeric: true),
        _LedgerColumn(
            _SortField(l.realizedLabel, (row) => row.realized,
                descending: true),
            (row) => moneyText(row.realized, row.currency),
            numeric: true),
      ]);

  Widget _holdingRows(List<Holding> rows) =>
      _ledgerTable<Holding>(_LedgerTableId.holdings, rows, [
        _LedgerColumn(
            _SortField(l.stockColumn, (row) => shortLabel(row.symbol)),
            (row) => shortLabel(row.symbol)),
        _LedgerColumn(_SortField(l.currencyLabel, (row) => row.currency),
            (row) => row.currency),
        _LedgerColumn(
            _SortField(l.quantityLabel, (row) => row.quantity,
                descending: true),
            (row) => '${row.quantity}',
            numeric: true),
        _LedgerColumn(
            _SortField(l.averageCost, (row) => row.averageCost,
                descending: true),
            (row) => moneyText(row.averageCost, row.currency),
            numeric: true),
      ]);

  Widget _transferRows(List<WalletTransferRow> rows) {
    final language = Localizations.localeOf(context).languageCode;
    return _ledgerTable<WalletTransferRow>(_LedgerTableId.transfers, rows, [
      _LedgerColumn(
          _SortField(l.transferTypeColumn, (row) => row.label(language)),
          (row) => row.label(language)),
      _LedgerColumn(
          _SortField(l.localTimeColumn, (row) => row.createdAt,
              descending: true),
          (row) => _ledgerTime(row.createdAt)),
      _LedgerColumn(_SortField(l.currencyLabel, (row) => row.currency),
          (row) => row.currency),
      _LedgerColumn(
          _SortField(l.cashChangeColumn, (row) => row.delta, descending: true),
          (row) =>
              '${row.delta > 0 ? '+' : ''}${moneyText(row.delta, row.currency)}',
          numeric: true),
      _LedgerColumn(
          _SortField(l.balanceColumn, (row) => row.balance, descending: true),
          (row) => moneyText(row.balance, row.currency),
          numeric: true),
    ]);
  }

  Widget _fillRows(List<Fill> rows) {
    String side(Fill row) => row.side == 'buy' ? l.buySide : l.sellSide;
    return _ledgerTable<Fill>(_LedgerTableId.fills, rows, [
      _LedgerColumn(_SortField(l.stockColumn, (row) => shortLabel(row.symbol)),
          (row) => shortLabel(row.symbol)),
      _LedgerColumn(
          _SortField(
              l.localTimeColumn, (row) => DateTime.tryParse(row.filledAt),
              descending: true),
          (row) => _ledgerTime(DateTime.tryParse(row.filledAt))),
      _LedgerColumn(_SortField(l.orderSideColumn, side), side),
      _LedgerColumn(_SortField(l.currencyLabel, (row) => row.currency),
          (row) => row.currency),
      _LedgerColumn(
          _SortField(l.quantityLabel, (row) => row.quantity, descending: true),
          (row) => '${row.quantity}',
          numeric: true),
      _LedgerColumn(
          _SortField(
              l.priceLabel, (row) => _sortNumber(num.tryParse(row.price)),
              descending: true),
          (row) => row.price,
          numeric: true),
      _LedgerColumn(_SortField(l.feeLabel, (row) => row.fee, descending: true),
          (row) => moneyText(row.fee, row.currency),
          numeric: true),
      _LedgerColumn(
          _SortField(l.realizedLabel, (row) => row.realized, descending: true),
          (row) => row.realized == null
              ? '—'
              : moneyText(row.realized!, row.currency),
          numeric: true),
    ]);
  }
}

extension _MoneyContent on _Desk {
  /// Restores the persisted viewer and session, then reads the chain once so the
  /// watchlist and the money page agree with the backend.
  Future<void> restoreChain() async {
    viewer = await loadViewer();
    session = await loadSession();
    if (!mounted) return;
    await refreshChain();
  }

  /// One read for the whole simulated chain: binding, wallet, cash, holdings, fills.
  Future<void> refreshChain() async {
    final target = moneyAccount;
    if (target.isEmpty) return;
    try {
      final document =
          await chainApi().get('/api/paper/chain', query: {'account': target});
      if (!mounted) return;
      updateState(() {
        chain = ChainSnapshot.fromJson(document);
        chainError = '';
      });
    } on ApiFailure catch (failure) {
      if (!mounted) return;
      updateState(() => chainError = failure.message);
    } catch (_) {
      if (!mounted) return;
      updateState(() => chainError = l.chainUnavailable);
    }
  }

  /// A bound viewer must present `user:<id>` as the client id, so the identity
  /// is read back after signing in before any money call is made.
  Future<void> adoptIdentity() async {
    final workspace = await chainApi().get('/api/identity/session');
    final user = workspace['user'] as Map<String, dynamic>?;
    final id = user?['id'] as String?;
    if (id == null) return;
    final accounts = workspace['accounts'] as List<dynamic>? ?? const [];
    final first =
        accounts.isEmpty ? null : accounts.first as Map<String, dynamic>?;
    await saveViewer('user:$id');
    if (!mounted) return;
    updateState(() {
      userName = user?['username'] as String? ?? '';
      viewer = 'user:$id';
      brokerId = first?['id'] as String? ?? brokerId;
    });
    await refreshChain();
  }

  Future<void> bindAccount({bool register = false}) async {
    final entered = await showDialog<AuthInput>(
      context: context,
      builder: (_) => _AuthDialog(register: register),
    );
    if (entered == null || !mounted) return;
    updateState(() => chainBusy = true);
    try {
      final result = await chainApi().post(
        register ? '/api/identity/register' : '/api/identity/login',
        {
          'username': entered.username,
          'password': entered.password,
          if (register) 'broker': entered.broker,
          if (register)
            'name': entered.accountName.isEmpty
                ? entered.broker
                : entered.accountName,
        },
      );
      final token = result['session'] as String?;
      if (token == null) throw ApiFailure(l.chainUnavailable);
      await saveSession(token);
      session = token;
      await adoptIdentity();
      notice(bound ? l.chainBoundHint(userName) : l.chainAnonymousHint);
    } on ApiFailure catch (failure) {
      if (mounted) updateState(() => chainError = failure.message);
    } catch (_) {
      if (mounted) updateState(() => chainError = l.chainUnavailable);
    }
    if (mounted) updateState(() => chainBusy = false);
  }

  Future<void> signOut() async {
    try {
      await chainApi().post('/api/identity/logout', const {});
    } catch (_) {/* The local session is dropped either way. */}
    final fresh = uuidV4();
    await saveSession(null);
    await saveViewer(fresh);
    if (!mounted) return;
    updateState(() {
      session = null;
      ledgerAccounts = const [];
      ledgerAccountId = null;
      ledgerSnapshot = null;
      ledgerMerged = null;
      ledgerImportResult = null;
      ledgerFeeDrafts.clear();
      ledgerScheduleDrafts.clear();
      ledgerImportDrafts.clear();
      ledgerImportController.clear();
      ledgerFeeController.clear();
      ledgerNotice = '';
      viewer = fresh;
      userName = '';
      chain = null;
    });
    notice(l.chainAnonymousHint);
  }

  /// One backend write followed by a chain re-read, so every step shows the
  /// balance the ledger actually moved.
  Future<void> moneyStep(Future<Map<String, dynamic>> Function() write) async {
    if (chainBusy) return;
    updateState(() => chainBusy = true);
    try {
      await write();
      await refreshChain();
    } on ApiFailure catch (failure) {
      if (mounted) updateState(() => chainError = failure.message);
    } catch (_) {
      if (mounted) updateState(() => chainError = l.chainUnavailable);
    }
    if (mounted) updateState(() => chainBusy = false);
  }

  Future<AmountInput?> askAmount(String title, String hint) async =>
      showDialog<AmountInput>(
        context: context,
        builder: (_) => _AmountDialog(
            title: title, hint: hint, currencies: const ['CNY', 'HKD', 'USD']),
      );

  Future<void> walletMove(String direction) async {
    final picked = await askAmount(
        direction == 'topup' ? l.walletTopup : l.walletWithdraw, '1000.00');
    if (picked == null) return;
    await moneyStep(() => chainApi().post('/api/paper/wallet', {
          'currency': picked.currency,
          'direction': direction,
          'amount': picked.amount,
          'request_id': uuidV4(),
        }, query: {
          'account': moneyAccount
        }));
  }

  /// Wallet ⇄ brokerage cash. `route: wallet` keeps the money inside the chain
  /// instead of pretending it came from outside.
  Future<void> accountMove(bool toAccount) async {
    final picked = await askAmount(
        toAccount ? l.moveToAccount : l.moveToWallet, '2000.00');
    if (picked == null) return;
    await moneyStep(() => chainApi().post('/api/paper/transfers', {
          'currency': picked.currency,
          'direction': toAccount ? 'deposit' : 'withdraw',
          'route': 'wallet',
          'amount': picked.amount,
          'request_id': uuidV4(),
        }, query: {
          'account': moneyAccount
        }));
  }

  Future<void> placeOrder(String side) async {
    final holdings = chain?.positions ?? const <Holding>[];
    final symbol =
        active ?? watch.firstOrNull?.symbol ?? holdings.firstOrNull?.symbol;
    if (symbol == null) {
      updateState(() => chainError = l.noSelectedStock);
      return;
    }
    final ticket = await showDialog<OrderTicket>(
      context: context,
      builder: (_) => _OrderDialog(
        symbols: {
          symbol,
          for (final stock in watch) stock.symbol,
          for (final holding in holdings) holding.symbol,
        }.toList(),
        initialSymbol: symbol,
        initialSide: side,
        accountLabel: chain?.broker?.name ??
            (account == null ? l.defaultAccount : accountLabel(account!)),
        quotes: Map.of(quotes),
        rule: chain?.broker,
        walletCash: {
          for (final row in chain?.cash ?? const <AccountCash>[])
            row.currency: row.cash
        },
        holdings: {
          for (final row in holdings) row.symbol: row.quantity,
        },
      ),
    );
    if (ticket == null) return;
    await moneyStep(() => chainApi().post('/api/paper/fills', {
          'symbol': ticket.symbol,
          'side': ticket.side,
          'quantity': ticket.quantity,
          'price': ticket.price,
          'request_id': uuidV4(),
        }, query: {
          'account': moneyAccount
        }));
  }

  Widget moneyPage(bool wide) {
    final snapshot = chain;
    final type = Theme.of(context).textTheme;
    final muted = TextStyle(color: colors.onSurfaceVariant);
    final wallets = snapshot?.wallets ?? const <WalletRow>[];
    final cash = snapshot?.cash ?? const <AccountCash>[];
    final positions = snapshot?.positions ?? const <Holding>[];
    final fills = snapshot?.fills ?? const <Fill>[];
    final transfers = snapshot?.transfers ?? const <WalletTransferRow>[];
    final rule = snapshot?.broker;
    final wallet = _MoneySection(
      title: l.stepWallet,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (wallets.isEmpty)
            Text(l.walletEmpty, style: muted)
          else
            _walletRows(wallets),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              TextButton(
                onPressed:
                    chainBusy ? null : () => unawaited(walletMove('topup')),
                child: Text(l.walletTopup),
              ),
              TextButton(
                onPressed:
                    chainBusy ? null : () => unawaited(walletMove('withdraw')),
                child: Text(l.walletWithdraw),
              ),
            ],
          ),
          if (transfers.isNotEmpty)
            _Disclosure(
              key: const PageStorageKey('paper-wallet-history'),
              tilePadding: EdgeInsets.zero,
              title: Text(l.walletActivity),
              child: _transferRows(transfers.take(6).toList()),
            ),
        ],
      ),
    );
    final brokerage = _MoneySection(
      title: l.accountCashTitle,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (cash.isEmpty)
            Text('${l.availableLabel} —', style: muted)
          else
            _cashRows(cash),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              OutlinedButton(
                onPressed:
                    chainBusy ? null : () => unawaited(accountMove(true)),
                child: Text(l.moveToAccount),
              ),
              TextButton(
                onPressed:
                    chainBusy ? null : () => unawaited(accountMove(false)),
                child: Text(l.moveToWallet),
              ),
            ],
          ),
        ],
      ),
    );
    final trading = _MoneySection(
      title: l.stepTrade,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            rule == null
                ? '${l.feeRateLabel}: ${l.feeLocal}'
                : '${l.feeRateLabel}: ${rule.buyBps} / ${rule.sellBps} bps',
            style: muted,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              FilledButton(
                onPressed:
                    chainBusy ? null : () => unawaited(placeOrder('buy')),
                child: Text(l.buySide),
              ),
              OutlinedButton(
                onPressed:
                    chainBusy ? null : () => unawaited(placeOrder('sell')),
                child: Text(l.sellSide),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(l.positionsTitle, style: type.titleSmall),
          const SizedBox(height: 6),
          if (positions.isEmpty)
            Text(l.noPositions, style: muted)
          else
            _holdingRows(positions),
        ],
      ),
    );
    final activity = fills.isEmpty
        ? _MoneySection(
            title: l.fillsTitle, body: Text(l.noFills, style: muted))
        : Card(
            child: _Disclosure(
              key: const PageStorageKey('paper-fill-history'),
              title: Text(l.recentFillCount(fills.length.clamp(0, 8))),
              childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: _fillRows(fills.take(8).toList()),
            ),
          );
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1130),
        child: ListView(
          padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 20, wide ? 28 : 16, 24),
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 4,
              children: [
                Semantics(
                    header: true,
                    child: Text(l.chainTitle, style: type.headlineSmall)),
                IconButton(
                  onPressed: chainBusy ? null : () => unawaited(refreshChain()),
                  tooltip: l.refreshChain,
                  icon: const Icon(Icons.refresh, size: 20),
                ),
              ],
            ),
            if (chainBusy) const LinearProgressIndicator(),
            Text(bound ? l.chainBoundHint(userName) : l.chainAnonymousHint,
                style: muted),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (bound) ...[
                  if (rule != null) Text('${rule.name} · ${rule.broker}'),
                  TextButton(
                    onPressed: chainBusy ? null : () => unawaited(signOut()),
                    child: Text(l.signOutAction),
                  ),
                ] else ...[
                  TextButton(
                    onPressed:
                        chainBusy ? null : () => unawaited(bindAccount()),
                    child: Text(l.signInAction),
                  ),
                  TextButton(
                    onPressed: chainBusy
                        ? null
                        : () => unawaited(bindAccount(register: true)),
                    child: Text(l.registerAction),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            if (snapshot == null) ...[
              if (chainError.isEmpty) const LinearProgressIndicator(),
            ] else if (wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                      child: Column(children: [
                    wallet,
                    const SizedBox(height: 12),
                    brokerage,
                  ])),
                  const SizedBox(width: 16),
                  Expanded(child: trading),
                ],
              )
            else ...[
              wallet,
              const SizedBox(height: 12),
              brokerage,
              const SizedBox(height: 12),
              trading,
            ],
            if (snapshot != null) ...[
              const SizedBox(height: 12),
              activity,
            ],
          ],
        ),
      ),
    );
  }
}

/// Amount form used by every money step; pops an [AmountInput] or null.
class _AmountDialog extends StatefulWidget {
  const _AmountDialog(
      {required this.title, required this.hint, this.currencies});
  final String title;
  final String hint;
  final List<String>? currencies;

  @override
  State<_AmountDialog> createState() => _AmountDialogState();
}

class _AmountDialogState extends State<_AmountDialog> {
  final form = GlobalKey<FormState>();
  final amount = TextEditingController();
  late String currency = widget.currencies?.first ?? 'CNY';

  @override
  void initState() {
    super.initState();
    currency = widget.currencies?.first ?? 'CNY';
  }

  void submit() {
    if (!form.currentState!.validate()) return;
    Navigator.pop(context, AmountInput(currency, amount.text.trim()));
  }

  @override
  void dispose() {
    amount.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return AlertDialog(
      scrollable: true,
      title: Text(widget.title),
      content: SizedBox(
        width: 320,
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.currencies != null) ...[
                _SlidingSegments(
                  items: {for (final code in widget.currencies!) code: code},
                  selected: currency,
                  onChanged: (value) => setState(() => currency = value),
                ),
                const SizedBox(height: 12),
              ],
              TextFormField(
                controller: amount,
                autofocus: true,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => submit(),
                autovalidateMode: AutovalidateMode.onUserInteraction,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
                ],
                decoration: InputDecoration(
                  labelText: l.amountLabel,
                  hintText: widget.hint,
                ),
                validator: (value) =>
                    parseAmount(value ?? '') == null ? l.amountInvalid : null,
              ),
              const SizedBox(height: 10),
              // Lucian #035 animates the formatted amount and its currency together.
              // MIT (c) Seokwoooo · https://lucianlabs.dev/uxui-prompt/#035
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: amount,
                builder: (context, value, _) {
                  final cents = parseAmount(value.text);
                  final display =
                      cents == null ? '—' : moneyText(cents, currency);
                  final theme = Theme.of(context);
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      child: Wrap(
                        spacing: 12,
                        runSpacing: 4,
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(currency, style: theme.textTheme.labelMedium),
                          AnimatedSwitcher(
                            duration: MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 150),
                            transitionBuilder: (child, animation) =>
                                FadeTransition(
                              opacity: animation,
                              child: SlideTransition(
                                position: Tween(
                                        begin: const Offset(0, .18),
                                        end: Offset.zero)
                                    .animate(animation),
                                child: child,
                              ),
                            ),
                            child: Text(display,
                                key: ValueKey((currency, display)),
                                style: theme.textTheme.titleMedium
                                    ?.merge(_numbers)),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: Text(l.cancel)),
        FilledButton(onPressed: submit, child: Text(l.confirm)),
      ],
    );
  }
}

/// Sign in, or create an account plus its first brokerage account.
class _AuthDialog extends StatefulWidget {
  const _AuthDialog({required this.register});
  final bool register;

  @override
  State<_AuthDialog> createState() => _AuthDialogState();
}

class _AuthDialogState extends State<_AuthDialog> {
  final form = GlobalKey<FormState>();
  final username = TextEditingController();
  final password = TextEditingController();
  final broker = TextEditingController();
  final accountName = TextEditingController();

  void submit() {
    if (!form.currentState!.validate()) return;
    Navigator.pop(
        context,
        AuthInput(username.text.trim(), password.text, broker.text.trim(),
            accountName.text.trim()));
  }

  @override
  void dispose() {
    username.dispose();
    password.dispose();
    broker.dispose();
    accountName.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return AlertDialog(
      scrollable: true,
      title: Text(widget.register ? l.registerAction : l.signInAction),
      content: SizedBox(
        width: 340,
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                controller: username,
                autofocus: true,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: l.usernameLabel,
                ),
                validator: (value) {
                  final name = (value ?? '').trim();
                  if (name.isEmpty || name.length > 48) return l.usernameLabel;
                  return null;
                },
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: password,
                obscureText: true,
                autovalidateMode: AutovalidateMode.onUserInteraction,
                textInputAction: widget.register
                    ? TextInputAction.next
                    : TextInputAction.done,
                onFieldSubmitted: widget.register ? null : (_) => submit(),
                decoration: InputDecoration(
                  labelText: l.passwordLabel,
                  helperText: l.authHint,
                ),
                validator: (value) =>
                    value == null || value.length < 8 || value.length > 128
                        ? l.authHint
                        : null,
              ),
              if (widget.register) ...[
                const SizedBox(height: 10),
                TextFormField(
                  controller: broker,
                  decoration: InputDecoration(
                    labelText: l.brokerLabel,
                  ),
                  validator: (value) {
                    final name = (value ?? '').trim();
                    if (name.isEmpty || name.length > 64) return l.brokerLabel;
                    return null;
                  },
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: accountName,
                  decoration: InputDecoration(
                    labelText: l.accountNameLabel,
                  ),
                  validator: (value) => (value ?? '').trim().length > 32
                      ? l.accountNameLabel
                      : null,
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: Text(l.cancel)),
        FilledButton(onPressed: submit, child: Text(l.confirm)),
      ],
    );
  }
}

/// Order ticket: symbol, side, quantity and a price that defaults to the live quote.
class _OrderDialog extends StatefulWidget {
  const _OrderDialog({
    required this.symbols,
    required this.initialSymbol,
    required this.initialSide,
    required this.accountLabel,
    required this.quotes,
    required this.rule,
    required this.walletCash,
    required this.holdings,
  });
  final List<String> symbols;
  final String initialSymbol;
  final String initialSide;
  final String accountLabel;
  final Map<String, Map<String, dynamic>> quotes;
  final BrokerAccount? rule;
  final Map<String, int> walletCash;
  final Map<String, int> holdings;

  @override
  State<_OrderDialog> createState() => _OrderDialogState();
}

class _OrderDialogState extends State<_OrderDialog> {
  final form = GlobalKey<FormState>();
  late String symbol;
  late String side;
  final quantity = TextEditingController(text: '100');
  late final TextEditingController price;

  @override
  void initState() {
    super.initState();
    symbol = widget.initialSymbol;
    side = widget.initialSide;
    price = TextEditingController(text: quotePrice);
  }

  Map<String, dynamic>? get quote => widget.quotes[symbol];
  String get quotePrice =>
      quote?['price'] is num ? quote!['price'].toString() : '';
  String get currency => currencyOf(symbol);
  int get available => widget.walletCash[currency] ?? 0;
  int get held => widget.holdings[symbol] ?? 0;
  double get bps =>
      side == 'buy' ? (widget.rule?.buyBps ?? 0) : (widget.rule?.sellBps ?? 0);
  int get minimumFee => widget.rule?.minimum ?? 0;
  int? get gross {
    final unit = parseAmount(price.text);
    final qty = int.tryParse(quantity.text);
    if (unit == null || qty == null || qty < 1 || qty > 10000000) return null;
    return unit * qty;
  }

  /// Uses the same fee rule as the backend's simulated ledger.
  int feeFor(int cents) =>
      widget.rule == null ? 0 : commissionCents(cents, bps, minimumFee);

  String? shortage(int? amount) {
    final qty = int.tryParse(quantity.text);
    if (qty == null || qty < 1) return null;
    if (side == 'sell' && held < qty) return 'shortSell';
    if (side == 'buy' &&
        amount != null &&
        available < amount + feeFor(amount)) {
      return 'shortBuy';
    }
    return null;
  }

  void submit() {
    if (!form.currentState!.validate()) return;
    Navigator.pop(context,
        OrderTicket(symbol, side, int.parse(quantity.text), price.text.trim()));
  }

  @override
  void dispose() {
    quantity.dispose();
    price.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final type = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final muted = type.bodySmall?.copyWith(color: colors.onSurfaceVariant);
    final amount = gross;
    final problem = shortage(amount);
    final narrow = MediaQuery.sizeOf(context).width < 420 ||
        MediaQuery.textScalerOf(context).scale(14) > 20;
    // Lucian #434 keeps field feedback beside the value being edited.
    // MIT (c) Seokwoooo · https://lucianlabs.dev/uxui-prompt/#434
    final fields = [
      TextFormField(
        controller: quantity,
        keyboardType: TextInputType.number,
        onChanged: (_) => setState(() {}),
        autovalidateMode: AutovalidateMode.onUserInteraction,
        inputFormatters: [
          FilteringTextInputFormatter.allow(RegExp(r'[0-9]')),
        ],
        decoration: InputDecoration(labelText: l.quantityLabel),
        validator: (value) {
          final qty = int.tryParse(value ?? '');
          return qty == null || qty < 1 || qty > 10000000
              ? l.quantityInvalid
              : null;
        },
      ),
      TextFormField(
        controller: price,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        onChanged: (_) => setState(() {}),
        autovalidateMode: AutovalidateMode.onUserInteraction,
        inputFormatters: [
          FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
        ],
        decoration: InputDecoration(
          labelText: l.priceLabel,
          suffixIcon: price.text.isNotEmpty && parseAmount(price.text) != null
              ? Icon(Icons.check_circle_outline,
                  color: colors.primary, size: 18)
              : null,
        ),
        validator: (value) =>
            parseAmount(value ?? '') == null ? l.amountInvalid : null,
      ),
    ];
    return AlertDialog(
      scrollable: true,
      title: Text(l.orderTitle),
      content: SizedBox(
        width: 400,
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('${widget.accountLabel} · $currency',
                  style: type.titleSmall),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: symbol,
                isExpanded: true,
                decoration: InputDecoration(labelText: l.stockColumn),
                onChanged: (value) {
                  if (value == null || value == symbol) return;
                  setState(() {
                    symbol = value;
                    price.text = quotePrice;
                  });
                },
                items: [
                  for (final code in widget.symbols)
                    DropdownMenuItem(
                        value: code, child: Text(shortLabel(code))),
                ],
              ),
              const SizedBox(height: 10),
              _SlidingSegments(
                items: {'buy': l.buySide, 'sell': l.sellSide},
                selected: side,
                onChanged: (value) => setState(() => side = value),
              ),
              const SizedBox(height: 12),
              if (narrow) ...[
                fields.first,
                const SizedBox(height: 10),
                fields.last,
              ] else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: fields.first),
                    const SizedBox(width: 10),
                    Expanded(child: fields.last),
                  ],
                ),
              const SizedBox(height: 6),
              Text(
                quotePrice.isEmpty
                    ? l.manualOrderPrice
                    : '${l.quoteReference} $quotePrice · ${quote?['source'] ?? l.unknownSource}'
                        ' · ${quote?['as_of'] ?? l.unknownTime}'
                        '${quote?['stale'] == true ? ' · ${l.cached}' : ''}',
                style: muted,
              ),
              const SizedBox(height: 12),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: colors.outlineVariant),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l.orderEstimate, style: type.titleSmall),
                      const SizedBox(height: 6),
                      Text(
                        '${l.orderNotional} ${amount == null ? '—' : moneyText(amount, currency)} · '
                        '${l.feeLabel} ${amount == null ? '—' : moneyText(feeFor(amount), currency)}',
                        style: _numbers,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        side == 'buy'
                            ? '${l.availableLabel} ${moneyText(available, currency)}'
                            : l.availableShares(held),
                        style: muted,
                      ),
                    ],
                  ),
                ),
              ),
              if (problem != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                        problem == 'shortSell' ? l.shortSell : l.shortBuy,
                        style: TextStyle(color: colors.error)),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: Text(l.cancel)),
        FilledButton(
          onPressed: problem == null ? submit : null,
          child: Text(l.placeOrder),
        ),
      ],
    );
  }
}

String currencyOf(String symbol) {
  if (symbol.endsWith('.HK')) return 'HKD';
  if (RegExp(r'^(sh|sz|bj)').hasMatch(symbol)) return 'CNY';
  return 'USD';
}

/// Compact display for a symbol; the backend normalises codes itself.
String shortLabel(String symbol) =>
    RegExp(r'^(sh|sz|bj)[0-9]{6}$').hasMatch(symbol)
        ? '${symbol.substring(2)}.${symbol.substring(0, 2).toUpperCase()}'
        : symbol;
