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
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      child: TextButton.icon(
        focusNode: index == 1 ? researchActionFocus : null,
        onPressed: index == 1
            ? () => openResearch(trigger: researchActionFocus)
            : () => navigateIndex(index),
        icon: Icon(icon, size: 19),
        style: TextButton.styleFrom(
            minimumSize: const Size.fromHeight(42),
            alignment: Alignment.centerLeft,
            foregroundColor: selected ? colors.primary : colors.onSurface,
            backgroundColor: selected ? colors.primaryContainer : null,
            padding: const EdgeInsets.symmetric(horizontal: 12)),
        label: Semantics(
            selected: selected,
            child: Text(title,
                style: TextStyle(
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500))),
      ),
    );
  }

  Widget _sideGroup(String label) => Padding(
        padding: const EdgeInsets.fromLTRB(21, 20, 12, 6),
        child: Text(label,
            style: TextStyle(
                color: colors.onSurfaceVariant,
                fontSize: 12,
                fontWeight: FontWeight.w600)),
      );

  Widget _desktopShell(Widget page) {
    final markets = {
      'CN': l.mainland,
      'US': l.usaMarket,
      'HK': l.hkMarket,
      'JP': l.jpMarket,
      'KR': l.krMarket,
      'SG': l.sgMarket
    };
    return Row(children: [
      SizedBox(
          width: 210,
          child: ColoredBox(
              color: colors.surfaceContainerLow,
              child: Column(children: [
                Padding(
                    padding: const EdgeInsets.fromLTRB(20, 18, 8, 12),
                    child: Row(children: [
                      Image.asset('assets/brand/firewatcher.png',
                          width: 36, height: 36, excludeFromSemantics: true),
                      const SizedBox(width: 10),
                      Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                            Text(l.productName,
                                style: const TextStyle(
                                    fontSize: 18, fontWeight: FontWeight.w800)),
                            Text('FIREWATCH',
                                style: TextStyle(
                                    fontSize: 10,
                                    letterSpacing: 1.6,
                                    fontWeight: FontWeight.w700,
                                    color: colors.onSurfaceVariant)),
                          ])),
                    ])),
                Expanded(
                    flex: 3,
                    child: ListView(children: [
                      _sideGroup(l.watchGroup),
                      _sideLink(
                          0, l.observationDesk, Icons.space_dashboard_outlined),
                      _sideGroup(l.researchGroup),
                      _sideLink(1, l.researchSpace, Icons.query_stats_outlined),
                      _sideGroup(l.tradingGroup),
                      _sideLink(
                          2, l.moneyTab, Icons.account_balance_wallet_outlined),
                      _sideLink(3, l.ledgerTab, Icons.receipt_long_outlined),
                      _sideLink(4, l.eodAuditTab, Icons.fact_check_outlined),
                    ])),
                const Divider(height: 1),
                if (account != null)
                  Expanded(flex: 2, child: _accountRail(account!)),
                const Divider(height: 1),
                Padding(
                    padding: const EdgeInsets.only(left: 16, right: 6),
                    child: Row(children: [
                      Icon(Icons.circle,
                          size: 8,
                          color: connected
                              ? const Color(0xff119c72)
                              : colors.error),
                      const SizedBox(width: 8),
                      Expanded(
                          child: Text(
                              connected ? l.serverOnline : l.disconnected,
                              style: const TextStyle(fontSize: 12))),
                      _languageMenu(),
                    ])),
              ]))),
      const VerticalDivider(width: 1),
      Expanded(
          child: Column(children: [
        if (deskIndex == 0) ...[
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 9),
              child: Row(children: [
                Expanded(
                    child: Align(
                        alignment: Alignment.centerLeft,
                        child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 510),
                            child: Semantics(
                                label: l.currentMarket,
                                child: _SlidingSegments<String>(
                                    items: markets,
                                    selected: indexMarket,
                                    onChanged: (value) {
                                      updateState(() => indexMarket = value);
                                      subscribe();
                                    }))))),
                const SizedBox(width: 16),
                TextButton.icon(
                    onPressed: () => openResearch(),
                    icon: const Icon(Icons.chat_bubble_outline, size: 18),
                    label: Text(l.marketAssistant)),
              ])),
          const Divider(height: 1),
        ],
        Expanded(child: page),
      ])),
    ]);
  }

  Widget _benchmarkTile(String code) {
    final quote = quotes[code];
    final change = quote?['change_pct'] as num?;
    final name = quote?['name']?.toString() ?? tickerLabel(code);
    final stale = !connected || quote?['stale'] == true;
    final caption = TextStyle(fontSize: 11, color: colors.onSurfaceVariant);
    final phase = quote?['cached_at'] != null
        ? l.dataOffline
        : stale
            ? l.quoteSnapshot
            : '';
    return Expanded(
        child: Tooltip(
      message: quote == null
          ? code
          : '$name · $code\n${_stamp(quote)} · ${l.localTime}',
      child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(numText(quote?['price']),
                    style: _numbers.copyWith(
                        fontSize: 21, fontWeight: FontWeight.w700))),
            Text(
                change == null
                    ? '—'
                    : '${change > 0 ? "+" : ""}${numText(change)}%',
                style: _numbers.copyWith(
                    color: _quoteColor(colors, change),
                    fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Text(
                quote == null
                    ? l.waitSource
                    : [
                        if (phase.isNotEmpty) phase,
                        _localStamp(quote['as_of']).split(' ').first
                      ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: caption),
          ])),
    ));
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
                        fontWeight: FontWeight.w800, fontSize: 24)),
                const SizedBox(height: 4),
                Text(
                    '${accountLabel(current)}  ·  ${l.qCoverage} $covered / ${watch.length}  ·  ${l.localTime}',
                    style: TextStyle(
                        fontSize: 13, color: colors.onSurfaceVariant)),
              ])),
          FilledButton.icon(
              onPressed: savingAccount ? null : add,
              icon: const Icon(Icons.add, size: 18),
              label: Text(l.addSymbol)),
        ]),
        const SizedBox(height: 20),
        Row(children: [
          Text(l.benchmarks,
              style:
                  const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          if (feedErrors.isNotEmpty) ...[
            const SizedBox(width: 12),
            Flexible(
                child: Text(
                    '${l.feedIssue} · ${feedErrors.map(_sourceName).join(", ")}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: colors.error, fontSize: 12))),
          ],
        ]),
        const SizedBox(height: 10),
        Card(
            child: IntrinsicHeight(
                child: Row(children: [
          for (final code in symbols) ...[
            if (code != symbols.first)
              const VerticalDivider(width: 1, indent: 16, endIndent: 16),
            _benchmarkTile(code),
          ],
        ]))),
        const SizedBox(height: 6),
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
