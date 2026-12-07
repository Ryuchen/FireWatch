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
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

part 'account_workspace.dart';
part 'money_workspace.dart';
part 'table_sort.dart';
part 'classic_controls.dart';

const _brandNavy = Color(0xff153d64);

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
      this.connectOnStart = true,
      this.moneyClient});
  final Locale initialLocale;
  final bool connectOnStart;
  /// Injected in tests to drive the money chain without a live backend.
  final http.Client? moneyClient;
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
      color: _brandNavy,
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      debugShowCheckedModeBanner: false,
      theme: _deskTheme(Brightness.light),
      darkTheme: _deskTheme(Brightness.dark),
      home: Desk(
          onLanguage: changeLocale,
          connectOnStart: widget.connectOnStart,
          moneyClient: widget.moneyClient));
}

ThemeData _deskTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xff0062c7),
    brightness: brightness,
  ).copyWith(
    primary: dark ? const Color(0xff68aaff) : const Color(0xff0062c7),
    onPrimary: dark ? const Color(0xff071b34) : Colors.white,
    primaryContainer: dark ? const Color(0xff213956) : const Color(0xffe6f0ff),
    onPrimaryContainer:
        dark ? const Color(0xffe3efff) : const Color(0xff144873),
    surface: dark ? const Color(0xff181f29) : const Color(0xffffffff),
    surfaceContainerLow:
        dark ? const Color(0xff202936) : const Color(0xffedf1f6),
    surfaceContainer: dark ? const Color(0xff283344) : const Color(0xffe8edf3),
    surfaceContainerHigh:
        dark ? const Color(0xff334154) : const Color(0xffe1e8f0),
    onSurface: dark ? const Color(0xffeff4fa) : const Color(0xff172332),
    onSurfaceVariant: dark ? const Color(0xffb5c3d3) : const Color(0xff4c5c6e),
    outline: dark ? const Color(0xff8292a7) : const Color(0xff7c8c9f),
    outlineVariant: dark ? const Color(0xff354252) : const Color(0xffd5dde7),
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(6));
  final inputBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(6),
    borderSide: BorderSide(color: scheme.outlineVariant),
  );
  return ThemeData(
    fontFamily: 'MiSans',
    colorScheme: scheme,
    scaffoldBackgroundColor:
        dark ? const Color(0xff111822) : const Color(0xfff5f7fa),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surfaceContainerLow,
      scrolledUnderElevation: 0,
      systemOverlayStyle: const SystemUiOverlayStyle(
        statusBarColor: _brandNavy,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
    ),
    cardTheme: CardThemeData(
      color: scheme.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      elevation: 3,
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 1),
    expansionTileTheme: ExpansionTileThemeData(
      textColor: scheme.primary,
      collapsedIconColor: scheme.onSurfaceVariant,
      iconColor: scheme.primary,
      shape: const Border(),
      collapsedShape: const Border(),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style:
          FilledButton.styleFrom(shape: shape, minimumSize: const Size(0, 44)),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: shape,
        minimumSize: const Size(0, 44),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(shape: shape),
    ),
    iconButtonTheme:
        IconButtonThemeData(style: IconButton.styleFrom(shape: shape)),
    popupMenuTheme: PopupMenuThemeData(
      color: scheme.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(8))),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: scheme.surface,
      border: inputBorder,
      enabledBorder: inputBorder,
      focusedBorder: inputBorder.copyWith(
        borderSide: BorderSide(color: scheme.primary, width: 2),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      helperMaxLines: 3,
      errorMaxLines: 3,
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 68,
      backgroundColor: scheme.surfaceContainerLow,
      indicatorShape: shape,
    ),
  );
}

class Desk extends StatefulWidget {
  const Desk({
    super.key,
    required this.onLanguage,
    required this.connectOnStart,
    this.moneyClient,
  });
  final ValueChanged<String> onLanguage;
  final bool connectOnStart;
  /// Injected so tests can drive the money chain without a live backend.
  final http.Client? moneyClient;
  @override
  State<Desk> createState() => _Desk();
}

class _Desk extends State<Desk> {
  AccountBook? book;
  ResearchAccount? get account => book?.active;
  /// Bound users see the brokerage watchlist stored server-side; the local book
  /// is what an unbound device watches.
  List<WatchStock> get watch =>
      bound ? (chain?.broker?.stocks ?? const []) : (account?.stocks ?? const []);
  String? active;
  bool accountLoadFailed = false, savingAccount = false, showResearch = false;
  WatchView watchView = WatchView.watchlist;
  final stockOrders = <WatchView, _SortChoice>{};
  final stockQuoteOrders = <WatchView, _StockQuoteOrder>{};
  final ledgerOrders = <_LedgerTableId, _SortChoice>{};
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
        if (!showMoney && watchView != WatchView.watchlist)
          for (final stock in catalog[discoverySector] ?? const <SectorStock>[])
            stock.symbol,
      };
  final quotes = <String, Map<String, dynamic>>{};
  final trace = <String, List<double>>{};
  final messages = <Map<String, String>>[];
  final editor = TextEditingController();
  final scaffold = GlobalKey<ScaffoldState>();
  final researchActionFocus = FocusNode();
  FocusNode? compactResearchAction;
  FocusNode? researchOpener;
  final editorFocus = FocusNode();
  final scroll = ScrollController();
  WebSocketChannel? ticks, chat;
  Timer? retry;
  bool connected = false, busy = false;
  String err = '';
  bool modelUnavailable = false, researchStopped = false;
  int tries = 0;
  // Simulated money chain: bind an account → wallet → brokerage cash → shares.
  late final http.Client moneyHttp = widget.moneyClient ?? http.Client();
  String viewer = '', userName = '';
  String? session;
  String? brokerId;
  ChainSnapshot? chain;
  bool showMoney = false, chainBusy = false;
  String chainError = '';
  bool get bound => chain?.bound == true;
  /// Bound users trade inside their server-side brokerage account; everyone
  /// else keeps the local book, addressed by its own id.
  String get moneyAccount =>
      bound || session != null ? (chain?.broker?.id ?? brokerId ?? '') : (account?.id ?? 'default');
  ChainApi chainApi() => ChainApi(moneyHttp, base: base, viewer: viewer, token: session);
  AppLocalizations get l => AppLocalizations.of(context)!;
  @override
  void initState() {
    super.initState();
    unawaited(loadAccounts());
    if (widget.connectOnStart) {
      unawaited(connect());
      unawaited(restoreChain());
    }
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

  void bottom({bool force = false}) {
    if (!force && scroll.hasClients && scroll.position.extentAfter > 56) return;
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
      modelUnavailable = false;
      researchStopped = false;
      messages.addAll([
        {'role': 'user', 'content': q},
        {'role': 'assistant', 'content': ''}
      ]);
    });
    bottom(force: true);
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
          modelUnavailable = f['code'] == 'model_unavailable';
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

  void _stopResearch() {
    final connection = chat;
    setState(() {
      chat = null;
      busy = false;
      researchStopped = true;
      if (messages.isNotEmpty &&
          messages.last['role'] == 'assistant' &&
          messages.last['content']!.isEmpty) {
        messages.removeLast();
      }
    });
    unawaited(connection?.sink.close());
    editorFocus.requestFocus();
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
      setState(() => chain = ChainSnapshot(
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

  void openResearch({FocusNode? trigger}) {
    final desk = scaffold.currentState;
    if (desk == null || desk.isEndDrawerOpen) return;
    researchOpener = trigger ?? FocusManager.instance.primaryFocus;
    desk.openEndDrawer();
  }

  void closeResearch() => scaffold.currentState?.closeEndDrawer();

  void _researchDrawerChanged(bool open) {
    if (open == showResearch) return;
    setState(() => showResearch = open);
    if (!open) {
      final opener =
          researchOpener ?? compactResearchAction ?? researchActionFocus;
      researchOpener = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            !showResearch &&
            opener.context != null &&
            opener.canRequestFocus) {
          opener.requestFocus();
        }
      });
    }
  }

  void navigateIndex(int index) {
    if (index == 1) {
      openResearch(trigger: compactResearchAction);
      return;
    }
    final money = index == 2;
    if (showMoney == money) return;
    setState(() => showMoney = money);
    subscribe();
    if (money) {
      unawaited(viewer.isEmpty ? restoreChain() : refreshChain());
    } else {
      ensureScreen();
    }
  }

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
      setState(() {
        chain = ChainSnapshot.fromJson(document);
        chainError = '';
      });
    } on ApiFailure catch (failure) {
      if (!mounted) return;
      setState(() => chainError = failure.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => chainError = l.chainUnavailable);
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
    final first = accounts.isEmpty ? null : accounts.first as Map<String, dynamic>?;
    await saveViewer('user:$id');
    if (!mounted) return;
    setState(() {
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
    setState(() => chainBusy = true);
    try {
      final result = await chainApi().post(
        register ? '/api/identity/register' : '/api/identity/login',
        {
          'username': entered.username,
          'password': entered.password,
          if (register) 'broker': entered.broker,
          if (register)
            'name': entered.accountName.isEmpty ? entered.broker : entered.accountName,
        },
      );
      final token = result['session'] as String?;
      if (token == null) throw ApiFailure(l.chainUnavailable);
      await saveSession(token);
      session = token;
      await adoptIdentity();
      notice(bound ? l.chainBoundHint(userName) : l.chainAnonymousHint);
    } on ApiFailure catch (failure) {
      if (mounted) setState(() => chainError = failure.message);
    } catch (_) {
      if (mounted) setState(() => chainError = l.chainUnavailable);
    }
    if (mounted) setState(() => chainBusy = false);
  }

  Future<void> signOut() async {
    try {
      await chainApi().post('/api/identity/logout', const {});
    } catch (_) {/* The local session is dropped either way. */}
    final fresh = uuidV4();
    await saveSession(null);
    await saveViewer(fresh);
    if (!mounted) return;
    setState(() {
      session = null;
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
    setState(() => chainBusy = true);
    try {
      await write();
      await refreshChain();
    } on ApiFailure catch (failure) {
      if (mounted) setState(() => chainError = failure.message);
    } catch (_) {
      if (mounted) setState(() => chainError = l.chainUnavailable);
    }
    if (mounted) setState(() => chainBusy = false);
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
        }, query: {'account': moneyAccount}));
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
      setState(() => chainError = l.noSelectedStock);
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
          for (final row in chain?.cash ?? const <AccountCash>[]) row.currency: row.cash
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
        }, query: {'account': moneyAccount}));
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
        ? _MoneySection(title: l.fillsTitle, body: Text(l.noFills, style: muted))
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
    openResearch();
    editor.value = TextEditingValue(
        text: text, selection: TextSelection.collapsed(offset: text.length));
    editorFocus.requestFocus();
  }

  void openStock(String symbol, {FocusNode? trigger}) {
    setState(() => active = symbol);
    subscribe();
    openResearch(trigger: trigger);
  }

  void _changeStockOrder(_SortChoice? next, _StockQuoteOrder? quotes) {
    setState(() {
      if (next == null) {
        stockOrders.remove(watchView);
      } else {
        stockOrders[watchView] = next;
      }
      if (quotes == null) {
        stockQuoteOrders.remove(watchView);
      } else {
        stockQuoteOrders[watchView] = quotes;
      }
    });
  }

  void _changeLedgerOrder(_LedgerTableId id, _SortChoice? next) {
    setState(() {
      if (next == null) {
        ledgerOrders.remove(id);
      } else {
        ledgerOrders[id] = next;
      }
    });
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
    if (!showMoney &&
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
    researchActionFocus.dispose();
    editorFocus.dispose();
    editor.dispose();
    scroll.dispose();
    super.dispose();
  }

  Widget _researchMarket() {
    final symbol = active;
    if (symbol == null) return ListTile(title: Text(l.noSelectedStock));
    final quote = quotes[symbol];
    final change = quote?['change_pct'];
    final values = trace[symbol] ?? const <double>[];
    final ticker = tickerLabel(symbol);
    final name = label(symbol);
    final type = Theme.of(context).textTheme;
    final muted = type.bodySmall?.copyWith(color: colors.onSurfaceVariant);
    final cached = quote != null && (quote['stale'] == true || !connected);
    return ExpansionTile(
      key: const PageStorageKey('research-quote'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      expandedAlignment: AlignmentDirectional.centerStart,
      shape: const Border(),
      collapsedShape: const Border(),
      title: Text(name == ticker ? name : '$name · $ticker',
          style: type.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
      subtitle: Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (quote == null)
            Text(connected ? l.waitingQuote : l.noQuote, style: muted)
          else ...[
            Text("${numText(quote['price'])} ${currencyOf(symbol)}",
                style: type.bodySmall?.merge(_numbers)),
            Text(
                change is num
                    ? '${change > 0 ? '+' : ''}${numText(change)}%'
                    : '—',
                style: muted?.merge(_numbers).copyWith(
                      color: _quoteColor(colors, change is num ? change : null),
                    )),
            if (cached) Text(l.cached, style: muted),
          ],
        ],
      ),
      children: [
        if (values.length >= 2)
          SizedBox(
            height: 66,
            width: double.infinity,
            child: CustomPaint(painter: Line(values, colors.primary)),
          ),
        if (quote != null)
          Text(
              '${quote['source'] ?? l.unknownSource} · ${quote['as_of'] ?? l.unknownTime}',
              style: muted),
      ],
    );
  }

  Widget _researchStarter(TextTheme type) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(l.researchTitle,
                style:
                    type.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
          ),
          const SizedBox(height: 8),
          Text(l.researchDescription,
              style: type.bodyMedium?.copyWith(color: colors.onSurfaceVariant)),
          const SizedBox(height: 14),
          for (final question in [l.askTrend, l.askCompare, l.askFlows])
            TextButton.icon(
              style: TextButton.styleFrom(
                  alignment: AlignmentDirectional.centerStart),
              onPressed: () {
                if (editor.text.trim().isEmpty) {
                  editor.value = TextEditingValue(
                    text: question,
                    selection: TextSelection.collapsed(offset: question.length),
                  );
                }
                editorFocus.requestFocus();
              },
              icon: const Icon(Icons.north_west, size: 15),
              label: Text(question),
            ),
        ],
      );

  Widget _researchMessage(
      Map<String, String> message, double width, TextTheme type) {
    final content = message['content']!;
    final fromUser = message['role'] == 'user';
    final textStyle = type.bodyLarge?.copyWith(height: fromUser ? 1.4 : 1.6);
    if (fromUser) {
      return Align(
        alignment: AlignmentDirectional.centerEnd,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.primaryContainer,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              child: Semantics(
                container: true,
                label: l.you,
                child: Text(content,
                    style:
                        textStyle?.copyWith(color: colors.onPrimaryContainer)),
              ),
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 5, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.productName,
              style:
                  type.labelMedium?.copyWith(color: colors.onSurfaceVariant)),
          const SizedBox(height: 6),
          if (content.isEmpty)
            busy && identical(message, messages.last)
                ? _ReadingStatus(l.reading)
                : Text(l.noAnalysis,
                    style: type.bodyMedium
                        ?.copyWith(color: colors.onSurfaceVariant))
          else
            Text(content, style: textStyle),
        ],
      ),
    );
  }

  Future<void> _openResearchSettings() async {
    try {
      if (await launchUrl(Uri.parse(base).replace(fragment: 'model-settings'),
          mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // Keep failure next to the configuration action.
    }
    if (mounted) setState(() => err = '$err ${l.openWebFailed}');
  }

  Widget _researchComposer(bool wide, int count) {
    final type = Theme.of(context).textTheme;
    // Lucian #452 keeps attachments and submit in the prompt box toolbar.
    // MIT (c) Seokwoooo · https://lucianlabs.dev/uxui-prompt/#452
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (err.isNotEmpty || researchStopped)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Semantics(
              liveRegion: true,
              child: Text(err.isNotEmpty ? err : l.researchStopped,
                  style: type.bodySmall?.copyWith(
                    color: err.isEmpty ? colors.onSurfaceVariant : colors.error,
                  )),
            ),
          ),
        if (err.isNotEmpty && modelUnavailable)
          TextButton.icon(
            onPressed: _openResearchSettings,
            icon: const Icon(Icons.open_in_new, size: 16),
            label: Text(l.openWebWorkbench),
          ),
        ListenableBuilder(
          listenable: editorFocus,
          builder: (context, child) => DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surface,
              border: Border.all(
                color: editorFocus.hasFocus
                    ? colors.primary
                    : colors.outlineVariant,
              ),
              borderRadius: BorderRadius.circular(10),
            ),
            child: child,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 2, 6, 5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: editor,
                  focusNode: editorFocus,
                  minLines: 1,
                  maxLines: 5,
                  maxLength: 3000,
                  decoration: InputDecoration(
                    counterText: '',
                    hintText: l.prompt,
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    contentPadding: const EdgeInsets.fromLTRB(9, 12, 9, 8),
                  ),
                ),
                Row(
                  children: [
                    if (wide)
                      TextButton.icon(
                        onPressed: openReports,
                        icon:
                            const Icon(Icons.library_books_outlined, size: 16),
                        label: Text(l.citeReport),
                      )
                    else
                      IconButton(
                        onPressed: openReports,
                        tooltip: l.citeReport,
                        icon:
                            const Icon(Icons.library_books_outlined, size: 18),
                      ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: ValueListenableBuilder<TextEditingValue>(
                          valueListenable: editor,
                          builder: (context, value, _) {
                            final reports = RegExp(r'\[\[report:')
                                .allMatches(value.text)
                                .length;
                            return Wrap(
                              alignment: WrapAlignment.end,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                if (reports > 0)
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: colors.primaryContainer,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 7, vertical: 3),
                                      child: Text(l.draftReports(reports),
                                          style: type.labelSmall?.copyWith(
                                              color:
                                                  colors.onPrimaryContainer)),
                                    ),
                                  ),
                                Text(l.researchScope(count),
                                    textAlign: TextAlign.end,
                                    style: type.bodySmall?.copyWith(
                                        color: colors.onSurfaceVariant)),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                    if (busy)
                      Tooltip(
                        message: l.stopResearch,
                        excludeFromSemantics: true,
                        child: IconButton.filledTonal(
                          onPressed: _stopResearch,
                          icon: Icon(Icons.stop,
                              size: 19, semanticLabel: l.stopResearch),
                        ),
                      )
                    else
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: editor,
                        builder: (context, value, _) => Tooltip(
                          message: l.send,
                          excludeFromSemantics: true,
                          child: IconButton.filled(
                            onPressed: value.text.trim().isEmpty
                                ? null
                                : () => unawaited(ask(value.text)),
                            icon: Icon(Icons.arrow_upward,
                                size: 18, semanticLabel: l.send),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _researchPanel(bool roomy) {
    final type = Theme.of(context).textTheme;
    final gutter = roomy ? 24.0 : 16.0;
    final count = {
      if (active != null) active,
      for (final stock in watch) stock.symbol
    }.length;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: LayoutBuilder(builder: (context, box) {
          final bubbleWidth = (box.maxWidth - 2 * gutter) * .83;
          return Column(children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: gutter),
              child: _researchMarket(),
            ),
            const Divider(height: 1),
            Expanded(
              child: SelectionArea(
                child: ListView.separated(
                  key: const PageStorageKey('research-transcript'),
                  controller: scroll,
                  padding: EdgeInsets.fromLTRB(gutter, 24, gutter, 16),
                  itemCount: messages.isEmpty ? 1 : messages.length,
                  separatorBuilder: (_, index) => const SizedBox(height: 16),
                  itemBuilder: (_, index) => messages.isEmpty
                      ? _researchStarter(type)
                      : _researchMessage(messages[index], bubbleWidth, type),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, 4, gutter, 12),
              child: _researchComposer(roomy, count),
            ),
          ]);
        }),
      ),
    );
  }

  Widget _researchDrawer(double screenWidth, bool wide) {
    final width = (screenWidth - (wide ? 280 : 24))
        .clamp(0, wide ? 680.0 : 540.0)
        .toDouble();
    final close = MaterialLocalizations.of(context).closeButtonLabel;
    final heading = Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 5, 6, 5),
      child: Row(children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(l.researchDrawerLabel,
                style: Theme.of(context).textTheme.titleMedium),
          ),
        ),
        if (account != null) ...[
          PopupMenuButton<String>(
            tooltip: l.watchlist,
            icon: const Icon(Icons.bookmark_border, size: 20),
            initialValue: active,
            enabled: watch.isNotEmpty,
            onSelected: (symbol) => openStock(symbol),
            itemBuilder: (_) => [
              for (final stock in watch)
                PopupMenuItem(
                  value: stock.symbol,
                  child: Text(label(stock.symbol, savedName: stock.name)),
                ),
            ],
          ),
          IconButton(
            tooltip: l.addSymbol,
            onPressed: savingAccount ? null : add,
            icon: const Icon(Icons.add, size: 20),
          ),
        ],
        IconButton(
          autofocus: true,
          tooltip: close,
          onPressed: closeResearch,
          icon: const Icon(Icons.close, size: 20),
        ),
      ]),
    );
    return Drawer(
      width: width,
      backgroundColor: colors.surface,
      semanticLabel: l.researchDrawerLabel,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadiusDirectional.horizontal(start: Radius.circular(12)),
      ),
      clipBehavior: Clip.antiAlias,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () {
            unawaited(Navigator.of(context).maybePop());
          },
        },
        child: SafeArea(
          child: Column(children: [
            if (wide)
              heading
            else
              GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragEnd: (details) {
                  if ((details.primaryVelocity ?? 0) > 160) closeResearch();
                },
                child: heading,
              ),
            const Divider(height: 1),
            Expanded(child: _researchPanel(width >= 560)),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 850;
    final showConnectionLabel = MediaQuery.sizeOf(context).width >= 1160;
    final title = '${l.productName} / ${l.workspace}';
    return Scaffold(
      key: scaffold,
      endDrawer: _researchDrawer(width, wide),
      drawerScrimColor: colors.scrim.withValues(alpha: wide ? .22 : .54),
      onEndDrawerChanged: _researchDrawerChanged,
      appBar: AppBar(
        title: Row(children: [
          Image.asset(
            'assets/brand/firewatcher.png',
            width: 26,
            height: 26,
            excludeFromSemantics: true,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: LayoutBuilder(
              builder: (context, space) => Text(
                space.maxWidth < 320 ? l.productName : title,
                semanticsLabel: title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ]),
        actions: [
          if (wide) ...[
            _DeskLink(
                selected: !showMoney,
                icon: Icons.space_dashboard_outlined,
                text: l.accountDesk,
                onPressed: () => navigateIndex(0)),
            const SizedBox(width: 4),
            _DeskLink(
                selected: showResearch,
                icon: Icons.query_stats_outlined,
                text: l.researchTab,
                focusNode: researchActionFocus,
                onPressed: () => openResearch(trigger: researchActionFocus)),
            const SizedBox(width: 4),
            _DeskLink(
                selected: showMoney,
                icon: Icons.account_balance_wallet_outlined,
                text: l.moneyTab,
                onPressed: () => navigateIndex(2)),
            const SizedBox(width: 16),
          ],
          // Lucian #448 carries the current language into the selection menu.
          // MIT (c) Seokwoooo · https://lucianlabs.dev/uxui-prompt/#448
          PopupMenuButton<String>(
              tooltip: l.language,
              icon: const Icon(Icons.language),
              onSelected: widget.onLanguage,
              itemBuilder: (context) => [
                    CheckedPopupMenuItem(
                        value: 'en',
                        checked: Localizations.localeOf(context).languageCode ==
                            'en',
                        child: Text(l.english)),
                    CheckedPopupMenuItem(
                        value: 'zh',
                        checked: Localizations.localeOf(context).languageCode ==
                            'zh',
                        child: Text(l.chinese)),
                  ]),
          Tooltip(
            message: connected ? l.connected : l.disconnected,
            excludeFromSemantics: true,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(
                  connected ? Icons.wifi : Icons.wifi_off,
                  color: colors.onSurfaceVariant,
                  size: 18,
                  semanticLabel:
                      wide ? null : (connected ? l.connected : l.disconnected),
                ),
                if (showConnectionLabel) ...[
                  const SizedBox(width: 8),
                  Text(connected ? l.connected : l.disconnected,
                      style: Theme.of(context).textTheme.labelMedium),
                ],
              ]),
            ),
          ),
          const SizedBox(width: 8),
        ],
        bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Divider(
              height: 1,
              color: Theme.of(context).colorScheme.outlineVariant,
            )),
      ),
      body: SafeArea(
        child: showMoney
            ? Column(children: [
                if (chainError.isNotEmpty)
                  Material(
                    color: colors.errorContainer,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                      child: Row(children: [
                        Expanded(
                          child: Semantics(
                            liveRegion: true,
                            child: Text(chainError,
                                style:
                                    TextStyle(color: colors.onErrorContainer)),
                          ),
                        ),
                        if (chain != null)
                          IconButton(
                            tooltip: MaterialLocalizations.of(context)
                                .closeButtonLabel,
                            onPressed: () => setState(() => chainError = ''),
                            icon: Icon(Icons.close,
                                color: colors.onErrorContainer),
                          ),
                      ]),
                    ),
                  ),
                Expanded(child: moneyPage(wide)),
              ])
            : workspace(),
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: showMoney ? 2 : 0,
              onDestinationSelected: navigateIndex,
              destinations: [
                NavigationDestination(
                    icon: const Icon(Icons.space_dashboard_outlined),
                    label: l.accountDesk),
                NavigationDestination(
                    icon: Builder(builder: (context) {
                      compactResearchAction = Focus.maybeOf(context);
                      return const Icon(Icons.query_stats_outlined);
                    }),
                    label: l.researchTab),
                NavigationDestination(
                    icon: const Icon(Icons.account_balance_wallet_outlined),
                    label: l.moneyTab),
              ],
            ),
    );
  }
}

class Line extends CustomPainter {
  final List<double> v;
  final Color color;
  Line(List<double> values, this.color) : v = List.of(values);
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
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(covariant Line oldDelegate) =>
      color != oldDelegate.color ||
      v.length != oldDelegate.v.length ||
      v.indexed.any((value) => value.$2 != oldDelegate.v[value.$1]);
}
