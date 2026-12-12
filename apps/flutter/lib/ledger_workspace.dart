part of 'main.dart';

extension _StatementLedger on _Desk {
  LedgerApi get statementLedgerApi => LedgerApi(chainApi());

  String get ledgerAccount => ledgerAccountId ?? '';

  void saveLedgerDrafts() {
    if (ledgerAccount.isEmpty) return;
    ledgerImportDrafts[ledgerAccount] = ledgerImportController.text;
    ledgerFeeDrafts[ledgerAccount] = ledgerFeeController.text;
  }

  Future<void> loadLedger() async {
    if (ledgerBusy) return;
    updateState(() {
      ledgerBusy = true;
      ledgerError = '';
    });
    try {
      if (viewer.isEmpty) viewer = await loadViewer();
      session = session ?? await loadSession();
      final document = await chainApi().get('/api/identity/session');
      final user = document['user'] as Map<String, dynamic>?;
      final accounts = [
        for (final row in document['accounts'] as List? ?? const [])
          LedgerAccount.fromJson(row as Map<String, dynamic>),
      ];
      if (!mounted) return;
      if (user != null) {
        final id = user['id'] as String?;
        if (id != null && viewer != 'user:$id') {
          viewer = 'user:$id';
          unawaited(saveViewer(viewer));
        }
        userName = user['username'] as String? ?? userName;
      }
      updateState(() {
        ledgerAccounts = accounts;
        if (!accounts.any((account) => account.id == ledgerAccountId)) {
          ledgerAccountId = accounts.firstOrNull?.id;
          ledgerSnapshot = null;
          ledgerMerged = null;
          ledgerImportResult = null;
          ledgerNotice = '';
          ledgerImportController.text = ledgerImportDrafts[ledgerAccount] ?? '';
          ledgerFeeController.text = ledgerFeeDrafts[ledgerAccount] ?? '';
        }
        if (accounts.isEmpty) {
          ledgerAccountId = null;
          ledgerSnapshot = null;
          ledgerMerged = null;
        }
      });
      if (user != null && accounts.isNotEmpty) await readStatementLedger();
    } on ApiFailure catch (failure) {
      if (mounted) updateState(() => ledgerError = failure.message);
    } catch (_) {
      if (mounted) updateState(() => ledgerError = l.chainUnavailable);
    } finally {
      if (mounted) updateState(() => ledgerBusy = false);
    }
  }

  Future<void> readStatementLedger() async {
    final target = ledgerAccount;
    if (target.isEmpty) return;
    final mergedView = ledgerMergedView;
    if (mergedView) {
      final result = await statementLedgerApi.merged(target);
      if (!mounted || target != ledgerAccount || !ledgerMergedView) return;
      updateState(() => ledgerMerged = result);
    } else {
      final result = await statementLedgerApi.snapshot(target);
      if (!mounted || target != ledgerAccount || ledgerMergedView) return;
      updateState(() {
        ledgerSnapshot = result;
        final cents = result.transferFeeCents;
        if (cents != null && !ledgerFeeDrafts.containsKey(target)) {
          ledgerFeeController.text = '${cents ~/ 100}.${(cents % 100).toString().padLeft(2, '0')}';
        }
      });
    }
  }

  Future<void> refreshStatementLedger() async {
    if (ledgerBusy || ledgerAccount.isEmpty) return;
    updateState(() {
      ledgerBusy = true;
      ledgerError = '';
    });
    try {
      await readStatementLedger();
    } on ApiFailure catch (failure) {
      if (mounted) updateState(() => ledgerError = failure.message);
    } catch (_) {
      if (mounted) updateState(() => ledgerError = l.chainUnavailable);
    } finally {
      if (mounted) updateState(() => ledgerBusy = false);
    }
  }

  Future<void> selectLedgerAccount(String id) async {
    if (ledgerBusy || id == ledgerAccount) return;
    saveLedgerDrafts();
    updateState(() {
      ledgerAccountId = id;
      ledgerSnapshot = null;
      ledgerMerged = null;
      ledgerImportResult = null;
      ledgerImportNew = 0;
      ledgerNotice = '';
      ledgerError = '';
      ledgerRowsView = LedgerRowsView.fills;
      ledgerImportController.text = ledgerImportDrafts[id] ?? '';
      ledgerFeeController.text = ledgerFeeDrafts[id] ?? '';
    });
    await refreshStatementLedger();
  }

  Future<void> setLedgerMergedView(bool merged) async {
    if (ledgerMergedView == merged) return;
    updateState(() {
      ledgerMergedView = merged;
      ledgerRowsView = LedgerRowsView.fills;
      ledgerError = '';
    });
    if ((merged ? ledgerMerged : ledgerSnapshot) == null) {
      await refreshStatementLedger();
    }
  }

  Future<void> saveStatementFee() async {
    if (ledgerSavingFee || !ledgerFeeForm.currentState!.validate()) return;
    final target = ledgerAccount;
    final cents = parseLedgerFeeCents(ledgerFeeController.text)!;
    updateState(() {
      ledgerSavingFee = true;
      ledgerNotice = '';
      ledgerError = '';
    });
    try {
      final saved = await statementLedgerApi.setTransferFee(target, cents, schedule: ledgerScheduleDrafts[target]);
      if (!mounted || target != ledgerAccount) return;
      updateState(() {
        ledgerNotice =
            l.ledgerTransferFeeSaved(formatLedgerMoney(saved, 'CNY'));
        ledgerFeeDrafts[target] = ledgerFeeController.text;
      });
    } on ApiFailure catch (failure) {
      if (mounted) updateState(() => ledgerError = failure.message);
    } catch (_) {
      if (mounted) updateState(() => ledgerError = l.chainUnavailable);
    } finally {
      if (mounted) updateState(() => ledgerSavingFee = false);
    }
  }

  Future<void> submitStatementImport(List<Map<String, Object?>> records) async {
    if (ledgerImporting) return;
    final target = ledgerAccount;
    final before = {
      for (final fill in ledgerSnapshot?.fills ?? const <LedgerFill>[])
        fill.request,
      for (final cash in ledgerSnapshot?.cashFlows ?? const <LedgerCashFlow>[])
        cash.request,
    };
    updateState(() {
      ledgerImporting = true;
      ledgerError = '';
    });
    try {
      final result = await statementLedgerApi.importRecords(target, records);
      if (!mounted || target != ledgerAccount) return;
      final after = {
        for (final fill in result.snapshot.fills) fill.request,
        for (final cash in result.snapshot.cashFlows) cash.request,
      };
      final submitted = records.map((row) => row['request_id']).whereType<String>().toSet();
      final newRecords = after.difference(before).intersection(submitted).length;
      updateState(() {
        ledgerSnapshot = result.snapshot;
        ledgerMerged = null;
        ledgerImportResult = result;
        ledgerImportNew = newRecords;
      });
    } finally {
      if (mounted) updateState(() => ledgerImporting = false);
    }
  }

  Future<void> openStatementImport() async {
    if (ledgerAccount.isEmpty || ledgerImporting) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _StatementImportDialog(desk: this),
    );
  }

  Widget ledgerPage(bool wide) {
    final type = Theme.of(context).textTheme;
    final accounts = ledgerAccounts;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1240),
        child: ListView(
          key: const PageStorageKey('statement-ledger'),
          padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 20, wide ? 28 : 16, 24),
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 16,
              runSpacing: 8,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(l.ledgerTitle, style: type.headlineSmall),
                    ),
                    const SizedBox(height: 4),
                    Text(l.ledgerDescription,
                        style: TextStyle(color: colors.onSurfaceVariant)),
                  ],
                ),
                IconButton(
                  tooltip: l.ledgerRefresh,
                  onPressed: ledgerBusy || ledgerAccount.isEmpty
                      ? null
                      : () => unawaited(refreshStatementLedger()),
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (ledgerBusy) const LinearProgressIndicator(),
            if (ledgerError.isNotEmpty)
              Card(
                color: colors.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Semantics(
                        liveRegion: true,
                        child: Text(ledgerError,
                            style: TextStyle(color: colors.onErrorContainer)),
                      ),
                      TextButton(
                        onPressed: ledgerBusy
                            ? null
                            : () => unawaited(refreshStatementLedger()),
                        child: Text(l.retry),
                      ),
                    ],
                  ),
                ),
              ),
            if (accounts.isEmpty && !ledgerBusy)
              _MoneySection(
                title: l.ledgerAccount,
                body: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l.ledgerSignInRequired),
                    const SizedBox(height: 12),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      FilledButton(
                        onPressed: () =>
                            unawaited(bindAccount().then((_) => loadLedger())),
                        child: Text(l.signInAction),
                      ),
                      OutlinedButton(
                        onPressed: () => unawaited(bindAccount(register: true)
                            .then((_) => loadLedger())),
                        child: Text(l.registerAction),
                      ),
                    ]),
                  ],
                ),
              )
            else if (accounts.isNotEmpty) ...[
              SizedBox(
                width: 420,
                child: DropdownButtonFormField<String>(
                  key: ValueKey(ledgerAccount),
                  initialValue: ledgerAccount,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: l.ledgerAccount),
                  onChanged: ledgerBusy
                      ? null
                      : (value) {
                          if (value != null)
                            unawaited(selectLedgerAccount(value));
                        },
                  items: [
                    for (final account in accounts)
                      DropdownMenuItem(
                        value: account.id,
                        child:
                            Text(account.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                ),
              ),
              if (accounts.firstWhere((account) => account.id == ledgerAccount).broker.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    accounts.firstWhere((account) => account.id == ledgerAccount).broker,
                    style: type.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                  ),
                ),
              const SizedBox(height: 12),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: SizedBox(
                  width: 380,
                  child: _SlidingSegments(
                    items: {
                      false: l.ledgerAccountView,
                      true: l.ledgerMergedView,
                    },
                    selected: ledgerMergedView,
                    onChanged: (value) => unawaited(setLedgerMergedView(value)),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              if (ledgerImportResult != null) statementImportFeedback(),
              if (ledgerNotice.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(ledgerNotice,
                        style: TextStyle(color: colors.primary)),
                  ),
                ),
              if (ledgerMergedView)
                statementMergedContent()
              else
                statementAccountContent(),
            ],
          ],
        ),
      ),
    );
  }

  Widget statementImportFeedback() {
    final result = ledgerImportResult!;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (result.imported > 0)
              Semantics(
                liveRegion: true,
                child: Text(
                  ledgerImportNew == 0
                      ? l.ledgerImportReplay
                      : l.ledgerImportSuccess(result.imported, ledgerImportNew),
                  style: TextStyle(
                      color: colors.primary, fontWeight: FontWeight.w600),
                ),
              ),
            if (result.conflicts.isNotEmpty) ...[
              Semantics(
                header: true,
                child: Text(l.ledgerImportConflicts,
                    style: TextStyle(
                        color: colors.error, fontWeight: FontWeight.w600)),
              ),
              const SizedBox(height: 6),
              for (final conflict in result.conflicts)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                      '${conflict.requestId ?? '—'} · ${conflict.reason}',
                      style: TextStyle(color: colors.error)),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget statementAccountContent() {
    final snapshot = ledgerSnapshot;
    if (snapshot == null) {
      return ledgerBusy
          ? const SizedBox.shrink()
          : _MoneySection(title: l.ledgerTitle, body: Text(l.ledgerEmpty));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (snapshot.totals.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(l.ledgerEmpty,
                style: TextStyle(color: colors.onSurfaceVariant)),
          )
        else ...[
          Semantics(
            header: true,
            child: Text(l.ledgerTotals,
                style: Theme.of(context).textTheme.titleMedium),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final total in snapshot.totals)
                SizedBox(
                  width: 300,
                  child: _MoneySection(
                    title: total.currency,
                    body: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(l.ledgerCashAfterActivity,
                            style: Theme.of(context).textTheme.bodySmall),
                        Text(formatLedgerMoney(total.cash, total.currency),
                            style: Theme.of(context)
                                .textTheme
                                .titleLarge
                                ?.merge(_numbers)),
                        const SizedBox(height: 8),
                        Text(l.realizedLabel,
                            style: Theme.of(context).textTheme.bodySmall),
                        Text(formatLedgerMoney(total.realized, total.currency),
                            style: _numbers),
                        const SizedBox(height: 8),
                        Text(l.ledgerFeesPaid,
                            style: Theme.of(context).textTheme.bodySmall),
                        Text(formatLedgerMoney(total.fees, total.currency),
                            style: _numbers),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        statementFeeEditor(),
        const SizedBox(height: 12),
        statementRows(
          fills: snapshot.fills,
          cashFlows: snapshot.cashFlows,
          positions: snapshot.positions,
        ),
      ],
    );
  }

  Widget statementFeeEditor() => _MoneySection(
        title: l.ledgerTransferFee,
        body: Form(
          key: ledgerFeeForm,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 280,
                    child: TextFormField(
                      key: const Key('ledger-fee-input'),
                      controller: ledgerFeeController,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))
                      ],
                      decoration: InputDecoration(
                        labelText: l.ledgerTransferFee,
                        hintText: l.ledgerTransferFeeHint,
                      ),
                      validator: (value) =>
                          parseLedgerFeeCents(value ?? '') == null
                              ? l.ledgerTransferFeeInvalid
                              : null,
                      onChanged: (_) {
                        ledgerFeeDrafts[ledgerAccount] =
                            ledgerFeeController.text;
                        if (ledgerNotice.isNotEmpty)
                          updateState(() => ledgerNotice = '');
                      },
                    ),
                  ),
                  FilledButton(
                    onPressed: ledgerSavingFee || ledgerAccount.isEmpty
                        ? null
                        : () => unawaited(saveStatementFee()),
                    child: Text(l.ledgerSaveTransferFee),
                  ),
                  OutlinedButton.icon(
                    onPressed: ledgerImporting ? null : openStatementImport,
                    icon: const Icon(Icons.upload_file_outlined, size: 18),
                    label: Text(l.ledgerImport),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(l.ledgerCnyBuySchedule),
                value: ledgerScheduleDrafts[ledgerAccount] ?? ledgerSnapshot?.cnyBuySchedule ?? false,
                onChanged: ledgerSavingFee ? null : (value) => updateState(() {
                  ledgerScheduleDrafts[ledgerAccount] = value ?? false;
                  ledgerNotice = '';
                }),
              ),
              Text(l.ledgerTransferFeeHelp,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: colors.onSurfaceVariant)),
            ],
          ),
        ),
      );

  Widget statementMergedContent() {
    final merged = ledgerMerged;
    if (merged == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l.ledgerMergedDescription,
            style: TextStyle(color: colors.onSurfaceVariant)),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            statementMetric(l.ledgerTotalCash,
                formatLedgerMoney(merged.totalCash, merged.currency)),
            statementMetric(l.ledgerRealizedPnl,
                formatLedgerMoney(merged.realizedPnl, merged.currency)),
            statementMetric(l.ledgerFeeTotal,
                formatLedgerMoney(merged.feeTotal, merged.currency)),
            statementMetric(
                l.ledgerEffectiveBuy, '${merged.effectiveBuyBps} bps'),
            statementMetric(
                l.ledgerEffectiveSell, '${merged.effectiveSellBps} bps'),
            statementMetric(l.ledgerRoundTrip, '${merged.roundTripBps} bps'),
          ],
        ),
        const SizedBox(height: 12),
        statementRows(fills: merged.fills, cashFlows: merged.cashFlows),
      ],
    );
  }

  Widget statementMetric(String label, String value) => SizedBox(
        width: 184,
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: TextStyle(color: colors.onSurfaceVariant)),
                const SizedBox(height: 6),
                Text(value,
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.merge(_numbers)),
              ],
            ),
          ),
        ),
      );

  Widget statementRows({
    required List<LedgerFill> fills,
    required List<LedgerCashFlow> cashFlows,
    List<LedgerPosition> positions = const [],
  }) {
    final merged = ledgerMergedView;
    final rows = switch (ledgerRowsView) {
      LedgerRowsView.fills => statementFillRows(fills, merged),
      LedgerRowsView.cashFlows => statementCashRows(cashFlows, merged),
      LedgerRowsView.positions => statementPositionRows(positions),
    };
    return _MoneySection(
      title: switch (ledgerRowsView) {
        LedgerRowsView.fills => l.fillsTitle,
        LedgerRowsView.cashFlows => l.ledgerCashFlows,
        LedgerRowsView.positions => l.positionsTitle,
      },
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: SizedBox(
              width: merged ? 300 : 440,
              child: _SlidingSegments(
                items: {
                  LedgerRowsView.fills: l.fillsTitle,
                  LedgerRowsView.cashFlows: l.ledgerCashFlows,
                  if (!merged) LedgerRowsView.positions: l.positionsTitle,
                },
                selected: ledgerRowsView,
                onChanged: (value) => updateState(() => ledgerRowsView = value),
              ),
            ),
          ),
          const SizedBox(height: 12),
          rows,
        ],
      ),
    );
  }

  Widget statementFillRows(List<LedgerFill> rows, bool merged) {
    if (rows.isEmpty)
      return Text(l.ledgerNoFills,
          style: TextStyle(color: colors.onSurfaceVariant));
    String side(LedgerFill row) => row.side == 'buy' ? l.buySide : l.sellSide;
    return _ledgerTable<LedgerFill>(
      merged ? _LedgerTableId.mergedFills : _LedgerTableId.statementFills,
      rows,
      [
        _LedgerColumn(
            _SortField(l.stockColumn, (row) => shortLabel(row.symbol)),
            (row) => shortLabel(row.symbol)),
        _LedgerColumn(
            _SortField(
                l.localTimeColumn, (row) => DateTime.tryParse(row.filledAt),
                descending: true),
            (row) => _ledgerTime(DateTime.tryParse(row.filledAt))),
        _LedgerColumn(_SortField(l.orderSideColumn, side), side),
        _LedgerColumn(
            _SortField(l.quantityLabel, (row) => row.quantity,
                descending: true),
            (row) => '${row.quantity}',
            numeric: true),
        _LedgerColumn(
            _SortField(l.priceLabel, (row) => row.price), (row) => row.price,
            numeric: true),
        _LedgerColumn(
            _SortField(l.ledgerAmount, (row) => row.amount, descending: true),
            (row) => formatLedgerMoney(row.amount, row.currency),
            numeric: true),
        _LedgerColumn(
            _SortField(l.ledgerCommission, (row) => row.commission,
                descending: true),
            (row) => formatLedgerMoney(row.commission, row.currency),
            numeric: true),
        _LedgerColumn(
            _SortField(l.ledgerStamp, (row) => row.stamp, descending: true),
            (row) => formatLedgerMoney(row.stamp, row.currency),
            numeric: true),
        _LedgerColumn(
            _SortField(l.ledgerTransfer, (row) => row.transfer,
                descending: true),
            (row) => formatLedgerMoney(row.transfer, row.currency),
            numeric: true),
        _LedgerColumn(
            _SortField(l.ledgerMinTopup, (row) => row.minTopup,
                descending: true),
            (row) => formatLedgerMoney(row.minTopup, row.currency),
            numeric: true),
        _LedgerColumn(
            _SortField(l.feeLabel, (row) => row.fee, descending: true),
            (row) => formatLedgerMoney(row.fee, row.currency),
            numeric: true),
        _LedgerColumn(
            _SortField(l.realizedLabel, (row) => row.realized,
                descending: true),
            (row) => row.realized == null
                ? '—'
                : formatLedgerMoney(row.realized!, row.currency),
            numeric: true),
      ],
    );
  }

  String statementCashKind(String kind) => switch (kind) {
        'deposit' => l.ledgerDeposit,
        'withdraw' => l.ledgerWithdraw,
        'dividend' => l.ledgerDividend,
        'dividend_tax' => l.ledgerDividendTax,
        'interest' => l.ledgerInterest,
        _ => kind,
      };

  Widget statementCashRows(List<LedgerCashFlow> rows, bool merged) {
    if (rows.isEmpty) {
      return Text(l.ledgerNoCashFlows,
          style: TextStyle(color: colors.onSurfaceVariant));
    }
    return _ledgerTable<LedgerCashFlow>(
      merged ? _LedgerTableId.mergedCash : _LedgerTableId.statementCash,
      rows,
      [
        _LedgerColumn(
            _SortField(
                l.transferTypeColumn, (row) => statementCashKind(row.kind)),
            (row) => statementCashKind(row.kind)),
        _LedgerColumn(
            _SortField(
                l.localTimeColumn, (row) => DateTime.tryParse(row.createdAt),
                descending: true),
            (row) => _ledgerTime(DateTime.tryParse(row.createdAt))),
        _LedgerColumn(_SortField(l.currencyLabel, (row) => row.currency),
            (row) => row.currency),
        _LedgerColumn(
            _SortField(l.cashChangeColumn, (row) => row.delta,
                descending: true),
            (row) =>
                '${row.delta > 0 ? '+' : ''}${formatLedgerMoney(row.delta, row.currency)}',
            numeric: true),
        _LedgerColumn(
            _SortField(l.balanceColumn, (row) => row.balance, descending: true),
            (row) => formatLedgerMoney(row.balance, row.currency),
            numeric: true),
        _LedgerColumn(_SortField(l.ledgerSource, (row) => row.source),
            (row) => row.source),
        _LedgerColumn(_SortField(l.ledgerRequestId, (row) => row.request),
            (row) => row.request),
      ],
    );
  }

  Widget statementPositionRows(List<LedgerPosition> rows) {
    if (rows.isEmpty)
      return Text(l.noPositions,
          style: TextStyle(color: colors.onSurfaceVariant));
    return _ledgerTable<LedgerPosition>(
        _LedgerTableId.statementPositions, rows, [
      _LedgerColumn(_SortField(l.stockColumn, (row) => shortLabel(row.symbol)),
          (row) => shortLabel(row.symbol)),
      _LedgerColumn(_SortField(l.currencyLabel, (row) => row.currency),
          (row) => row.currency),
      _LedgerColumn(
          _SortField(l.quantityLabel, (row) => row.quantity, descending: true),
          (row) => '${row.quantity}',
          numeric: true),
      _LedgerColumn(
          _SortField(l.ledgerBasis, (row) => row.basis, descending: true),
          (row) => formatLedgerMoney(row.basis, row.currency),
          numeric: true),
    ]);
  }
}

class _StatementImportDialog extends StatefulWidget {
  const _StatementImportDialog({required this.desk});

  final _Desk desk;

  @override
  State<_StatementImportDialog> createState() => _StatementImportDialogState();
}

class _StatementImportDialogState extends State<_StatementImportDialog> {
  bool busy = false;
  String error = '';

  Future<void> submit() async {
    if (busy) return;
    final desk = widget.desk;
    final l = AppLocalizations.of(context)!;
    final List<Map<String, Object?>> records;
    try {
      records = parseLedgerImport(
          desk.ledgerImportController.text, desk.ledgerImportFormat);
    } on FormatException catch (failure) {
      setState(() => error = failure.message.contains('decimal string')
          ? l.ledgerImportInvalidDecimals
          : l.ledgerImportInvalid);
      return;
    }
    setState(() {
      busy = true;
      error = '';
    });
    try {
      await desk.submitStatementImport(records);
      if (mounted) Navigator.pop(context);
    } on ApiFailure catch (failure) {
      if (mounted) setState(() => error = failure.message);
    } catch (_) {
      if (mounted) setState(() => error = l.ledgerImportFailed);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final desk = widget.desk;
    final l = AppLocalizations.of(context)!;
    return AlertDialog(
      scrollable: true,
      title: Text(l.ledgerImportTitle),
      content: SizedBox(
        width: 680,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l.ledgerImportHint),
            const SizedBox(height: 12),
            _SlidingSegments(
              items: const {'csv': 'CSV', 'json': 'JSON'},
              selected: desk.ledgerImportFormat.name,
              onChanged: busy
                  ? (_) {}
                  : (value) => desk.updateState(() => desk.ledgerImportFormat =
                      value == 'json'
                          ? LedgerImportFormat.json
                          : LedgerImportFormat.csv),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('ledger-import-input'),
              controller: desk.ledgerImportController,
              enabled: !busy,
              minLines: 10,
              maxLines: 16,
              keyboardType: TextInputType.multiline,
              decoration: InputDecoration(
                labelText: desk.ledgerImportFormat == LedgerImportFormat.json
                    ? l.ledgerImportRecords
                    : l.ledgerImportRecordsCsv,
                alignLabelWithHint: true,
              ),
              onChanged: (_) => desk.ledgerImportDrafts[desk.ledgerAccount] =
                  desk.ledgerImportController.text,
            ),
            if (error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Semantics(
                  liveRegion: true,
                  child: Text(error,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: Text(l.close),
        ),
        FilledButton(
          key: const Key('ledger-import-submit'),
          onPressed: busy ? null : submit,
          child: busy
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : Text(l.ledgerImportAction),
        ),
      ],
    );
  }
}
