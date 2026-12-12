import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'accounts.dart';
import 'ledger.dart' show formatLedgerMoney;
import 'l10n/app_localizations.dart';

String _numberText(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! num) throw FormatException('$key must be a number');
  return value.toString();
}

int _integer(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! int) throw FormatException('$key must be an integer');
  return value;
}

List<Map<String, dynamic>> _rows(Map<String, dynamic> json, String key) =>
    (json[key] as List? ?? const [])
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();

class EodAuditAccount {
  const EodAuditAccount({required this.id, required this.name, required this.broker});

  factory EodAuditAccount.fromJson(Map<String, dynamic> json) => EodAuditAccount(
        id: json['id'] as String,
        name: json['name'] as String,
        broker: json['broker'] as String,
      );

  final String id;
  final String name;
  final String broker;
  String get label => '$name · $broker';
}

class EodTierWeight {
  const EodTierWeight({
    required this.currency,
    required this.tier,
    required this.percent,
    required this.band,
    required this.withinBand,
  });

  factory EodTierWeight.fromJson(Map<String, dynamic> json) => EodTierWeight(
        currency: json['currency'] as String,
        tier: json['tier'] as String,
        percent: _numberText(json, 'pct'),
        band: json['band'] as String,
        withinBand: json['within_band'] as bool,
      );

  final String currency;
  final String tier;
  final String percent;
  final String band;
  final bool withinBand;
}

class EodNameCap {
  const EodNameCap({
    required this.symbol,
    required this.weightPercent,
    required this.capPercent,
    required this.exceeded,
  });

  factory EodNameCap.fromJson(Map<String, dynamic> json) => EodNameCap(
        symbol: json['symbol'] as String,
        weightPercent: _numberText(json, 'weight_pct'),
        capPercent: _numberText(json, 'cap_pct'),
        exceeded: json['exceeded'] as bool,
      );

  final String symbol;
  final String weightPercent;
  final String capPercent;
  final bool exceeded;
}

class EodCountCheck {
  const EodCountCheck({
    required this.currency,
    required this.tier,
    required this.count,
    required this.bounds,
    required this.ok,
  });

  factory EodCountCheck.fromJson(Map<String, dynamic> json) => EodCountCheck(
        currency: json['currency'] as String,
        tier: json['tier'] as String,
        count: _integer(json, 'count'),
        bounds: json['bounds'] as String,
        ok: json['ok'] as bool,
      );

  final String currency;
  final String tier;
  final int count;
  final String bounds;
  final bool ok;
}

class EodSmallPosition {
  const EodSmallPosition({
    required this.symbol,
    required this.valueCents,
    required this.thresholdCents,
    required this.underThreshold,
  });

  factory EodSmallPosition.fromJson(Map<String, dynamic> json) => EodSmallPosition(
        symbol: json['symbol'] as String,
        valueCents: _integer(json, 'value_cents'),
        thresholdCents: _integer(json, 'threshold_cents'),
        underThreshold: json['under_threshold'] as bool,
      );

  final String symbol;
  final int valueCents;
  final int thresholdCents;
  final bool underThreshold;
}

class EodReturnTrigger {
  const EodReturnTrigger({
    required this.symbol,
    required this.returnPercent,
    required this.triggered,
    this.rule,
    this.thresholdPercent,
    this.warnAgainstAdd = false,
  });

  factory EodReturnTrigger.fromJson(
    Map<String, dynamic> json, {
    String thresholdKey = 'threshold_pct',
  }) =>
      EodReturnTrigger(
        symbol: json['symbol'] as String,
        returnPercent: _numberText(json, 'return_pct'),
        triggered: json['triggered'] == true || json['warn_against_add'] == true,
        rule: json['rule'] as String?,
        thresholdPercent: json[thresholdKey] == null
            ? null
            : _numberText(json, thresholdKey),
        warnAgainstAdd: json['warn_against_add'] == true,
      );

  final String symbol;
  final String returnPercent;
  final bool triggered;
  final String? rule;
  final String? thresholdPercent;
  final bool warnAgainstAdd;
}

class EodTurnover {
  const EodTurnover({
    required this.percent,
    required this.capPercent,
    required this.exceeded,
    required this.numeratorCents,
    required this.denominatorCents,
  });

  factory EodTurnover.fromJson(Map<String, dynamic> json) => EodTurnover(
        percent: _numberText(json, 'turnover_pct'),
        capPercent: _numberText(json, 'cap_pct'),
        exceeded: json['exceeded'] as bool,
        numeratorCents: _integer(json, 'numerator_cents'),
        denominatorCents: _integer(json, 'denominator_cents'),
      );

  final String percent;
  final String capPercent;
  final bool exceeded;
  final int numeratorCents;
  final int denominatorCents;
}

class EodAuditResult {
  const EodAuditResult({
    required this.generatedAt,
    required this.accountId,
    required this.tiers,
    required this.nameCaps,
    required this.countChecks,
    required this.smallPositions,
    required this.stopLosses,
    required this.profitTriggers,
    required this.addWarnings,
    required this.turnover,
    required this.turnovers,
    required this.missingQuotes,
    required this.missingHistory,
    required this.nonpositiveEquity,
    required this.tradingDay,
  });

  factory EodAuditResult.fromJson(Map<String, dynamic> json) => EodAuditResult(
        generatedAt: json['generated_at'] as String,
        accountId: json['account_id'] as String,
        tiers: _rows(json, 'tier_allocation').map(EodTierWeight.fromJson).toList(),
        nameCaps:
            _rows(json, 'per_name_caps_exceeded').map(EodNameCap.fromJson).toList(),
        countChecks:
            _rows(json, 'count_checks').map(EodCountCheck.fromJson).toList(),
        smallPositions:
            _rows(json, 'small_positions').map(EodSmallPosition.fromJson).toList(),
        stopLosses: [
          ..._rows(json, 'stock_stop_losses_triggered')
              .map(EodReturnTrigger.fromJson),
          ..._rows(json, 'etf_drawdowns_triggered').map(EodReturnTrigger.fromJson),
        ],
        profitTriggers: _rows(json, 'partial_profit_triggers')
            .map(EodReturnTrigger.fromJson)
            .toList(),
        addWarnings: _rows(json, 'losing_position_add_warnings')
            .map((row) => EodReturnTrigger.fromJson(row, thresholdKey: 'threshold'))
            .toList(),
        missingQuotes: (json['missing_quotes'] as List?)?.cast<String>(),
        missingHistory: (json['missing_drawdown_history'] as List? ?? const []).cast<String>(),
        nonpositiveEquity: (json['nonpositive_equity'] as List? ?? const []).cast<String>(),
        tradingDay: json['trading_day'] as String?,
        turnovers: {
          for (final entry in (json['turnover_by_currency'] as Map? ?? const {}).entries)
            entry.key as String: EodTurnover.fromJson(entry.value as Map<String, dynamic>),
        },
        turnover: EodTurnover.fromJson(
            json['monthly_turnover'] as Map<String, dynamic>),
      );

  final String generatedAt;
  final String accountId;
  final List<EodTierWeight> tiers;
  final List<EodNameCap> nameCaps;
  final List<EodCountCheck> countChecks;
  final List<EodSmallPosition> smallPositions;
  final List<EodReturnTrigger> stopLosses;
  final List<EodReturnTrigger> profitTriggers;
  final List<EodReturnTrigger> addWarnings;
  final EodTurnover turnover;
  final Map<String, EodTurnover> turnovers;
  final List<String>? missingQuotes;
  final List<String> missingHistory;
  final List<String> nonpositiveEquity;
  final String? tradingDay;
  bool get dataGap => missingQuotes?.isEmpty != true || missingHistory.isNotEmpty || nonpositiveEquity.isNotEmpty;

  bool get hasMarketDataCompleteness => missingQuotes != null;
}

class EodAuditRepository {
  const EodAuditRepository(this.api);

  final ChainApi api;

  Future<List<EodAuditAccount>> accounts() async {
    final document = await api.get('/api/identity/session');
    return (document['accounts'] as List? ?? const [])
        .map((row) => EodAuditAccount.fromJson(row as Map<String, dynamic>))
        .toList();
  }

  Future<List<EodAuditResult>> history(String accountId) async {
    final document = await api.get('/api/eod-audit/$accountId/audit/history');
    return (document['history'] as List? ?? const [])
        .map((row) => EodAuditResult.fromJson(row as Map<String, dynamic>))
        .toList();
  }

  Future<EodAuditResult> run(String accountId) async {
    final document = await api.post('/api/eod-audit/$accountId/audit', const {});
    return EodAuditResult.fromJson(document);
  }
}

class EodAuditWorkspace extends StatefulWidget {
  const EodAuditWorkspace({super.key, required this.repository, this.onSignIn});

  final EodAuditRepository repository;
  final VoidCallback? onSignIn;

  @override
  State<EodAuditWorkspace> createState() => _EodAuditWorkspaceState();
}

class _EodAuditWorkspaceState extends State<EodAuditWorkspace> {
  List<EodAuditAccount> accounts = const [];
  List<EodAuditResult> history = const [];
  EodAuditResult? current;
  String? selectedAccountId;
  String? accountError;
  String? historyError;
  String? runError;
  bool loadingAccounts = true;
  bool loadingHistory = false;
  bool running = false;
  int accountRequest = 0;
  int historyRequest = 0;

  AppLocalizations get l => AppLocalizations.of(context)!;

  @override
  void initState() {
    super.initState();
    unawaited(loadAccounts());
  }

  String errorText(Object error) =>
      error is ApiFailure ? error.message : l.chainUnavailable;

  Future<void> loadAccounts() async {
    final request = ++accountRequest;
    setState(() {
      loadingAccounts = true;
      accountError = null;
    });
    try {
      final loaded = await widget.repository.accounts();
      if (!mounted || request != accountRequest) return;
      final selected = loaded.any((account) => account.id == selectedAccountId)
          ? selectedAccountId
          : loaded.firstOrNull?.id;
      setState(() {
        accounts = loaded;
        selectedAccountId = selected;
        current = null;
        history = const [];
        loadingAccounts = false;
      });
      if (selected != null) await loadHistory();
    } catch (error) {
      if (!mounted || request != accountRequest) return;
      setState(() {
        accountError = errorText(error);
        loadingAccounts = false;
      });
    }
  }

  Future<void> loadHistory() async {
    final accountId = selectedAccountId;
    if (accountId == null) return;
    final request = ++historyRequest;
    setState(() {
      loadingHistory = true;
      historyError = null;
    });
    try {
      final loaded = await widget.repository.history(accountId);
      if (!mounted || request != historyRequest || accountId != selectedAccountId) {
        return;
      }
      setState(() => history = loaded);
    } catch (error) {
      if (!mounted || request != historyRequest || accountId != selectedAccountId) {
        return;
      }
      setState(() => historyError = errorText(error));
    } finally {
      if (mounted && request == historyRequest) {
        setState(() => loadingHistory = false);
      }
    }
  }

  Future<void> runAudit() async {
    final accountId = selectedAccountId;
    if (running || accountId == null) return;
    setState(() {
      running = true;
      runError = null;
    });
    try {
      final result = await widget.repository.run(accountId);
      if (!mounted || accountId != selectedAccountId) return;
      setState(() => current = result);
      await loadHistory();
    } catch (error) {
      if (!mounted || accountId != selectedAccountId) return;
      setState(() => runError = errorText(error));
    } finally {
      if (mounted) setState(() => running = false);
    }
  }

  void selectAccount(String? accountId) {
    if (running || accountId == null || accountId == selectedAccountId) return;
    historyRequest++;
    setState(() {
      selectedAccountId = accountId;
      current = null;
      history = const [];
      runError = null;
      historyError = null;
    });
    unawaited(loadHistory());
  }

  String tierLabel(String tier) => switch (tier) {
        'core_etf' => l.eodCoreEtf,
        'satellite_core_equity' => l.eodSatelliteEquity,
        'cash_mmf' => l.eodCashMmf,
        'total' => l.eodTotalPositions,
        _ => tier,
      };

  String signedPercent(String value) =>
      value.startsWith('-') || value.startsWith('+') ? '$value%' : '+$value%';

  String centsText(int cents) {
    final absolute = cents.abs();
    final whole = groupThousands((absolute ~/ 100).toString());
    final fraction = (absolute % 100).toString().padLeft(2, '0');
    return '${cents < 0 ? '-' : ''}¥$whole.$fraction';
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1280),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 32),
          children: [
            Semantics(
              header: true,
              child: Text(l.eodAuditTitle, style: type.headlineSmall),
            ),
            const SizedBox(height: 4),
            Text(l.eodAuditDescription, style: muted),
            const SizedBox(height: 16),
            controls(),
            if (accountError != null) errorBanner(accountError!, loadAccounts),
            if (runError != null) errorBanner(runError!, runAudit),
            const SizedBox(height: 12),
            if (current?.dataGap ?? true) marketDataNotice(),
            const SizedBox(height: 16),
            LayoutBuilder(builder: (context, box) {
              final result = current == null ? emptyResult() : resultPanel(current!);
              final historyPanel = buildHistory();
              if (box.maxWidth >= 900) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 3, child: result),
                    const SizedBox(width: 16),
                    Expanded(flex: 2, child: historyPanel),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [result, const SizedBox(height: 16), historyPanel],
              );
            }),
          ],
        ),
      ),
    );
  }

  Widget controls() {
    final hasAccount = selectedAccountId != null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (loadingAccounts)
              const Center(child: CircularProgressIndicator())
            else if (accounts.isEmpty)
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(l.eodSignInRequired),
                  if (widget.onSignIn != null)
                    TextButton(onPressed: widget.onSignIn, child: Text(l.signInAction)),
                ],
              )
            else
              InputDecorator(
                decoration: InputDecoration(labelText: l.eodAccountLabel),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: selectedAccountId,
                    isExpanded: true,
                    onChanged: running ? null : selectAccount,
                    items: [
                      for (final account in accounts)
                        DropdownMenuItem(value: account.id, child: Text(account.label)),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: hasAccount && !running ? runAudit : null,
                  icon: running
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.fact_check_outlined, size: 18),
                  label: Text(running ? l.eodRunningAudit : l.eodRunAudit),
                ),
                OutlinedButton.icon(
                  onPressed: hasAccount && !loadingHistory && !running
                      ? loadHistory
                      : null,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: Text(l.eodRefreshHistory),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget errorBanner(String message, Future<void> Function() retry) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Material(
          color: Theme.of(context).colorScheme.errorContainer,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(message),
                  ),
                ),
                IconButton(
                  tooltip: l.retry,
                  onPressed: running ? null : () => unawaited(retry()),
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
          ),
        ),
      );

  Widget marketDataNotice() {
    final report = current;
    final details = [
      if (report?.missingQuotes == null) l.eodMarketUnknownBody,
      if (report?.missingQuotes?.isNotEmpty == true) '${l.eodMissingPrices} · ${report!.missingQuotes!.join(", ")}',
      if (report?.missingHistory.isNotEmpty == true) '${l.eodMissingHistory} · ${report!.missingHistory.join(", ")}',
      if (report?.nonpositiveEquity.isNotEmpty == true) '${l.eodNoEquity} · ${report!.nonpositiveEquity.join(", ")}',
    ].join('\n');
    final dark = Theme.of(context).brightness == Brightness.dark;
    final foreground = dark ? const Color(0xffffd59a) : const Color(0xff9d5312);
    return Semantics(
      container: true,
      label: details,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: dark ? const Color(0xff3c3024) : const Color(0xfffff6e8),
          border: Border.all(color: dark ? const Color(0xff9d7650) : const Color(0xffe9c795)),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.warning_amber_outlined, color: foreground),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(report == null ? l.eodMarketUnknown : l.eodIncomplete,
                      style: TextStyle(color: foreground, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text(details, style: TextStyle(color: foreground)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget emptyResult() => Card(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            l.eodNoResult,
            textAlign: TextAlign.center,
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ),
      );

  Widget resultPanel(EodAuditResult result) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(l.eodCurrentResult, style: Theme.of(context).textTheme.titleLarge),
                  if (result.dataGap) statusChip(l.eodDataGap, Icons.warning_amber_outlined, warning: true),
                ],
              ),
              const SizedBox(height: 4),
              Text(l.eodResultSummary(result.generatedAt, result.accountId)),
              const SizedBox(height: 8),
              if (result.tradingDay != null) Text('${l.eodSession} · ${result.tradingDay}'),
              sectionTitle(l.eodTierWeights),
              tierWeights(result.tiers),
              sectionTitle(l.eodRuleBreaches),
              ruleBreaches(result),
              sectionTitle(l.eodProfitTriggers),
              profitTriggers(result.profitTriggers),
              sectionTitle(l.eodStopLossTriggers),
              stopLosses(result.stopLosses),
              sectionTitle(l.eodMonthlyTurnover),
              if (result.turnovers.isEmpty)
                turnover(result.turnover, 'CNY')
              else
                for (final entry in result.turnovers.entries)
                  turnover(entry.value, entry.key),
            ],
          ),
        ),
      );

  Widget sectionTitle(String title) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 8),
        child: Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.titleMedium),
        ),
      );

  Widget statusChip(String label, IconData icon, {bool warning = false}) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final background = warning
        ? (dark ? const Color(0xff3c3024) : const Color(0xfffff0d9))
        : colors.errorContainer;
    final foreground = warning
        ? (dark ? const Color(0xffffd59a) : const Color(0xff9d5312))
        : colors.onErrorContainer;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(4)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: foreground),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(color: foreground, fontSize: 12)),
        ],
      ),
    );
  }

  Widget tierWeights(List<EodTierWeight> tiers) => LayoutBuilder(builder: (context, box) {
        if (box.maxWidth < 560) {
          return Column(
            children: [
              for (final tier in tiers)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${tierLabel(tier.tier)} · ${tier.currency}'),
                        const SizedBox(height: 4),
                        Text('${tier.percent}% · ${l.eodBand} ${tier.band}'),
                        Text(tier.withinBand ? l.eodWithinBand : l.eodOutsideBand),
                      ],
                    ),
                  ),
                ),
            ],
          );
        }
        final style = Theme.of(context).textTheme.bodySmall;
        return Table(
          border: TableBorder(
            horizontalInside: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
          ),
          columnWidths: const {
            0: FlexColumnWidth(3),
            1: FlexColumnWidth(1.4),
            2: FlexColumnWidth(1.5),
            3: FlexColumnWidth(1.8),
          },
          children: [
            TableRow(children: [
              for (final label in [l.eodTier, l.eodWeight, l.eodBand, ''])
                Padding(padding: const EdgeInsets.all(6), child: Text(label, style: style)),
            ]),
            for (final tier in tiers)
              TableRow(children: [
                Padding(
                  padding: const EdgeInsets.all(6),
                  child: Text('${tierLabel(tier.tier)} · ${tier.currency}'),
                ),
                Padding(padding: const EdgeInsets.all(6), child: Text('${tier.percent}%')),
                Padding(padding: const EdgeInsets.all(6), child: Text(tier.band)),
                Padding(
                  padding: const EdgeInsets.all(6),
                  child: Text(tier.withinBand ? l.eodWithinBand : l.eodOutsideBand),
                ),
              ]),
          ],
        );
      });

  Widget ruleBreaches(EodAuditResult result) {
    final rows = <Widget>[
      for (final cap in result.nameCaps)
        findingRow(
          l.eodNameCapText(cap.symbol, cap.weightPercent, cap.capPercent),
          triggered: cap.exceeded,
        ),
      for (final check in result.countChecks)
        findingRow(
          l.eodPositionCount(check.currency, tierLabel(check.tier), check.count, check.bounds),
          triggered: !check.ok,
        ),
      for (final position in result.smallPositions)
        findingRow(
          l.eodSmallPosition(
            position.symbol,
            centsText(position.valueCents),
            centsText(position.thresholdCents),
          ),
          triggered: position.underThreshold,
        ),
      for (final warning in result.addWarnings)
        findingRow(
          l.eodAddWarning(
            warning.symbol,
            warning.returnPercent,
            warning.thresholdPercent ?? '—',
          ),
          triggered: warning.warnAgainstAdd,
        ),
      for (final tier in result.tiers.where((tier) => !tier.withinBand))
        findingRow(
          '${tierLabel(tier.tier)} ${tier.percent}% · ${l.eodBand} ${tier.band}',
          triggered: true,
        ),
    ];
    if (rows.isEmpty) return Text(current?.dataGap == true ? l.eodIncomplete : l.eodNotTriggered);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
  }

  Widget profitTriggers(List<EodReturnTrigger> triggers) {
    if (triggers.isEmpty) return Text(current?.dataGap == true ? l.eodIncomplete : l.eodNotTriggered);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final trigger in triggers)
          findingRow(
            l.eodProfitText(trigger.symbol, trigger.thresholdPercent ?? '—'),
            value: signedPercent(trigger.returnPercent),
            triggered: trigger.triggered,
          ),
      ],
    );
  }

  Widget stopLosses(List<EodReturnTrigger> triggers) {
    if (triggers.isEmpty) return Text(current?.dataGap == true ? l.eodIncomplete : l.eodNotTriggered);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final trigger in triggers)
          findingRow(
            '${trigger.rule ?? trigger.symbol} · ${trigger.symbol}',
            value: signedPercent(trigger.returnPercent),
            triggered: trigger.triggered,
          ),
      ],
    );
  }

  Widget findingRow(String text, {String? value, required bool triggered}) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 180),
              child: Text(text),
            ),
            if (value != null) Text(value, style: const TextStyle(fontWeight: FontWeight.w700)),
            statusChip(triggered ? l.eodTriggered : l.eodNotTriggered,
                triggered ? Icons.error_outline : Icons.check_circle_outline),
          ],
        ),
      );

  Widget turnover(EodTurnover turnover, String currency) => turnover.denominatorCents <= 0
      ? Text('$currency · ${l.eodNoBaseline}')
      : Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('${turnover.percent}%', style: Theme.of(context).textTheme.headlineSmall),
          Text(l.eodTurnoverCap(turnover.capPercent)),
          Text('${formatLedgerMoney(turnover.numeratorCents, currency)} / ${formatLedgerMoney(turnover.denominatorCents, currency)}'),
          statusChip(
            turnover.exceeded ? l.eodTriggered : l.eodTurnoverWithin,
            turnover.exceeded ? Icons.error_outline : Icons.check_circle_outline,
          ),
        ],
      );

  Widget buildHistory() => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(l.eodHistoryTitle, style: Theme.of(context).textTheme.titleLarge),
              ),
              const SizedBox(height: 8),
              Text(l.eodHistoryPersistence,
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
              const SizedBox(height: 12),
              if (loadingHistory)
                const Center(child: CircularProgressIndicator())
              else if (historyError != null) ...[
                Semantics(liveRegion: true, child: Text(historyError!)),
                const SizedBox(height: 8),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: OutlinedButton(onPressed: loadHistory, child: Text(l.retry)),
                ),
              ] else if (history.isEmpty)
                Text(l.eodEmptyHistory)
              else
                for (final result in history)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(result.generatedAt),
                    subtitle: Text(result.accountId),
                    onTap: () => setState(() => current = result),
                  ),
            ],
          ),
        ),
      );
}
