import 'package:firewatch/main.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('normalizes mainland aliases without changing US or HK codes', () {
    expect(normalSymbol(' 002815.SZ '), 'sz002815');
    expect(normalSymbol('SZ002815'), 'sz002815');
    expect(normalSymbol('600839.SS'), 'sh600839');
    expect(normalSymbol('600839'), 'sh600839');
    expect(normalSymbol('0700.hk'), '0700.HK');
    expect(watchSymbol('700.hk'), '0700.HK');
    expect(watchSymbol('920001'), 'bj920001');
    expect(watchSymbol('510300'), 'sh510300');
    expect(watchSymbol('159915.SZ'), 'sz159915');
    expect(watchSymbol('SZ600839'), isNull);
    expect(normalSymbol('aapl'), 'AAPL');
  });
  test('uses local websocket defaults and two separate endpoints', () {
    expect(socketUri('ticks').scheme, 'ws');
    expect(socketUri('ticks').path, '/ws/ticks');
    expect(socketUri('ticks').hasQuery, isFalse);
    expect(socketUri('ticks').hasFragment, isFalse);
    expect(socketUri('chat').path, '/ws/chat');
  });
  testWidgets(
      'defaults to English and localizes the workbench without replacing the desk',
      (tester) async {
    tester.binding.platformDispatcher.localeTestValue =
        const Locale('zh', 'CN');
    addTearDown(tester.binding.platformDispatcher.clearLocaleTestValue);
    await tester.pumpWidget(const App(connectOnStart: false));
    await tester.pumpAndSettle();
    expect(find.text('Firewatcher / AI Stock Research'), findsOneWidget);
    expect(find.text('Watchlist'), findsOneWidget);
    await tester.tap(find.byTooltip('Language'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, '简体中文'));
    await tester.pumpAndSettle();
    expect(find.text('吹哨人 / AI 选股工作台'), findsOneWidget);
    expect(find.text('自选列表'), findsOneWidget);
  });

  testWidgets('loads Simplified Chinese directly from the saved locale',
      (tester) async {
    await tester.pumpWidget(
        const App(initialLocale: Locale('zh'), connectOnStart: false));
    await tester.pumpAndSettle();
    expect(find.text('吹哨人 / AI 选股工作台'), findsOneWidget);
    await tester.tap(find.text('研究'));
    await tester.pumpAndSettle();
    expect(find.text('用自然语言研究股票'), findsOneWidget);
  });

  testWidgets('isolates watchlists and restores the active account on restart',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1360, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const app = App(connectOnStart: false);
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('New account'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Long-term');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('No stocks in this account'), findsOneWidget);
    expect(find.text('002815.SZ'), findsNothing);

    await tester.tap(find.text('Add symbol'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '700.hk');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(find.text('0700.HK'), findsOneWidget);

    await tester.tap(find.text('My research'));
    await tester.pumpAndSettle();
    expect(find.text('0700.HK'), findsNothing);
    expect(find.text('002815.SZ'), findsOneWidget);
    await tester.tap(find.text('Long-term'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    expect(find.text('0700.HK'), findsOneWidget);
    expect(find.text('002815.SZ'), findsNothing);
    await tester.tap(find.byTooltip('Stock options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.text('No stocks in this account'), findsOneWidget);
  });

  testWidgets('keeps account forms usable in a compact layout with large text',
      (tester) async {
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.textScaleFactorTestValue = 2;
    addTearDown(dispatcher.clearTextScaleFactorTestValue);
    await tester.binding.setSurfaceSize(const Size(375, 812));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
        const App(initialLocale: Locale('zh'), connectOnStart: false));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('新建账户'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '长期跟踪');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('长期跟踪'), findsOneWidget);
    await tester.binding.setSurfaceSize(const Size(667, 375));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets('uses the same watchlist sort on desktop and compact layouts',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1360, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const App(connectOnStart: false));
    await tester.pumpAndSettle();

    void order(List<String> values) {
      final positions = values
          .map((value) => tester.getTopLeft(find.text(value)).dy)
          .toList();
      expect(positions, orderedEquals([...positions]..sort()));
      expect(positions.toSet(), hasLength(values.length));
    }

    order(['002815.SZ', '002077.SZ', '000158.SZ', '002463.SZ']);
    await tester.tap(find.byTooltip('Sort'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ticker'));
    await tester.pumpAndSettle();
    order(['000158.SZ', '002077.SZ', '002463.SZ', '002815.SZ']);

    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpAndSettle();
    expect(find.text('Ticker · Ascending'), findsOneWidget);
    await tester.tap(find.text('Ticker · Ascending'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ticker · Ascending').last);
    await tester.pumpAndSettle();
    order(['002815.SZ', '002463.SZ', '002077.SZ', '000158.SZ']);
    await tester.tap(find.text('Ticker · Descending'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Original order'));
    await tester.pumpAndSettle();
    order(['002815.SZ', '002077.SZ', '000158.SZ', '002463.SZ']);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'research opens at the side and restores the stock trigger and draft',
      (tester) async {
    tester.view.physicalSize = const Size(1360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const App(connectOnStart: false));
    await tester.pumpAndSettle();
    final stock = find.text('002463.SZ');
    final drawer = find.byType(Drawer);
    final input = find.descendant(of: drawer, matching: find.byType(TextField));

    await tester.tap(stock);
    await tester.pumpAndSettle();
    expect(drawer, findsOneWidget);
    expect(find.text('Watchlist'), findsOneWidget);
    expect(
        find.descendant(of: drawer, matching: find.textContaining('002463.SZ')),
        findsOneWidget);
    await tester.enterText(input, 'Draft survives closing the drawer');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(drawer, findsOneWidget);
    expect(tester.widget<TextField>(input).controller?.text,
        'Draft survives closing the drawer');
    expect(
        find.descendant(of: drawer, matching: find.textContaining('002463.SZ')),
        findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);
    expect(stock, findsOneWidget);
  });

  testWidgets('a compact research drawer closes by its button or backdrop',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const App(connectOnStart: false));
    await tester.pumpAndSettle();
    final drawer = find.byType(Drawer);
    final entry = find.text('Research');

    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(drawer, findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(drawer, findsOneWidget);
    await tester.tapAt(const Offset(4, 420));
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);
    expect(find.text('Watchlist'), findsOneWidget);
  });

  testWidgets(
      'desktop overview switches benchmark groups without losing watchlist or native navigation',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 940);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
        const App(initialLocale: Locale('zh'), connectOnStart: false));
    await tester.pumpAndSettle();
    expect(find.text('市场观测台'), findsNWidgets(2));
    expect(find.text('000300.SH'), findsOneWidget);
    expect(find.text('日 K 线'), findsOneWidget);
    expect(find.text('财务指标'), findsOneWidget);
    await tester.tap(find.text('000300.SH'));
    await tester.pumpAndSettle();
    expect(find.textContaining('·  000300.SH'), findsOneWidget);
    await tester.tap(find.text('美股'));
    await tester.pumpAndSettle();
    expect(find.text('IXIC'), findsOneWidget);
    expect(find.textContaining('000300.SH'), findsNothing);
    expect(find.text('002815.SZ'), findsOneWidget);
    await tester.tap(find.text('研究空间'));
    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('IXIC'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('market switcher fits the smallest desktop at both locales',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    for (final locale in const [Locale('en'), Locale('zh')]) {
      await tester.pumpWidget(App(
          key: ValueKey(locale), initialLocale: locale, connectOnStart: false));
      await tester.pumpAndSettle();
      expect(find.text('000300.SH'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  test('defaults the backend URL to the loopback dev server', () {
    expect(base, 'http://127.0.0.1:8765');
  });
}
