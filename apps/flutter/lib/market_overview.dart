part of 'main.dart';

const _benchmarks = {
  'CN': [
    'sh000001',
    'sz399001',
    'sz399006',
    'sh000300',
    'sh000688',
    'sz399107'
  ],
  'US': ['IXIC', 'INX', 'DJI'],
  'HK': ['HSI.HK', 'HSCEI.HK', 'HSTECH.HK'],
  'JP': ['N225.JP', 'NKVI.JP'],
  'KR': ['KOSPI.KR', 'KOSPI200.KR', 'KOSDAQ.KR'],
  'SG': ['STI.SG', 'FSTM.SG', 'SGDOW.SG'],
};

String _sourceName(String source) {
  if (source.contains('gtimg') || source == 'tencent') return '腾讯财经';
  if (source.contains('eastmoney')) return '东方财富';
  if (source.contains('sina')) return '新浪财经';
  if (source.contains('yahoo')) return 'Yahoo Finance';
  if (source.startsWith('baostock')) return 'BaoStock';
  if (source.startsWith('akshare')) return 'AkShare';
  if (source.startsWith('yfinance')) return 'yfinance';
  if (source.startsWith('coingecko')) return 'CoinGecko';
  if (source.startsWith('fred')) return 'FRED';
  if (source.startsWith('apilot')) return 'AlphaPilot/apilot';
  return source;
}

const _providerLabels = {
  'tencent': '腾讯财经',
  'eastmoney': '东方财富',
  'sina': '新浪财经',
  'baostock': 'BaoStock',
  'akshare': 'AkShare',
  'yfinance': 'yfinance',
  'yahoo': 'Yahoo Finance',
  'coingecko': 'CoinGecko',
  'fred': 'FRED',
  'apilot': 'AlphaPilot/apilot',
};

const _providersByMarket = {
  'CN': ['tencent', 'eastmoney', 'sina', 'baostock', 'akshare', 'apilot', 'yfinance', 'fred'],
  'US': ['tencent', 'yahoo', 'apilot', 'yfinance', 'coingecko', 'fred'],
  'HK': ['tencent', 'eastmoney', 'yahoo', 'yfinance', 'fred'],
  'JP': ['tencent', 'yahoo', 'yfinance', 'fred'],
  'KR': ['tencent', 'yahoo', 'yfinance', 'fred'],
  'SG': ['tencent', 'yahoo', 'yfinance', 'fred'],
};

String _marketForSymbol(String symbol) {
  if (RegExp(r'^(sh|sz|bj)\d{6}$').hasMatch(symbol)) return 'CN';
  if (symbol.endsWith('.HK')) return 'HK';
  if (symbol.endsWith('.JP')) return 'JP';
  if (symbol.endsWith('.KR')) return 'KR';
  if (symbol.endsWith('.SG')) return 'SG';
  if (RegExp(r'^[A-Z][A-Z0-9-]{0,9}$').hasMatch(symbol)) return 'US';
  return 'US';
}

String _localStamp(Object? stamp) {
  final date = DateTime.tryParse('$stamp')?.toLocal();
  return date == null ? '—' : date.toString().substring(5, 16);
}

String _stamp(Map quote) =>
    "${_sourceName(quote['source']?.toString() ?? '—')} · ${_localStamp(quote['as_of'])}";

extension _MarketOverview on _Desk {
  Widget _sideLink(int index, String title, IconData icon) {
    final selected = showResearch ? index == 1 : deskIndex == index;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: Semantics(
          selected: selected,
          child: TextButton.icon(
            focusNode: index == 1 ? researchActionFocus : null,
            onPressed: index == 1
                ? () => openResearch(trigger: researchActionFocus)
                : () => navigateIndex(index),
            icon: Icon(icon, size: 19, color: selected ? colors.primary : null),
            style: TextButton.styleFrom(
                minimumSize: const Size.fromHeight(44),
                alignment: Alignment.centerLeft,
                foregroundColor: selected ? colors.primary : colors.onSurface,
                backgroundColor:
                    selected ? colors.surface.withValues(alpha: .65) : null,
                side: BorderSide(
                    color: selected ? colors.surface : Colors.transparent),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11)),
                padding: const EdgeInsets.symmetric(horizontal: 13)),
            label: Text(title,
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
          )),
    );
  }

  Widget _sideGroup(String label) => Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 12, 5),
      child: Text(label,
          style: TextStyle(
              color: colors.onSurfaceVariant,
              fontSize: 11,
              letterSpacing: 1.2,
              fontWeight: FontWeight.w600)));

  Widget _desktopShell(Widget page) {
    final dark = colors.brightness == Brightness.dark;
    return GlassBackdrop(
        dark: dark,
        child: Row(children: [
          Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 0, 12),
              child: GlassSurface(
                  width: 214,
                  base: colors.surface,
                  accent: colors.primary,
                  radius: 21,
                  child: Column(children: [
                    Padding(
                        padding: const EdgeInsets.fromLTRB(20, 25, 10, 14),
                        child: Row(children: [
                          ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: Image.asset('assets/brand/firewatcher.png',
                                  width: 40,
                                  height: 40,
                                  excludeFromSemantics: true)),
                          const SizedBox(width: 11),
                          Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                Text(l.productName,
                                    style: TextStyle(
                                        fontSize: 18,
                                        color: colors.onSurface,
                                        fontWeight: FontWeight.w700)),
                                Text('FIREWATCH',
                                    style: TextStyle(
                                        fontSize: 10,
                                        letterSpacing: 2,
                                        color: colors.onSurfaceVariant,
                                        fontWeight: FontWeight.w700)),
                              ])),
                        ])),
                    Expanded(
                        flex: 3,
                        child: ListView(children: [
                          _sideGroup(l.watchGroup),
                          _sideLink(0, l.observationDesk,
                              Icons.space_dashboard_outlined),
                          _sideGroup(l.researchGroup),
                          _sideLink(
                              1, l.researchSpace, Icons.query_stats_outlined),
                          _sideGroup(l.tradingGroup),
                          _sideLink(2, l.moneyTab,
                              Icons.account_balance_wallet_outlined),
                          _sideLink(
                              3, l.ledgerTab, Icons.receipt_long_outlined),
                          _sideLink(
                              4, l.eodAuditTab, Icons.fact_check_outlined),
                        ])),
                    if (account != null)
                      Expanded(
                          flex: 2, child: _accountRail(account!, rail: true)),
                    Divider(
                        height: 1,
                        color: colors.outlineVariant,
                        indent: 16,
                        endIndent: 16),
                    Padding(
                        padding: const EdgeInsets.fromLTRB(19, 5, 7, 5),
                        child: Row(children: [
                          Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: connected
                                      ? const Color(0xff008664)
                                      : colors.error)),
                          const SizedBox(width: 9),
                          Expanded(
                              child: Text(
                                  connected ? l.serverOnline : l.disconnected,
                                  style: TextStyle(
                                      fontSize: 12, color: colors.onSurface))),
                          _languageMenu(),
                        ])),
                  ]))),
          Expanded(child: page)
        ]));
  }

  Widget _marketSelector() => Semantics(
      label: l.currentMarket,
      child: _SlidingSegments<String>(
          items: {
            'CN': l.mainland,
            'US': l.usaMarket,
            'HK': l.hkMarket,
            'JP': l.jpMarket,
            'KR': l.krMarket,
            'SG': l.sgMarket
          },
          selected: indexMarket,
          onChanged: (value) {
            updateState(() {
              indexMarket = value;
              focusIndex = null;
            });
            subscribe();
          }));

  Widget _benchmarkPanel(List<String> codes) {
    final active = codes.contains(focusIndex) ? focusIndex! : codes.first;
    final quote = quotes[active];
    final change = quote?['change_pct'] as num?;
    final values = trace[active];
    final stale =
        !connected || quote?['stale'] == true || quote?['cached_at'] != null;
    final color = stale ? colors.onSurfaceVariant : _quoteColor(colors, change);
    return GlassSurface(
        base: colors.surface,
        accent: colors.primary,
        radius: 24,
        padding: const EdgeInsets.all(14),
        child: Row(children: [
          Expanded(
              flex: 6,
              child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                            [
                              quote?['name'] ?? l.benchmarks,
                              tickerLabel(active),
                              if (stale && quote != null)
                                quote['cached_at'] != null
                                    ? l.dataOffline
                                    : l.quoteSnapshot
                            ].join('  ·  '),
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: colors.onSurfaceVariant)),
                        const SizedBox(height: 4),
                        FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Row(children: [
                              Text(numText(quote?['price']),
                                  style: _numbers.copyWith(
                                      fontSize: 34,
                                      letterSpacing: -1,
                                      fontWeight: FontWeight.w700)),
                              const SizedBox(width: 12),
                              _changeBadge(change),
                            ])),
                        const SizedBox(height: 10),
                        if (values != null && values.length > 1)
                          SizedBox(
                              height: 116,
                              child: RepaintBoundary(
                                  child: PriceTrace(
                                      key: ValueKey(active),
                                      values: values,
                                      color: color)))
                        else if (quote == null)
                          const SizedBox(height: 12),
                        const SizedBox(height: 8),
                        Text(quote == null ? l.waitSource : _stamp(quote),
                            style: TextStyle(
                                fontSize: 12, color: colors.onSurfaceVariant)),
                      ]))),
          const SizedBox(width: 16),
          Expanded(
              flex: 5,
              child: Column(children: [
                for (final code in codes) _indexRow(code, active == code),
              ]))
        ]));
  }

  Widget _changeBadge(num? change) {
    final tone = _quoteColor(colors, change);
    return DecoratedBox(
        decoration: BoxDecoration(
            color: tone.withValues(alpha: .09),
            borderRadius: BorderRadius.circular(9)),
        child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
            child: Text(
                change == null
                    ? '—'
                    : '${change > 0 ? "+" : ""}${numText(change)}%',
                style: _numbers.copyWith(
                    color: tone, fontWeight: FontWeight.w600, fontSize: 13))));
  }

  Widget _indexRow(String code, bool selected) {
    final quote = quotes[code];
    final samples = trace[code];
    final change = quote?['change_pct'] as num?;
    final stale =
        quote?['stale'] == true || quote?['cached_at'] != null || !connected;
    final name = quote?['name']?.toString() ?? tickerLabel(code);
    return Semantics(
        selected: selected,
        child: Tooltip(
            message: quote == null
                ? code
                : '$name · $code\n${_stamp(quote)} · ${l.localTime}',
            child: TextButton(
                onPressed: () => updateState(() => focusIndex = code),
                style: TextButton.styleFrom(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    minimumSize: const Size(0, 41),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(13)),
                    backgroundColor:
                        selected ? colors.surface.withValues(alpha: .8) : null,
                    foregroundColor: colors.onSurface),
                child: Row(children: [
                  Expanded(
                      flex: 4,
                      child: Text(name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: selected
                                  ? FontWeight.w700
                                  : FontWeight.w500))),
                  Expanded(
                      flex: 3,
                      child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: stale && quote != null
                              ? Text(
                                  quote['cached_at'] != null
                                      ? l.dataOffline
                                      : l.quoteSnapshot,
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: colors.onSurfaceVariant))
                              : samples == null || samples.length < 2
                                  ? const SizedBox.shrink()
                                  : CustomPaint(
                                      size: const Size(double.infinity, 26),
                                      painter: Line(samples,
                                          _quoteColor(colors, change))))),
                  SizedBox(
                      width: 80,
                      child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: Text(numText(quote?['price']),
                              style: _numbers.copyWith(
                                  fontSize: 14, fontWeight: FontWeight.w600)))),
                  SizedBox(
                      width: 84,
                      child: Align(
                          alignment: Alignment.centerRight,
                          child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: _changeBadge(change)))),
                ]))));
  }

  Widget _marketOverview(ResearchAccount current, double width) {
    final symbols = _benchmarks[indexMarket]!;
    final covered =
        watch.where((s) => quotes[s.symbol]?['price'] is num).length;
    final detail = watch.where((s) => s.symbol == previewSymbol).firstOrNull ??
        watch.firstOrNull;
    final table = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: _watchWidgets());
    final snapshot = detail == null
        ? null
        : _MarketSnapshot(
            key: ValueKey(detail.symbol),
            symbol: detail.symbol,
            online: widget.connectOnStart,
            options: {
              for (final stock in watch)
                stock.symbol: label(stock.symbol, savedName: stock.name)
            },
            onSelected: (s) => updateState(() => previewSymbol = s),
          );
    return ListView(
      key: const PageStorageKey('market-overview'),
      padding: const EdgeInsets.fromLTRB(24, 22, 24, 32),
      children: [
        Row(children: [
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(l.observationDesk,
                    style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 28,
                        letterSpacing: -.8)),
                const SizedBox(height: 4),
                Text(
                    '${accountLabel(current)}  ·  ${l.qCoverage} $covered / ${watch.length}  ·  ${l.localTime}',
                    style: TextStyle(
                        fontSize: 13, color: colors.onSurfaceVariant)),
              ])),
          OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                  backgroundColor: colors.surface.withValues(alpha: .64),
                  side: BorderSide(color: colors.surface),
                  shape: const StadiumBorder()),
              onPressed: () => openResearch(),
              icon: const Icon(Icons.chat_bubble_outline, size: 17),
              label: Text(l.marketAssistant)),
          const SizedBox(width: 10),
          FilledButton.icon(
              style: FilledButton.styleFrom(shape: const StadiumBorder()),
              onPressed: savingAccount ? null : add,
              icon: const Icon(Icons.add, size: 18),
              label: Text(l.addSymbol)),
        ]),
        const SizedBox(height: 22),
        Row(children: [
          Expanded(
              child: Text(l.benchmarks,
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w700))),
          SizedBox(
              width: (width * .48).clamp(400, 466), child: _marketSelector()),
        ]),
        if (feedErrors.isNotEmpty)
          Text('${l.feedIssue} · ${feedErrors.map(_sourceName).join(", ")}',
              style: TextStyle(color: colors.error, fontSize: 12)),
        const SizedBox(height: 12),
        _benchmarkPanel(symbols),
        const SizedBox(height: 12),
        if (width >= 1040 && snapshot != null)
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: table),
            const SizedBox(width: 18),
            SizedBox(
                width: (width * .29).clamp(314, 420).toDouble(),
                child: Padding(
                    padding: const EdgeInsets.only(top: 16), child: snapshot)),
          ])
        else ...[
          table,
          if (snapshot != null) ...[const SizedBox(height: 16), snapshot]
        ],
      ],
    );
  }
}
