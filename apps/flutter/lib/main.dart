import 'dart:async';
import 'dart:convert';
// Keep the bundled Material API compatible with Flutter 3.22+.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'design/glass_surface.dart';
import 'accounts.dart';
import 'market/feed.dart';
import 'market/symbols.dart';
import 'eod_audit_workspace.dart';
import 'ledger.dart';
import 'report_library.dart';
import 'l10n/app_localizations.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart' show NumberFormat;
import 'package:url_launcher/url_launcher.dart';

export 'market/symbols.dart';

part 'account_workspace.dart';
part 'market_overview.dart';
part 'market_snapshot.dart';
part 'market/charts.dart';
part 'money_workspace.dart';
part 'ledger_workspace.dart';
part 'table_sort.dart';
part 'classic_controls.dart';
part 'research_workspace.dart';

const _brandNavy = Color(0xff153d64);

final base = kIsWeb && Uri.base.path.startsWith('/classic/')
    ? Uri.base.origin
    : const String.fromEnvironment('FIREWATCH_URL',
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

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  String? saved;
  try {
    saved = await SharedPreferencesAsync().getString('ui_language');
  } catch (_) {/* A settings failure must not prevent launch. */}
  runApp(App(initialLocale: Locale(saved == 'en' ? 'en' : 'zh')));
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
    primary: dark ? const Color(0xff51a2ff) : const Color(0xff0062c7),
    onPrimary: dark ? const Color(0xff0a0a0a) : Colors.white,
    primaryContainer: dark ? const Color(0xff1f2b38) : const Color(0xffeff6ff),
    onPrimaryContainer:
        dark ? const Color(0xff8ec5ff) : const Color(0xff0054ab),
    secondary: dark ? const Color(0xff262626) : const Color(0xfff5f5f5),
    onSecondary: dark ? const Color(0xfffafafa) : const Color(0xff171717),
    surface: dark ? const Color(0xff171717) : const Color(0xffffffff),
    surfaceContainerLow:
        dark ? const Color(0xff171717) : const Color(0xfffafafa),
    surfaceContainer: dark ? const Color(0xff262626) : const Color(0xfff5f5f5),
    surfaceContainerHigh:
        dark ? const Color(0xff303030) : const Color(0xffebebeb),
    onSurface: dark ? const Color(0xfffafafa) : const Color(0xff0a0a0a),
    onSurfaceVariant: dark ? const Color(0xffa1a1a1) : const Color(0xff525252),
    outline: dark ? const Color(0xff737373) : const Color(0xff737373),
    outlineVariant:
        dark ? const Color(0x1affffff) : const Color(0xffe5e5e5),
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(8));
  final inputBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(8),
    borderSide: BorderSide(color: scheme.outlineVariant),
  );
  return ThemeData(
    fontFamily: 'MiSans',
    colorScheme: scheme,
    scaffoldBackgroundColor:
        dark ? const Color(0xff0a0a0a) : const Color(0xffffffff),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surfaceContainerLow,
      scrolledUnderElevation: 0,
      systemOverlayStyle: const SystemUiOverlayStyle(
        statusBarColor: _brandNavy,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
          color: scheme.onSurface, borderRadius: BorderRadius.circular(6)),
      textStyle:
          TextStyle(color: scheme.surface, fontFamily: 'MiSans', fontSize: 12),
    ),
    dataTableTheme: DataTableThemeData(
      headingRowColor: WidgetStatePropertyAll(
          scheme.surfaceContainerLow.withValues(alpha: .55)),
      headingTextStyle: TextStyle(
          fontFamily: 'MiSans',
          fontWeight: FontWeight.w600,
          fontSize: 12,
          color: scheme.onSurfaceVariant),
      dataTextStyle: TextStyle(
          fontFamily: 'MiSans',
          fontSize: 13,
          color: scheme.onSurface,
          fontFeatures: const [FontFeature.tabularFigures()]),
      dividerThickness: .7,
    ),
    cardTheme: CardThemeData(
      color: scheme.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      elevation: 3,
    ),
    chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        side: BorderSide(color: scheme.outlineVariant),
        selectedColor: scheme.primaryContainer,
        backgroundColor: scheme.surface),
    listTileTheme: ListTileThemeData(
        iconColor: scheme.onSurfaceVariant,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9))),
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
      backgroundColor: Colors.transparent,
      elevation: 0,
      indicatorColor: scheme.primary.withValues(alpha: .13),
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
  List<WatchStock> get watch => bound
      ? (chain?.broker?.stocks ?? const [])
      : (account?.stocks ?? const []);
  String? active;
  bool accountLoadFailed = false, savingAccount = false, showResearch = false;
  WatchView watchView = WatchView.watchlist;
  final stockOrders = <WatchView, _SortChoice>{};
  final stockQuoteOrders = <WatchView, _StockQuoteOrder>{};
  final ledgerOrders = <_LedgerTableId, _SortChoice>{};
  String? sectorFilter;
  String discoverySector = 'PCB';
  final feed = MarketFeed();
  Map<String, List<SectorStock>> get catalog => feed.catalog;
  Iterable<SectorStock> get sectorStocks =>
      catalog.values.expand((list) => list);
  final signals = <String, List<SectorSignal>>{};
  final signalDates = <String, String?>{};
  final screening = <String>{};
  final screenErrors = <String>{};
  final screenSockets = <WebSocketChannel>{};

  String indexMarket = 'CN';
  String? focusIndex;
  String? previewSymbol;
  List<String> get feedErrors => feed.errors;
  Set<String> get subscribedSymbols => {
        if (deskIndex == 0) ..._benchmarks[indexMarket]!,
        for (final stock in watch) stock.symbol,
        if (active != null) active!,
        if (deskIndex == 0 && watchView != WatchView.watchlist)
          for (final stock in catalog[discoverySector] ?? const <SectorStock>[])
            stock.symbol,
      };
  Map<String, Map<String, dynamic>> get quotes => feed.quotes;
  Map<String, List<double>> get trace => feed.trace;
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
  int deskIndex = 0;
  bool get showMoney => deskIndex == 2;
  bool get showLedger => deskIndex == 3;
  bool get showAudit => deskIndex == 4;
  bool chainBusy = false;
  String chainError = '';
  List<LedgerAccount> ledgerAccounts = const [];
  String? ledgerAccountId;
  LedgerSnapshot? ledgerSnapshot;
  LedgerMerged? ledgerMerged;
  LedgerImportResult? ledgerImportResult;
  int ledgerImportNew = 0;
  String ledgerError = '', ledgerNotice = '';
  bool ledgerBusy = false, ledgerSavingFee = false, ledgerImporting = false;
  bool ledgerMergedView = false;
  LedgerRowsView ledgerRowsView = LedgerRowsView.fills;
  LedgerImportFormat ledgerImportFormat = LedgerImportFormat.csv;
  final ledgerImportController = TextEditingController();
  final ledgerFeeController = TextEditingController();
  final ledgerImportDrafts = <String, String>{};
  final ledgerScheduleDrafts = <String, bool>{};
  final ledgerFeeDrafts = <String, String>{};
  final ledgerFeeForm = GlobalKey<FormState>();
  bool get bound => chain?.bound == true;

  /// Bound users trade inside their server-side brokerage account; everyone
  /// else keeps the local book, addressed by its own id.
  String get moneyAccount => bound || session != null
      ? (chain?.broker?.id ?? brokerId ?? '')
      : (account?.id ?? 'default');
  ChainApi chainApi() =>
      ChainApi(moneyHttp, base: base, viewer: viewer, token: session);
  AppLocalizations get l => AppLocalizations.of(context)!;

  /// Mutates state and schedules a rebuild. Part-file extensions on [_Desk]
  /// use this instead of [setState], which is `@protected` and otherwise
  /// trips the analyzer outside the class body.
  void updateState(VoidCallback fn) => setState(fn);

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
    if (widget.connectOnStart &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.macOS) {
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
        final frame = TickFrame.parse(event);
        if (frame == null) return;
        final subscribed = subscribedSymbols;
        setState(() => feed.apply(frame, subscribed));
        if (frame.catalog != null) subscribe();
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
    feed.retain(symbols);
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

  void notice(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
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
    if (deskIndex == index) return;
    setState(() => deskIndex = index);
    subscribe();
    if (showMoney) {
      unawaited(viewer.isEmpty ? restoreChain() : refreshChain());
    } else if (showLedger) {
      unawaited(loadLedger());
    } else {
      ensureScreen();
    }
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
    if (deskIndex == 0 &&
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
    ledgerImportController.dispose();
    ledgerFeeController.dispose();
    scroll.dispose();
    super.dispose();
  }

  Widget _languageMenu() => PopupMenuButton<String>(
      tooltip: l.language,
      icon: const Icon(Icons.language),
      onSelected: widget.onLanguage,
      itemBuilder: (context) => [
            CheckedPopupMenuItem(
                value: 'en',
                checked: Localizations.localeOf(context).languageCode == 'en',
                child: Text(l.english)),
            CheckedPopupMenuItem(
                value: 'zh',
                checked: Localizations.localeOf(context).languageCode == 'zh',
                child: Text(l.chinese)),
          ]);

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 850;
    final desktop = width >= 1080;

    final title = '${l.productName} / ${l.workspace}';
    final page = showAudit
        ? EodAuditWorkspace(
            key: ValueKey('eod-$viewer-$session'),
            repository: EodAuditRepository(chainApi()),
            onSignIn: () => unawaited(bindAccount()),
          )
        : showLedger
            ? ledgerPage(wide)
            : showMoney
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
                                    style: TextStyle(
                                        color: colors.onErrorContainer)),
                              ),
                            ),
                            if (chain != null)
                              IconButton(
                                tooltip: MaterialLocalizations.of(context)
                                    .closeButtonLabel,
                                onPressed: () =>
                                    setState(() => chainError = ''),
                                icon: Icon(Icons.close,
                                    color: colors.onErrorContainer),
                              ),
                          ]),
                        ),
                      ),
                    Expanded(child: moneyPage(wide)),
                  ])
                : workspace();
    return Scaffold(
      key: scaffold,
      endDrawer: _researchDrawer(width, wide),
      drawerScrimColor: colors.scrim.withValues(alpha: wide ? .22 : .54),
      onEndDrawerChanged: _researchDrawerChanged,
      appBar: desktop
          ? null
          : AppBar(
              backgroundColor: Colors.transparent,
              flexibleSpace: GlassSurface(
                  base: colors.surface,
                  accent: colors.primary,
                  radius: 0,
                  child: const SizedBox.expand()),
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
                _languageMenu(),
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
                        semanticLabel: connected ? l.connected : l.disconnected,
                      ),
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
      body: SafeArea(child: desktop ? _desktopShell(page) : page),
      bottomNavigationBar: desktop
          ? null
          : GlassSurface(
              base: colors.surface,
              accent: colors.primary,
              radius: 0,
              child: NavigationBar(
                selectedIndex: deskIndex,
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
                  NavigationDestination(
                      icon: const Icon(Icons.receipt_long_outlined),
                      label: l.ledgerTab),
                  NavigationDestination(
                      icon: const Icon(Icons.fact_check_outlined),
                      label: l.eodAuditTab),
                ],
              )),
    );
  }
}
