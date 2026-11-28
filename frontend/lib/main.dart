import 'dart:async';
import 'dart:convert';
// Keep the bundled Material API compatible with Flutter 3.22+.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'accounts.dart';
import 'report_library.dart';
import 'l10n/app_localizations.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

part 'account_workspace.dart';

const base = String.fromEnvironment('FIREWATCH_URL',
    defaultValue: 'http://127.0.0.1:8765');
Uri socketUri(String path) {
  final u = Uri.parse(base);
  return Uri(
      scheme: {'https', 'wss'}.contains(u.scheme) ? 'wss' : 'ws',
      userInfo: u.userInfo,
      host: u.host,
      port: u.hasPort ? u.port : null,
      path: '${u.path.replaceFirst(RegExp(r'/$'), '')}/ws/$path');
}

String normalSymbol(String raw) => watchSymbol(raw) ?? raw.trim().toUpperCase();

String? watchSymbol(String raw) {
  final value = raw.trim().toUpperCase();
  if (const {
    'SH000001',
    'SH000300',
    'SH000688',
    'SZ399001',
    'SZ399006',
    'SZ399107'
  }.contains(value)) {
    return value.toLowerCase();
  }
  final mainland =
      RegExp(r'^(?:(SH|SZ|BJ))?([036489][0-9]{5})(?:\.(SH|SS|SZ|BJ))?$')
          .firstMatch(value);
  if (mainland != null) {
    final code = mainland[2]!;
    final String exchange;
    if (code.startsWith('6') ||
        code.startsWith('9') && !code.startsWith('92')) {
      exchange = 'SH';
    } else if ('489'.contains(code[0])) {
      exchange = 'BJ';
    } else {
      exchange = 'SZ';
    }
    for (final provided in [mainland[1], mainland[3]]) {
      if (provided != null &&
          (provided == 'SS' ? 'SH' : provided) != exchange) {
        return null;
      }
    }
    return '${exchange.toLowerCase()}$code';
  }
  if (RegExp(r'^[0-9]{1,5}\.HK$').hasMatch(value)) {
    return '${value.split('.').first.padLeft(4, '0')}.HK';
  }
  if (RegExp(r'^[A-Z][A-Z0-9-]{0,9}$').hasMatch(value)) return value;
  return null;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  String? saved;
  try {
    saved = await SharedPreferencesAsync().getString('ui_language');
  } catch (_) {/* A settings failure must not prevent launch. */}
  runApp(App(initialLocale: Locale(saved == 'zh' ? 'zh' : 'en')));
}

class App extends StatefulWidget {
  const App(
      {super.key,
      this.initialLocale = const Locale('en'),
      this.connectOnStart = true});
  final Locale initialLocale;
  final bool connectOnStart;
  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> {
  late Locale locale = widget.initialLocale;
  static const window = MethodChannel('firewatcher/window');
  Future<void> changeLocale(String language) async {
    if (language == locale.languageCode) return;
    setState(() => locale = Locale(language));
    try {
      await SharedPreferencesAsync().setString('ui_language', language);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
      onGenerateTitle: (context) => AppLocalizations.of(context)!.productName,
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
                  seedColor: const Color(0xff87e4c5),
                  brightness: Brightness.dark)
              .copyWith(
                  primary: const Color(0xff9cebd0),
                  onPrimary: const Color(0xff102921),
                  primaryContainer: const Color(0xff1b3931),
                  onPrimaryContainer: const Color(0xffb4f4df),
                  surface: const Color(0xff111719),
                  surfaceContainerLow: const Color(0xff141d20),
                  surfaceContainer: const Color(0xff192427),
                  surfaceContainerHigh: const Color(0xff203033),
                  onSurface: const Color(0xffecf3f2),
                  onSurfaceVariant: const Color(0xffa5b8b9),
                  outline: const Color(0xff667d80),
                  outlineVariant: const Color(0xff354649)),
          scaffoldBackgroundColor: const Color(0xff0d1315),
          visualDensity: VisualDensity.standard,
          appBarTheme: const AppBarTheme(
              backgroundColor: Color(0xff111719), scrolledUnderElevation: 0),
          useMaterial3: true),
      home: Desk(
          onLanguage: changeLocale, connectOnStart: widget.connectOnStart));
}

class Desk extends StatefulWidget {
  const Desk(
      {super.key, required this.onLanguage, required this.connectOnStart});
  final ValueChanged<String> onLanguage;
  final bool connectOnStart;
  @override
  State<Desk> createState() => _Desk();
}

class _Desk extends State<Desk> {
  AccountBook? book;
  ResearchAccount? get account => book?.active;
  List<WatchStock> get watch => account?.stocks ?? const [];
  String? active;
  bool accountLoadFailed = false, savingAccount = false, showResearch = false;
  WatchView watchView = WatchView.watchlist;
  String? sectorFilter;
  String discoverySector = 'PCB';
  final catalog = <String, List<SectorStock>>{};
  Iterable<SectorStock> get sectorStocks =>
      catalog.values.expand((list) => list);
  final signals = <String, List<SectorSignal>>{};
  final signalDates = <String, String?>{};
  final screening = <String>{};
  final screenErrors = <String>{};
  final screenSockets = <WebSocketChannel>{};

  Set<String> get subscribedSymbols => {
        for (final stock in watch) stock.symbol,
        if (active != null) active!,
        if (!showResearch && watchView != WatchView.watchlist)
          for (final stock in catalog[discoverySector] ?? const <SectorStock>[])
            stock.symbol,
      };
  final quotes = <String, Map<String, dynamic>>{};
  final trace = <String, List<double>>{};
  final messages = <Map<String, String>>[];
  final editor = TextEditingController();
  final scroll = ScrollController();
  WebSocketChannel? ticks, chat;
  Timer? retry;
  bool connected = false, busy = false;
  String err = '';
  int tries = 0;
  AppLocalizations get l => AppLocalizations.of(context)!;
  @override
  void initState() {
    super.initState();
    unawaited(loadAccounts());
    if (widget.connectOnStart) unawaited(connect());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.connectOnStart) {
      unawaited(_AppState.window
          .invokeMethod<void>('title', l.productName)
          .catchError((Object _) {}));
    }
  }

  Future<void> connect() async {
    final ws = WebSocketChannel.connect(socketUri('ticks'));
    ticks = ws;
    try {
      await ws.ready.timeout(const Duration(seconds: 8));
      if (!mounted || ticks != ws) {
        await ws.sink.close();
        return;
      }
      setState(() {
        connected = true;
        tries = 0;
      });
      ws.stream.listen((event) {
        if (!mounted || ticks != ws) return;
        try {
          final f = jsonDecode(event as String);
          if (f is! Map || f['type'] != 'ticks' || f['quotes'] is! List) return;
          final incomingCatalog = f['sectors'];
          var receivedCatalog = false;
          final subscribed = subscribedSymbols;
          setState(() {
            if (incomingCatalog is Map<String, dynamic>) {
              for (final key in sectorIds) {
                final rows = incomingCatalog[key];
                if (rows is! List) continue;
                catalog[key] = [
                  for (final row in rows.whereType<Map<String, dynamic>>())
                    if (row['symbol'] is String && row['name'] is String)
                      SectorStock.fromJson(row),
                ];
              }
              receivedCatalog = true;
            }
            for (final q in f['quotes'] as List) {
              if (q is! Map || q['symbol'] is! String) continue;
              final s = normalSymbol(q['symbol'] as String);
              if (!subscribed.contains(s)) continue;
              final old = quotes[s], price = q['price'];
              quotes[s] = Map<String, dynamic>.from(q);
              if (price is num &&
                  q['stale'] != true &&
                  (old?['as_of'] != q['as_of'] || old?['price'] != price)) {
                final line = trace.putIfAbsent(s, () => []);
                line.add(price.toDouble());
                if (line.length > 180) line.removeAt(0);
              }
            }
          });
          if (receivedCatalog) subscribe();
        } on FormatException {/* Ignore malformed frame. */}
      }, onDone: () => lost(ws), onError: (Object _) => lost(ws));
      subscribe();
    } catch (_) {
      lost(ws);
    }
  }

  void lost(WebSocketChannel ws) {
    if (!mounted || ticks != ws) return;
    ticks = null;
    unawaited(ws.sink.close());
    setState(() {
      connected = false;
      tries++;
    });
    retry?.cancel();
    retry = Timer(Duration(seconds: 1 << tries.clamp(1, 5).toInt()),
        () => unawaited(connect()));
  }

  void subscribe() {
    final symbols = subscribedSymbols;
    quotes.removeWhere((symbol, _) => !symbols.contains(symbol));
    trace.removeWhere((symbol, _) => !symbols.contains(symbol));
    if (connected) {
      ticks?.sink
          .add(jsonEncode({'type': 'subscribe', 'symbols': symbols.toList()}));
    }
  }

  void bottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && scroll.hasClients)
        scroll.jumpTo(scroll.position.maxScrollExtent);
    });
  }

  Future<void> ask(String value) async {
    final q = value.trim();
    if (busy || q.isEmpty) return;
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final history = messages
        .skip(messages.length > 12 ? messages.length - 12 : 0)
        .where((m) => m['content']!.isNotEmpty)
        .toList();
    editor.clear();
    setState(() {
      busy = true;
      err = '';
      messages.addAll([
        {'role': 'user', 'content': q},
        {'role': 'assistant', 'content': ''}
      ]);
    });
    bottom();
    WebSocketChannel? connection;
    try {
      final ws = WebSocketChannel.connect(socketUri('chat'));
      connection = chat = ws;
      await ws.ready.timeout(const Duration(seconds: 8));
      if (!mounted || chat != ws) return;
      ws.sink.add(jsonEncode({
        'type': 'ask',
        'id': id,
        'message': q,
        'locale': Localizations.localeOf(context).languageCode,
        'symbols': [
          if (active != null) active,
          for (final stock in watch)
            if (stock.symbol != active) stock.symbol,
        ],
        'history': history
      }));
      bool finished = false;
      await for (final event
          in ws.stream.timeout(const Duration(seconds: 75))) {
        if (!mounted || chat != ws) return;
        final f = jsonDecode(event as String);
        if (f is! Map || f['id'] != id) continue;
        if (f['type'] == 'error') {
          err = '${f['error'] ?? l.requestFailed}';
          finished = true;
          break;
        }
        if (f['type'] == 'done') {
          finished = true;
          break;
        }
        if (f['type'] == 'delta') {
          setState(() => messages.last['content'] =
              '${messages.last['content']}${f['text'] ?? ''}');
          bottom();
        }
      }
      if (!finished && mounted && chat == ws) err = l.connectionClosed;
    } catch (_) {
      if (mounted && chat == connection) err = l.connectionFailed;
    } finally {
      unawaited(connection?.sink.close());
      if (mounted && chat == connection) {
        chat = null;
        setState(() => busy = false);
        bottom();
      }
    }
  }

  Future<void> loadAccounts() async {
    if (accountLoadFailed) setState(() => accountLoadFailed = false);
    try {
      final loaded = await AccountBook.load();
      if (!mounted) return;
      setState(() {
        book = loaded;
        active = account!.stocks.firstOrNull?.symbol;
      });
      subscribe();
    } catch (_) {
      if (mounted) setState(() => accountLoadFailed = true);
    }
  }

  Future<void> saveAccounts(AccountBook updated,
      {String? selectedStock}) async {
    if (savingAccount) return;
    setState(() => savingAccount = true);
    try {
      await updated.save();
      if (!mounted) return;
      final switched = account?.id != updated.activeId;
      if (switched) {
        unawaited(chat?.sink.close());
        chat = null;
        editor.clear();
      }
      setState(() {
        book = updated;
        if (switched) {
          messages.clear();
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
      if (mounted) setState(() => savingAccount = false);
    }
  }

  void notice(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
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

  Future<void> addStock(WatchStock stock) async {
    final current = account;
    if (current == null ||
        savingAccount ||
        watch.any((item) => item.symbol == stock.symbol)) return;
    if (watch.length >= maxWatchlistSize) {
      notice(l.watchlistFull);
      return;
    }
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
    await saveAccounts(book!.replace(ResearchAccount(current.id, current.name, [
      for (final item in current.stocks)
        item.symbol == stock.symbol ? updated : item,
    ])));
  }

  void remove(String symbol) {
    final current = account;
    if (current == null) return;
    unawaited(saveAccounts(book!.replace(ResearchAccount(
        current.id,
        current.name,
        current.stocks.where((stock) => stock.symbol != symbol).toList()))));
  }

  void navigate(bool research) {
    if (showResearch == research) return;
    setState(() => showResearch = research);
    subscribe();
    if (!research) ensureScreen();
  }

  Future<void> openReports() async {
    final endpoint = Uri.parse('${base.replaceFirst(RegExp(r'/$'), '')}/api/research-index');
    final ref = await showDialog<String>(context: context, builder: (_) => ReportLibrary(endpoint: endpoint));
    if (!mounted || ref == null) return;
    final draft = editor.text;
    final text = draft.contains(ref) ? draft : [draft.trimRight(), ref].where((s) => s.isNotEmpty).join('\n');
    if (text.length > 3000 || RegExp(r'\[\[report:').allMatches(text).length > 8) {
      final zh = Localizations.localeOf(context).languageCode == 'zh';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(zh ? '请缩短问题，每个问题最多引用 8 篇。' : 'Shorten the question or use at most eight references.')));
      return;
    }
    navigate(true);
    editor.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
  }

  void openStock(String symbol) {
    setState(() {
      active = symbol;
      showResearch = true;
    });
    subscribe();
  }

  void setWatchView(WatchView view) {
    if (watchView == view) return;
    setState(() {
      if (watchView == WatchView.watchlist &&
          sectorIds.contains(sectorFilter)) {
        discoverySector = sectorFilter!;
      }
      watchView = view;
    });
    subscribe();
    ensureScreen();
  }

  void selectSector(String? sector) {
    setState(() {
      if (watchView == WatchView.watchlist) {
        sectorFilter = sector;
      } else {
        discoverySector = sector!;
        sectorFilter = sector;
      }
    });
    subscribe();
    ensureScreen();
  }

  void ensureScreen() {
    if (!showResearch &&
        watchView == WatchView.recommended &&
        widget.connectOnStart &&
        !signals.containsKey(discoverySector) &&
        !screenErrors.contains(discoverySector)) {
      unawaited(screenSector(discoverySector));
    }
  }

  Future<void> screenSector(String sector) async {
    if (screening.contains(sector)) return;
    setState(() {
      screening.add(sector);
      screenErrors.remove(sector);
    });
    WebSocketChannel? connection;
    try {
      final ws = WebSocketChannel.connect(socketUri('chat'));
      connection = ws;
      screenSockets.add(ws);
      await ws.ready.timeout(const Duration(seconds: 8));
      if (!mounted) return;
      ws.sink.add(jsonEncode({
        'type': 'screen',
        'id': sector,
        'sector': sector,
        'locale': Localizations.localeOf(context).languageCode,
      }));
      final event = await ws.stream.first.timeout(const Duration(seconds: 25));
      final frame = jsonDecode(event as String) as Map<String, dynamic>;
      if (frame['type'] != 'screen' || frame['id'] != sector) {
        throw const FormatException('Invalid sector screen');
      }
      final rows = (frame['rows'] as List)
          .map((row) => SectorSignal.fromJson(row as Map<String, dynamic>))
          .toList();
      if (mounted)
        setState(() {
          signals[sector] = rows;
          signalDates[sector] = frame['date'] as String?;
        });
    } catch (_) {
      if (mounted) setState(() => screenErrors.add(sector));
    } finally {
      if (connection != null) {
        screenSockets.remove(connection);
        unawaited(connection.sink.close());
      }
      if (mounted) setState(() => screening.remove(sector));
    }
  }

  String label(String symbol, {String? savedName}) {
    final fromCatalog =
        sectorStocks.where((stock) => stock.symbol == symbol).firstOrNull;
    if (l.localeName == 'en' && fromCatalog?.nameEn != null)
      return fromCatalog!.nameEn!;
    return quotes[symbol]?['name'] as String? ??
        fromCatalog?.name ??
        savedName ??
        knownName(symbol) ??
        tickerLabel(symbol);
  }

  String numText(dynamic n) => n is num ? n.toStringAsFixed(2) : '—';
  @override
  void dispose() {
    retry?.cancel();
    for (final ws in screenSockets) {
      unawaited(ws.sink.close());
    }
    unawaited(ticks?.sink.close());
    unawaited(chat?.sink.close());
    editor.dispose();
    scroll.dispose();
    super.dispose();
  }

  Widget market() {
    final symbol = active;
    if (symbol == null) {
      return Padding(
          padding: const EdgeInsets.all(16), child: Text(l.noSelectedStock));
    }
    final q = quotes[symbol];
    final v = q?['change_pct'];
    final values = trace[symbol] ?? [];
    return Card(
        child: Padding(
            padding: const EdgeInsets.all(16),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${label(symbol)} · ${tickerLabel(symbol)}',
                  style: Theme.of(context).textTheme.titleMedium),
              Row(children: [
                Text(numText(q?['price']),
                    style: Theme.of(context).textTheme.headlineMedium),
                const SizedBox(width: 12),
                Text(v is num ? '${v > 0 ? '+' : ''}${numText(v)}%' : '—',
                    style: TextStyle(
                        color: v is num && v < 0
                            ? Colors.tealAccent
                            : Colors.orangeAccent))
              ]),
              SizedBox(
                  height: 62,
                  width: double.infinity,
                  child: CustomPaint(
                      painter: Line(values),
                      child: values.length < 2
                          ? Center(child: Text(l.waitingQuote))
                          : null)),
              Text(q == null
                  ? l.noQuote
                  : '${q['source'] ?? l.unknownSource} · ${q['as_of'] ?? l.unknownTime}'
                      '${q['stale'] == true || !connected ? ' · ${l.cached}' : ''}'),
            ])));
  }

  Widget research() => Column(children: [
        Expanded(
            child: ListView(
                controller: scroll,
                padding: const EdgeInsets.all(14),
                children: [
              market(),
              if (messages.isEmpty) ...[
                const SizedBox(height: 12),
                Text(l.researchTitle,
                    style: Theme.of(context).textTheme.headlineSmall),
                Text(l.researchDescription),
                Wrap(spacing: 8, children: [
                  for (final q in [l.askTrend, l.askCompare, l.askFlows])
                    ActionChip(
                        label: Text(q), onPressed: () => unawaited(ask(q)))
                ]),
              ],
              for (final m in messages)
                Card(
                    color: m['role'] == 'user' ? const Color(0xff263246) : null,
                    child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(m['role'] == 'user' ? l.you : l.productName,
                                  style:
                                      Theme.of(context).textTheme.labelLarge),
                              const SizedBox(height: 5),
                              SelectableText(m['content']!.isEmpty
                                  ? (busy ? l.reading : l.noAnalysis)
                                  : m['content']!),
                            ]))),
              if (err.isNotEmpty)
                Text(err, style: const TextStyle(color: Colors.orangeAccent)),
            ])),
        Padding(
            padding: const EdgeInsets.all(14),
            child: TextField(
                controller: editor,
                minLines: 1,
                maxLines: 3,
                maxLength: 3000,
                decoration: InputDecoration(
                    counterText: '',
                    hintText: l.prompt,
                    filled: true,
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14)),
                    suffixIcon: IconButton(
                        tooltip: l.send,
                        onPressed:
                            busy ? null : () => unawaited(ask(editor.text)),
                        icon: Icon(busy
                            ? Icons.hourglass_top
                            : Icons.arrow_upward))))),
      ]);
  Widget researchPage(bool wide) {
    final watchList = ListView(
      padding: const EdgeInsets.all(12),
      children: [
        ListTile(
          title: Text(l.watchlist),
          trailing: IconButton(
              tooltip: l.addSymbol,
              onPressed: account == null || savingAccount ? null : add,
              icon: const Icon(Icons.add)),
        ),
        for (final stock in watch)
          ListTile(
            selected: active == stock.symbol,
            title: Text(label(stock.symbol, savedName: stock.name)),
            subtitle: Text(
                '${tickerLabel(stock.symbol)} · ${numText(quotes[stock.symbol]?['price'])}'),
            onTap: () => openStock(stock.symbol),
          ),
      ],
    );
    if (wide) {
      return Row(children: [
        SizedBox(width: 248, child: watchList),
        const VerticalDivider(width: 1),
        Expanded(child: research()),
      ]);
    }
    return Column(children: [
      if (account != null)
        SizedBox(
          height: 56,
          child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                IconButton(
                    tooltip: l.addSymbol,
                    onPressed: savingAccount ? null : add,
                    icon: const Icon(Icons.add)),
                for (final stock in watch)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(label(stock.symbol, savedName: stock.name)),
                      selected: active == stock.symbol,
                      onSelected: (_) => openStock(stock.symbol),
                    ),
                  ),
              ]),
        ),
      Expanded(child: research()),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 850;
    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          if (wide) ...[
            Icon(Icons.candlestick_chart_outlined,
                color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 10),
          ],
          Flexible(
              child: Text('${l.productName} / ${l.workspace}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700))),
        ]),
        actions: [
          if (wide) ...[
            _DeskLink(
                selected: !showResearch,
                icon: Icons.space_dashboard_outlined,
                text: l.accountDesk,
                onPressed: () => navigate(false)),
            const SizedBox(width: 4),
            _DeskLink(
                selected: showResearch,
                icon: Icons.query_stats_outlined,
                text: l.researchTab,
                onPressed: () => navigate(true)),
            const SizedBox(width: 16),
          ],
          IconButton(icon: const Icon(Icons.library_books_outlined),
            tooltip: Localizations.localeOf(context).languageCode == 'zh' ? '机构研报索引' : 'Institutional research',
            onPressed: openReports),
          PopupMenuButton<String>(
              tooltip: l.language,
              icon: const Icon(Icons.language),
              onSelected: widget.onLanguage,
              itemBuilder: (context) => [
                    PopupMenuItem(value: 'en', child: Text(l.english)),
                    PopupMenuItem(value: 'zh', child: Text(l.chinese)),
                  ]),
          Tooltip(
              message: connected ? l.connected : l.disconnected,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Icon(connected ? Icons.wifi : Icons.wifi_off,
                    color: connected
                        ? Theme.of(context).colorScheme.primary
                        : null,
                    size: 20),
              )),
          const SizedBox(width: 8),
        ],
        bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Divider(
              height: 1,
              color: Theme.of(context).colorScheme.outlineVariant,
            )),
      ),
      body: SafeArea(child: showResearch ? researchPage(wide) : workspace()),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: showResearch ? 1 : 0,
              onDestinationSelected: (index) => navigate(index == 1),
              destinations: [
                NavigationDestination(
                    icon: const Icon(Icons.space_dashboard_outlined),
                    label: l.accountDesk),
                NavigationDestination(
                    icon: const Icon(Icons.query_stats_outlined),
                    label: l.researchTab),
              ],
            ),
    );
  }
}

class Line extends CustomPainter {
  final List<double> v;
  Line(List<double> values) : v = List.of(values);
  @override
  void paint(Canvas canvas, Size size) {
    if (v.length < 2) return;
    final lo = v.reduce((a, b) => a < b ? a : b),
        hi = v.reduce((a, b) => a > b ? a : b);
    final p = Path();
    for (var i = 0; i < v.length; i++) {
      final x = size.width * i / (v.length - 1);
      final y = lo == hi
          ? size.height / 2
          : 5 + (size.height - 10) * (1 - (v[i] - lo) / (hi - lo));
      if (i == 0) {
        p.moveTo(x, y);
      } else {
        p.lineTo(x, y);
      }
    }
    canvas.drawPath(
        p,
        Paint()
          ..color = const Color(0xff78ace5)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(covariant Line oldDelegate) => true;
}
