part of 'main.dart';

typedef _Payload = Map<String, dynamic>;

class _MarketSnapshot extends StatefulWidget {
  const _MarketSnapshot(
      {super.key,
      required this.symbol,
      required this.online,
      required this.options,
      required this.onSelected});
  final String symbol;
  final bool online;
  final Map<String, String> options;
  final ValueChanged<String> onSelected;

  @override
  State<_MarketSnapshot> createState() => _MarketSnapshotState();
}

class _MarketSnapshotState extends State<_MarketSnapshot> {
  late Future<_Payload> bars, financials;
  int? selected;
  String? _provider;
  AppLocalizations get l => AppLocalizations.of(context)!;
  bool get mainland =>
      RegExp(r'^(sh6|sz[03]|bj)').hasMatch(widget.symbol) &&
      !_benchmarks['CN']!.contains(widget.symbol);

  List<String> get _availableProviders {
    final market = _marketForSymbol(widget.symbol);
    return _providersByMarket[market] ?? const [];
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<_Payload> read(String path, [Map<String, String>? query]) async {
    if (!widget.online) return {};
    final uri =
        Uri.parse('${base.replaceFirst(RegExp(r'/$'), '')}/api/market/$path')
            .replace(queryParameters: query);
    final response = await http.get(uri).timeout(const Duration(seconds: 18));
    if (response.statusCode != 200) throw const FormatException();
    final data = jsonDecode(utf8.decode(response.bodyBytes)) as _Payload;
    if (data['symbol'] != widget.symbol) throw const FormatException();
    return data;
  }

  void load() {
    selected = null;
    bars = read('series', {
      'symbol': widget.symbol,
      'period': 'day',
      'adjustment': 'qfq',
      if (_provider != null && _provider!.isNotEmpty) 'provider': _provider!,
    });
    if (mainland) financials = read('fundamentals/${widget.symbol}');
  }

  Widget caption(String text) => Text(text,
      style: TextStyle(
          fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant));

  Widget dataset(Future<_Payload> future, String empty,
          Widget Function(_Payload, List<_Payload>) show) =>
      FutureBuilder<_Payload>(
          future: future,
          builder: (context, state) {
            if (state.connectionState != ConnectionState.done)
              return const LinearProgressIndicator();
            final rows = (state.data?['rows'] as List?)
                    ?.whereType<_Payload>()
                    .toList() ??
                [];
            if (rows.isEmpty)
              return caption(state.hasError ? '$empty · ${l.retry}' : empty);
            return show(state.data!, rows);
          });

  Widget chart(_Payload data, List<_Payload> rows) {
    final days = rows.length > 48 ? rows.sublist(rows.length - 48) : rows;
    final day = days[selected ?? days.length - 1];
    final source = data['source']?.toString() ?? '';
    final providerName = _provider != null && _provider!.isNotEmpty
        ? (_providerLabels[_provider] ?? _provider)
        : (data['stale'] == true
            ? l.dataOffline
            : _sourceName(source.split(' +warehouse').first));
    final basis = data['adjustment'] == 'qfq' ? l.adjForward : l.adjRaw;
    final values = [
      for (final key in ['open', 'high', 'low', 'close'])
        (day[key] as num).toStringAsFixed(2)
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      caption('$basis · $providerName'),
      const SizedBox(height: 12),
      LayoutBuilder(builder: (context, box) {
        void inspect(double x) {
          final i = (x / box.maxWidth * days.length)
              .floor()
              .clamp(0, days.length - 1);
          if (selected != i) setState(() => selected = i);
        }

        final colors = Theme.of(context).colorScheme;
        return Semantics(
            label: '${day["time"]} · OHLC ${values.join(" / ")}',
            child: MouseRegion(
                cursor: SystemMouseCursors.precise,
                onHover: (event) => inspect(event.localPosition.dx),
                onExit: (_) => setState(() => selected = null),
                child: GestureDetector(
                    onTapDown: (details) => inspect(details.localPosition.dx),
                    child: CustomPaint(
                        size: Size(box.maxWidth, 136),
                        painter: _DayCandles(days, selected, colors)))));
      }),
      const SizedBox(height: 8),
      caption('${day["time"].toString().split("T").first}  ·  OHLC'),
      Text(values.join('  /  '),
          style: _numbers.copyWith(fontSize: 13, fontWeight: FontWeight.w600)),
    ]);
  }

  Widget figures(_Payload data, List<_Payload> rows) {
    final row = rows.first;
    final provider = _sourceName(data['source'] as String);
    final format = NumberFormat.compact(locale: l.localeName);
    final money = row['currency'] ?? 'CNY';
    final metrics = {
      l.revenueLabel: row['revenue'],
      l.profitLabel: row['net_profit'],
      'ROE': row['roe']
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      caption([
        row['report_date'],
        provider,
        money,
        if (data['stale'] == true)
          '${l.dataOffline} ${_localStamp(data["cached_at"])}'
      ].join(' · ')),
      for (final entry in metrics.entries)
        Padding(
            padding: const EdgeInsets.only(top: 9),
            child: Row(children: [
              Expanded(
                  child: Text(entry.key, style: const TextStyle(fontSize: 13))),
              Text(
                  entry.value is! num
                      ? '—'
                      : entry.key == 'ROE'
                          ? '${entry.value.toStringAsFixed(2)}%'
                          : format.format(entry.value),
                  style: _numbers.copyWith(fontWeight: FontWeight.w600)),
            ])),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    const heading = TextStyle(fontSize: 16, fontWeight: FontWeight.w700);
    return Card(
        child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 18),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Expanded(child: Text(l.stockBrief, style: heading)),
                    IconButton(
                        onPressed: () => setState(load),
                        tooltip: l.updateNow,
                        icon: const Icon(Icons.refresh, size: 18)),
                  ]),
                  DropdownButton<String>(
                      isExpanded: true,
                      value: widget.symbol,
                      items: [
                        for (final option in widget.options.entries)
                          DropdownMenuItem(
                              value: option.key,
                              child: Text(
                                  '${option.value} · ${tickerLabel(option.key)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis))
                      ],
                      onChanged: (value) {
                        if (value != null) widget.onSelected(value);
                      }),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: Text(l.dayK, style: heading)),
                    if (_availableProviders.isNotEmpty)
                      ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 170),
                          child: DropdownButton<String>(
                              isExpanded: true,
                              isDense: true,
                              value: _provider ?? '',
                              items: [
                                DropdownMenuItem(
                                    value: '', child: Text(l.dataSourceAuto)),
                                for (final id in _availableProviders)
                                  DropdownMenuItem(
                                      value: id,
                                      child: Text(_providerLabels[id] ?? id,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis))
                              ],
                              onChanged: (value) {
                                if (value == _provider) return;
                                setState(() {
                                  _provider = value?.isEmpty ?? true
                                      ? null
                                      : value;
                                  load();
                                });
                              })),
                  ]),
                  const SizedBox(height: 5),
                  dataset(bars, l.noBars, chart),
                  if (mainland) ...[
                    const Divider(height: 30),
                    Text(l.earnings, style: heading),
                    const SizedBox(height: 5),
                    dataset(financials, l.noReports, figures),
                  ],
                ])));
  }
}

class _DayCandles extends CustomPainter {
  const _DayCandles(this.days, this.selected, this.colors);
  final List<_Payload> days;
  final int? selected;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final lows = days.map((r) => (r['low'] as num).toDouble());
    final highs = days.map((r) => (r['high'] as num).toDouble());
    final min = lows.reduce((a, b) => a < b ? a : b);
    final max = highs.reduce((a, b) => a > b ? a : b);
    double y(dynamic value) => max == min
        ? size.height / 2
        : 4 + (max - (value as num)) / (max - min) * (size.height - 8);
    final paint = Paint()..color = colors.outlineVariant;
    for (final level in [0.0, 0.5, 1.0]) {
      canvas.drawLine(Offset(0, size.height * level),
          Offset(size.width, size.height * level), paint);
    }
    final step = size.width / days.length;
    for (final (i, row) in days.indexed) {
      final x = step * (i + .5);
      if (selected == i) {
        paint.color = colors.primaryContainer;
        canvas.drawRect(
            Rect.fromLTWH(x - step / 2, 0, step, size.height), paint);
      }
      final open = y(row['open']), close = y(row['close']);
      paint.color = _quoteColor(colors, open - close);
      canvas.drawLine(
          Offset(x, y(row['high'])), Offset(x, y(row['low'])), paint);
      canvas.drawRect(
          Rect.fromCenter(
              center: Offset(x, (open + close) / 2),
              width: (step * .68).clamp(1, 12),
              height: (open - close).abs().clamp(1, size.height)),
          paint);
    }
  }

  @override
  bool shouldRepaint(_DayCandles old) =>
      days != old.days || selected != old.selected || colors != old.colors;
}
