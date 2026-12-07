import 'dart:convert';

import 'package:firewatch/accounts.dart';
import 'package:firewatch/main.dart';
// Keep the bundled Material API compatible with Flutter 3.22+.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Canned backend for the money chain: keyed by "METHOD /path", answers the
/// queued bodies in order and repeats the last one.
class FakeChainClient extends http.BaseClient {
  FakeChainClient(this.bodies);
  final Map<String, List<String>> bodies;
  final List<String> requests = [];
  final Map<String, String> sentBodies = {};
  final Map<String, String> queries = {};
  final Map<String, int> hits = {};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final key = '${request.method} ${request.url.path}';
    requests.add(key);
    queries[key] = request.url.query;
    if (request is http.Request) sentBodies[key] = request.body;
    final queue = bodies[key];
    if (queue == null) {
      return http.StreamedResponse(
          Stream.value(utf8.encode('{"detail":"未模拟的调用"}')), 400);
    }
    final seen = hits[key] ?? 0;
    hits[key] = seen + 1;
    return http.StreamedResponse(
        Stream.value(utf8.encode(queue[seen.clamp(0, queue.length - 1)])), 200);
  }
}

const anonymousSession = '{"user": null, "accounts": []}';
const unboundChain =
    '{"bound": false, "broker": null, "wallet": {"wallets": [], "items": [], "next": null}, '
    '"account": {"wallets": [], "positions": [], "fills": [], "next": null}}';
const uuidPattern =
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[0-9a-f]{4}-[0-9a-f]{12}$';

const held = <Map<String, dynamic>>[
  {'symbol': 'sz002815', 'currency': 'CNY', 'quantity': 100, 'basis': 126000}
];

Map<String, dynamic> chainDoc({
  required int walletCents,
  required int cashCents,
  List<Map<String, dynamic>> positions = const [],
  List<Map<String, dynamic>> fills = const [],
}) =>
    {
      'bound': true,
      'broker': {
        'id': 'acct-1',
        'name': '桌面账户',
        'broker': '中信证券',
        'buy_bps': 50,
        'sell_bps': 50,
        'minimum': 1000,
        'stocks': [
          {'symbol': 'sz002815', 'sector': '昇腾', 'name': '常山北明'}
        ],
      },
      'wallet': {
        'wallets': [
          {'currency': 'CNY', 'balance': walletCents, 'contributed': walletCents}
        ],
        'items': [
          {
            'id': 7,
            'currency': 'CNY',
            'route': 'to_account',
            'delta': -200000,
            'balance': walletCents - 200000
          }
        ],
        'next': null,
      },
      'account': {
        'wallets': [
          {'currency': 'CNY', 'initial': 0, 'cash': cashCents, 'realized': 0}
        ],
        'positions': positions,
        'fills': fills,
        'next': null,
      },
    };

String chainJson(Map<String, dynamic> doc) => jsonEncode(doc);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('amount parsing matches the backend money rule', () {
    expect(parseAmount('10.05'), 1005);
    expect(parseAmount(' 10 '), 1000);
    expect(parseAmount('10.005'), isNull);
    expect(parseAmount('-10'), isNull);
    expect(parseAmount('100000000001'), isNull);
  });

  test('money text groups thousands and keeps the sign', () {
    expect(moneyText(500000, 'CNY'), '¥5,000.00');
    expect(moneyText(-2050, 'CNY'), '-¥20.50');
    expect(moneyText(12345678900, 'USD'), '\$123,456,789.00');
    expect(currencyOf('0700.HK'), 'HKD');
    expect(currencyOf('sz002815'), 'CNY');
    expect(currencyOf('AAPL'), 'USD');
    expect(shortLabel('sz002815'), '002815.SZ');
  });

  test('commission mirrors bps with a minimum floor', () {
    expect(commissionCents(1000000, 50, 1000), 5000);
    expect(commissionCents(100000, 50, 1000), 1000);
    expect(commissionCents(100000, 0, 0), 0);
  });

  test('chain snapshot reads the backend document shape', () {
    final snapshot = ChainSnapshot.fromJson(chainDoc(
        walletCents: 500000,
        cashCents: 200000,
        positions: [
          {
            'symbol': 'sz002815',
            'currency': 'CNY',
            'quantity': 100,
            'basis': 1250000
          }
        ],
        fills: [
          {
            'id': 3,
            'currency': 'CNY',
            'symbol': 'sz002815',
            'side': 'buy',
            'quantity': 100,
            'price': '12.5',
            'fee': 1000,
            'amount': 125000,
            'realized': null,
            'filled_at': '2026-12-02T15:00:00+08:00',
            'note': '',
            'anchor': '',
          }
        ]));
    expect(snapshot.bound, isTrue);
    expect(snapshot.broker?.buyBps, 50);
    expect(snapshot.broker?.stocks.single.symbol, 'sz002815');
    expect(snapshot.wallets.single.balance, 500000);
    expect(snapshot.transfers.single.label('en'), 'Wallet to brokerage');
    expect(snapshot.transfers.single.label('zh'), '钱包 → 证券账户');
    expect(snapshot.cash.single.cash, 200000);
    expect(snapshot.positions.single.averageCost, 12500);
    expect(snapshot.fills.single.realized, isNull);
  });

  test('viewer identity is a uuid and survives binding to a user', () async {
    final first = await loadViewer();
    expect(RegExp(uuidPattern).hasMatch(first), isTrue);
    expect(await loadViewer(), first);
    await saveViewer('user:$first');
    expect(await loadViewer(), 'user:$first');
    await saveSession('token-1');
    expect(await loadSession(), 'token-1');
    await saveSession(null);
    expect(await loadSession(), isNull);
  });

  testWidgets('the money page walks bind → wallet → brokerage → trade',
      (tester) async {
    final client = FakeChainClient({
      'GET /api/identity/session': [anonymousSession],
      'GET /api/paper/chain': [
        chainJson(chainDoc(walletCents: 500000, cashCents: 200000)),
        chainJson(
            chainDoc(walletCents: 500000, cashCents: 124000, positions: held)),
        chainJson(
            chainDoc(walletCents: 800000, cashCents: 124000, positions: held)),
      ],
      'POST /api/paper/wallet': [
        chainJson(chainDoc(walletCents: 800000, cashCents: 124000)),
      ],
      'POST /api/paper/fills': [
        chainJson(chainDoc(walletCents: 500000, cashCents: 124000)),
      ],
    });

    await tester.pumpWidget(App(
        initialLocale: const Locale('en'),
        connectOnStart: false,
        moneyClient: client));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Paper trading'));
    await tester.pumpAndSettle();

    expect(find.text('Paper trading'), findsNWidgets(2));
    expect(find.text('Wallet'), findsOneWidget);
    expect(find.text('¥5,000.00'), findsNWidgets(2));

    // Trade step: order ticket → price → place order → POST /api/paper/fills.
    await tester.scrollUntilVisible(find.text('Simulated orders'), 300);
    await tester.ensureVisible(find.text('Simulated orders'));
    await tester.pumpAndSettle();
    expect(find.text('Brokerage cash'), findsOneWidget);
    expect(find.text('Simulated orders'), findsOneWidget);
    expect(find.text('Commission: 50.0 / 50.0 bps'), findsOneWidget);

    await tester.ensureVisible(find.text('¥2,000.00'));
    await tester.pumpAndSettle();
    expect(find.text('¥2,000.00'), findsOneWidget);

    final buyButton = find.widgetWithText(FilledButton, 'Buy');
    await tester.scrollUntilVisible(buyButton, 300);
    await tester.ensureVisible(buyButton);
    await tester.pumpAndSettle();
    await tester.tap(buyButton);
    await tester.pumpAndSettle();
    expect(find.text('Simulated order'), findsOneWidget);
    expect(find.textContaining('Available'), findsAtLeastNWidgets(1));
    final price = find.widgetWithText(TextFormField, 'Price');
    final confirm = find.widgetWithText(FilledButton, 'Record simulated fill');
    await tester.enterText(price, '50.00');
    await tester.pump();
    expect(find.text('Not enough cash; transfer from the wallet first.'),
        findsOneWidget);
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

    await tester.enterText(price, '12.50');
    await tester.pump();
    expect(find.text('桌面账户 · CNY'), findsOneWidget);
    expect(find.text('Value ¥1,250.00 · Fee ¥10.00'), findsOneWidget);
    await tester.tap(find.text('Record simulated fill'));
    await tester.pumpAndSettle();

    expect(client.requests, contains('POST /api/paper/fills'));
    final fill = jsonDecode(client.sentBodies['POST /api/paper/fills']!)
        as Map<String, dynamic>;
    expect(fill['symbol'], 'sz002815');
    expect(fill['side'], 'buy');
    expect(fill['quantity'], 100);
    expect(fill['price'], '12.50');
    expect(RegExp(uuidPattern).hasMatch(fill['request_id'] as String), isTrue);
    // The backend takes the account as a query parameter, not in the path.
    expect(client.queries['POST /api/paper/fills'], 'account=acct-1');
    expect(client.requests.last, 'GET /api/paper/chain');
    await tester.scrollUntilVisible(find.text('¥1,240.00'), 300);
    await tester.ensureVisible(find.text('¥1,240.00'));
    await tester.pumpAndSettle();
    expect(find.text('¥1,240.00'), findsOneWidget);
    final holding = find.text('¥12.60');
    await tester.scrollUntilVisible(holding, 300);
    await tester.ensureVisible(holding);
    await tester.pumpAndSettle();
    expect(holding, findsOneWidget);

    // Wallet step: top-up dialog → confirm → POST /api/paper/wallet.
    final topupButton = find.widgetWithText(TextButton, 'Top up wallet');
    await tester.scrollUntilVisible(topupButton, -300);
    await tester.ensureVisible(topupButton);
    await tester.pumpAndSettle();
    await tester.tap(topupButton);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextFormField, 'Amount'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextFormField, 'Amount'), '300.00');
    await tester.pumpAndSettle();
    expect(find.text('¥300.00'), findsOneWidget);
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();

    expect(client.requests, contains('POST /api/paper/wallet'));
    final topup = jsonDecode(client.sentBodies['POST /api/paper/wallet']!)
        as Map<String, dynamic>;
    expect(topup['direction'], 'topup');
    expect(topup['currency'], 'CNY');
    expect(topup['amount'], '300.00');
    expect(RegExp(uuidPattern).hasMatch(topup['request_id'] as String), isTrue);
    expect(client.queries['POST /api/paper/wallet'], 'account=acct-1');
    expect(client.requests.last, 'GET /api/paper/chain');
    final balance = find.text('¥8,000.00');
    await tester.scrollUntilVisible(balance.first, -300);
    await tester.ensureVisible(balance.first);
    await tester.pumpAndSettle();
    expect(balance, findsNWidgets(2));
  });

  testWidgets('an anonymous viewer can bind an account and keeps the session',
      (tester) async {
    final client = FakeChainClient({
      'GET /api/identity/session': [
        '{"user": {"id": "uid-1", "username": "ryu"}, "accounts": [{"id": "acct-1"}]}',
      ],
      'POST /api/identity/register': [
        '{"ok": true, "session": "sess-1"}',
      ],
      'GET /api/paper/chain': [
        unboundChain,
        chainJson(chainDoc(walletCents: 100000, cashCents: 100000)),
      ],
    });

    await tester.pumpWidget(App(
        initialLocale: const Locale('en'),
        connectOnStart: false,
        moneyClient: client));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paper trading'));
    await tester.pumpAndSettle();

    expect(find.text('Create account'), findsOneWidget);
    await tester.tap(find.text('Create account'));
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextFormField, 'Username'), 'ryu');
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Password'), 'hunter2pass');
    await tester.enterText(find.widgetWithText(TextFormField, 'Broker'), '中信证券');
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();

    expect(client.requests, contains('POST /api/identity/register'));
    expect(client.requests.last, 'GET /api/paper/chain');
    expect(client.queries['GET /api/paper/chain'], contains('account=acct-1'));
    expect(find.text('Sign out'), findsOneWidget);
    expect(
        find.text(
            'ryu is signed in. Simulated balances and fills are saved to this account.'),
        findsAtLeastNWidgets(1));
    expect(await loadSession(), 'sess-1');
    expect(await loadViewer(), isNotEmpty);
  });
  testWidgets(
      'holds the chosen sort across a ledger refresh without changing source order',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1360, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Map<String, dynamic> holding(String symbol, int quantity) => {
          'symbol': symbol,
          'currency': 'USD',
          'quantity': quantity,
          'basis': 1250 * quantity,
        };
    Map<String, dynamic> fill(String symbol, int id, String time) => {
          'id': id,
          'symbol': symbol,
          'currency': 'USD',
          'side': 'sell',
          'quantity': id == 1 ? 2 : 10,
          'price': id == 1 ? '2.51' : '10.70',
          'fee': 0,
          'amount': 1000,
          'realized': id == 1 ? null : 15,
          'filled_at': time,
        };

    List<Map<String, dynamic>> fills = [
      fill('CLOSE', 1, '2026-12-01T22:00:00+08:00'),
      fill('EARLY', 2, '2026-12-01T15:00:00+00:00'),
      fill('UNSTAMPED', 3, ''),
    ];
    String doc(int changed) => chainJson(chainDoc(
          walletCents: 500000,
          cashCents: 200000,
          positions: [
            holding('FIRST', 9),
            holding('SECOND', changed),
            holding('THIRD', 90)
          ],
          fills: fills,
        ));
    final client = FakeChainClient({
      'GET /api/identity/session': [anonymousSession],
      'GET /api/paper/chain': [doc(10), doc(1)],
    });
    await tester.pumpWidget(App(connectOnStart: false, moneyClient: client));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paper trading'));
    await tester.pumpAndSettle();

    void order(List<String> labels) {
      final ys = labels
          .map((label) => tester.getTopLeft(find.text(label)).dy)
          .toList();
      expect(ys, orderedEquals([...ys]..sort()));
      expect(ys.toSet(), hasLength(labels.length));
    }

    order(['FIRST', 'SECOND', 'THIRD']);
    await tester.tap(find.text('Quantity'));
    await tester.pumpAndSettle();
    order(['THIRD', 'SECOND', 'FIRST']);
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    order(['THIRD', 'FIRST', 'SECOND']);
    await tester.tap(find.text('Quantity'));
    await tester.pumpAndSettle();
    order(['SECOND', 'FIRST', 'THIRD']);
    await tester.tap(find.text('Quantity'));
    await tester.pumpAndSettle();
    order(['FIRST', 'SECOND', 'THIRD']);

    final recent = find.text('Recent fills (3)');
    await tester.scrollUntilVisible(recent, 250);
    await tester.ensureVisible(recent);
    await tester.pumpAndSettle();
    await tester.tap(recent);
    await tester.pumpAndSettle();
    final timeHeader = find.text('Local time');
    await tester.ensureVisible(timeHeader);
    await tester.pumpAndSettle();
    await tester.tap(timeHeader);
    await tester.pumpAndSettle();
    order(['EARLY', 'CLOSE', 'UNSTAMPED']);
    await tester.tap(find.text('Local time'));
    await tester.pumpAndSettle();
    order(['CLOSE', 'EARLY', 'UNSTAMPED']);
    await tester.tap(find.text('Price'));
    await tester.pumpAndSettle();
    order(['EARLY', 'UNSTAMPED', 'CLOSE']);
    expect(
        client.requests.every((request) => request.startsWith('GET ')), isTrue);
  });
}
