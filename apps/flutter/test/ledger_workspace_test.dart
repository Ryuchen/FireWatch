import 'dart:async';
import 'dart:convert';

import 'package:firewatch/main.dart';
// Keep the bundled Material API compatible with Flutter 3.22+.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class FakeLedgerClient extends http.BaseClient {
  final Map<String, List<http.Response>> responses = {};
  final Map<String, Completer<http.Response>> pending = {};
  final List<http.Request> requests = [];

  void respond(String key, String body, {int status = 200}) {
    responses
        .putIfAbsent(key, () => [])
        .add(http.Response.bytes(utf8.encode(body), status));
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final key = '${request.method} ${request.url.path}';
    if (request is http.Request) requests.add(request);
    final waiter = pending[key];
    if (waiter != null) {
      final response = await waiter.future;
      pending.remove(key);
      return http.StreamedResponse(
          Stream.value(response.bodyBytes), response.statusCode,
          headers: response.headers);
    }
    final queue = responses[key];
    if (queue == null) {
      return http.StreamedResponse(
          Stream.value(utf8.encode('{"detail":"Unexpected $key"}')), 400);
    }
    final response = queue.length > 1 ? queue.removeAt(0) : queue.single;
    return http.StreamedResponse(
        Stream.value(response.bodyBytes), response.statusCode,
        headers: response.headers);
  }
}

const session = '''{
  "user":{"id":"user-1","username":"researcher"},
  "accounts":[
    {"id":"acct-1","name":"Desktop account","broker":"First Securities"},
    {"id":"acct-2","name":"Second account","broker":"Second Securities"}
  ]
}''';

Map<String, dynamic> snapshot({bool empty = false, int cash = 99498}) => {
      'account': 'acct-1',
      'fills': empty
          ? []
          : [
              {
                'id': 1,
                'request': '11111111-1111-4111-8111-111111111111',
                'order_id': 'order-1',
                'source': 'statement',
                'currency': 'CNY',
                'symbol': 'sh600000',
                'side': 'buy',
                'quantity': 100,
                'price': '10.0500',
                'amount': 100500,
                'commission': 25,
                'stamp': 0,
                'transfer': 2,
                'min_topup': 475,
                'fee': 502,
                'realized': 0,
                'filled_at': '2026-12-12T01:00:00+00:00',
                'note': 'opening lot',
              }
            ],
      'cash_flows': empty
          ? []
          : [
              {
                'id': 2,
                'request': '22222222-2222-4222-8222-222222222222',
                'kind': 'deposit',
                'currency': 'CNY',
                'delta': 200000,
                'balance': 99498,
                'created_at': '2026-12-12T00:30:00+00:00',
                'source': 'statement',
              }
            ],
      'positions': empty
          ? {}
          : {
              'sh600000': {'currency': 'CNY', 'quantity': 100, 'basis': 101002}
            },
      'totals': empty
          ? {}
          : {
              'CNY': {'cash': cash, 'realized': -123, 'fees': 502}
            },
    };

const merged = '''{
  "currency":"CNY",
  "fills":[],
  "cash_flows":[],
  "total_cash":-80120,
  "realized_pnl":-30120,
  "fee_total":120,
  "effective_buy_bps":8.3,
  "effective_sell_bps":12.35,
  "round_trip_bps":10
}''';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<FakeLedgerClient> openLedger(WidgetTester tester,
      {bool empty = false}) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final client = FakeLedgerClient();
    client.respond('GET /api/identity/session', session);
    client.respond(
        'GET /api/ledger/acct-1', jsonEncode(snapshot(empty: empty)));
    client.respond('GET /api/ledger/acct-1/merged', merged);
    client.respond('GET /api/ledger/acct-2', jsonEncode(snapshot(empty: true)));
    await tester.pumpWidget(App(connectOnStart: false, moneyClient: client));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ledger'));
    await tester.pumpAndSettle();
    return client;
  }

  testWidgets('loads account snapshot, responsive tables, and merged CNY rates',
      (tester) async {
    await openLedger(tester);
    expect(find.text('Desktop account'), findsOneWidget);
    expect(find.text('First Securities'), findsOneWidget);
    expect(find.text('¥994.98'), findsOneWidget);
    expect(find.text('-¥1.23'), findsOneWidget);
    expect(find.text('10.0500'), findsOneWidget);
    expect(find.text('¥1,005.00'), findsOneWidget);

    await tester.tap(find.text('Holdings'));
    await tester.pumpAndSettle();
    expect(find.text('600000.SH'), findsOneWidget);
    expect(find.text('¥1,010.02'), findsOneWidget);
    await tester.tap(find.text('Cash flows'));
    await tester.pumpAndSettle();
    expect(find.text('Deposit'), findsOneWidget);
    expect(find.text('+¥2,000.00'), findsOneWidget);

    await tester.tap(find.text('Merged CNY'));
    await tester.pumpAndSettle();
    expect(find.text('-¥801.20'), findsOneWidget);
    expect(find.text('-¥301.20'), findsOneWidget);
    expect(find.text('¥1.20'), findsOneWidget);
    expect(find.text('8.30 bps'), findsOneWidget);
    expect(find.text('12.35 bps'), findsOneWidget);
    expect(find.text('10.00 bps'), findsOneWidget);
    expect(find.text('No fills in this view.'), findsOneWidget);
  });

  testWidgets(
      'import prevents duplicates and shows success, replay, and conflicts',
      (tester) async {
    final client = await openLedger(tester, empty: true);
    const record = '{"request_id":"11111111-1111-4111-8111-111111111111",'
        '"symbol":"sh600000","side":"buy","quantity":100,"price":"10.0500"}';
    final input = '[$record]';
    final post = 'POST /api/ledger/acct-1/import';

    await tester.tap(find.text('Import records'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('JSON'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('ledger-import-input')), input);
    final delayed = Completer<http.Response>();
    client.pending[post] = delayed;
    await tester.tap(find.byKey(const Key('ledger-import-submit')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('ledger-import-submit')),
        warnIfMissed: false);
    await tester.pump();
    expect(
        client.requests
            .where((request) => request.url.path.endsWith('/import')),
        hasLength(1));
    delayed.complete(http.Response.bytes(
        utf8.encode(jsonEncode({
          'imported': 1,
          'skipped': 0,
          'conflicts': [],
          'snapshot': snapshot()
        })),
        201));
    await tester.pumpAndSettle();
    expect(find.text('Imported 1 record · 1 new.'), findsOneWidget);

    await tester.tap(find.text('Import records'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<TextField>(find.byKey(const Key('ledger-import-input')))
            .controller!
            .text,
        input);
    client.respond(
        post,
        jsonEncode({
          'imported': 1,
          'skipped': 0,
          'conflicts': [],
          'snapshot': snapshot()
        }),
        status: 201);
    await tester.tap(find.byKey(const Key('ledger-import-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Replay accepted · no new rows.'), findsOneWidget);

    await tester.tap(find.text('Import records'));
    await tester.pumpAndSettle();
    client.responses[post] = [];
    client.respond(
        post,
        jsonEncode({
          'imported': 0,
          'skipped': 0,
          'conflicts': [
            {
              'request_id': '11111111-1111-4111-8111-111111111111',
              'reason': '此流水号已用于其他操作'
            }
          ],
          'snapshot': snapshot(),
        }),
        status: 201);
    await tester.tap(find.byKey(const Key('ledger-import-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Import conflicts'), findsOneWidget);
    expect(find.textContaining('此流水号已用于其他操作'), findsOneWidget);
  });

  testWidgets('opt-in commission rule is saved with the transfer fee', (tester) async {
    final client = await openLedger(tester);
    final option = find.byType(CheckboxListTile);
    await tester.ensureVisible(option);
    await tester.tap(option);
    await tester.enterText(find.byKey(const Key('ledger-fee-input')), '0.02');
    client.respond('PUT /api/ledger/acct-1/fees', '{"transfer_fee_cents":2,"cny_buy_schedule":true}');
    await tester.tap(find.text('Save transfer fee'));
    await tester.pumpAndSettle();
    expect(jsonDecode(client.requests.last.body), {'transfer_fee_cents': 2, 'cny_buy_schedule': true});
  });

  testWidgets('fee drafts survive refresh and navigation and save exact cents',
      (tester) async {
    final client = await openLedger(tester);
    final fee = find.byKey(const Key('ledger-fee-input'));
    await tester.enterText(fee, '12.34');
    await tester.tap(find.byTooltip('Refresh ledger'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextFormField>(fee).controller!.text, '12.34');

    await tester.tap(find.text('Paper trading'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ledger'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextFormField>(fee).controller!.text, '12.34');
    client.respond(
        'PUT /api/ledger/acct-1/fees', '{"transfer_fee_cents":1234}');
    await tester.tap(find.text('Save transfer fee'));
    await tester.pumpAndSettle();
    final request = client.requests.last;
    expect(request.method, 'PUT');
    expect(jsonDecode(request.body), {'transfer_fee_cents': 1234});
    expect(find.text('Transfer fee saved: ¥12.34 per fill.'), findsOneWidget);

    await tester.enterText(fee, '10000.01');
    await tester.tap(find.text('Save transfer fee'));
    await tester.pumpAndSettle();
    expect(find.text('Enter 0 to 10,000.00 with at most two decimals.'),
        findsOneWidget);
    expect(client.requests.where((request) => request.method == 'PUT'),
        hasLength(1));
  });

  testWidgets('switches accounts without mixing drafts and stays usable at compact sizes',
      (tester) async {
    await openLedger(tester);
    final fee = find.byKey(const Key('ledger-fee-input'));
    await tester.enterText(fee, '12.34');
    await tester.tap(find.text('Desktop account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Second account').last);
    await tester.pumpAndSettle();
    expect(tester.widget<TextFormField>(fee).controller!.text, isEmpty);
    await tester.enterText(fee, '3.21');
    await tester.tap(find.text('Second account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Desktop account').last);
    await tester.pumpAndSettle();
    expect(tester.widget<TextFormField>(fee).controller!.text, '12.34');

    await tester.binding.setSurfaceSize(const Size(390, 844));
    tester.binding.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.binding.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(find.text('Brokerage ledger'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows validation, empty, and retryable API error states',
      (tester) async {
    final client = await openLedger(tester, empty: true);
    expect(find.text('No ledger data yet.'), findsOneWidget);
    expect(find.text('No fills in this view.'), findsOneWidget);
    await tester.tap(find.text('Import records'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('JSON'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('ledger-import-input')),
        '[{"request_id":"x","symbol":"sh600000","side":"buy","quantity":100,"price":10.05}]');
    await tester.tap(find.byKey(const Key('ledger-import-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Use decimal strings for prices and cash amounts.'),
        findsOneWidget);
    expect(
        client.requests
            .where((request) => request.url.path.endsWith('/import')),
        isEmpty);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    client.responses['GET /api/ledger/acct-1'] = [
      http.Response.bytes(utf8.encode('{"detail":"Ledger unavailable"}'), 503)
    ];
    await tester.tap(find.byTooltip('Refresh ledger'));
    await tester.pumpAndSettle();
    expect(find.text('Ledger unavailable'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
