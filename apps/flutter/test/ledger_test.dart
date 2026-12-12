import 'dart:convert';

import 'package:firewatch/accounts.dart';
import 'package:firewatch/ledger.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, dynamic> fillJson(
        {String request = 'fill-1', String price = '10.0500'}) =>
    {
      'id': 1,
      'request': request,
      'order_id': 'order-1',
      'source': 'statement',
      'currency': 'CNY',
      'symbol': 'sh600000',
      'side': 'buy',
      'quantity': 100,
      'price': price,
      'amount': 100500,
      'commission': 25,
      'stamp': 0,
      'transfer': 2,
      'min_topup': 475,
      'fee': 502,
      'realized': 0,
      'filled_at': '2026-12-12T01:00:00+00:00',
      'note': 'opening, lot',
    };

Map<String, dynamic> cashJson() => {
      'id': 2,
      'request': 'cash-1',
      'kind': 'deposit',
      'currency': 'CNY',
      'delta': 200000,
      'balance': 99498,
      'created_at': '2026-12-12T00:30:00+00:00',
      'source': 'statement',
    };

Map<String, dynamic> snapshotJson() => {
      'account': 'acct-1',
      'fills': [fillJson()],
      'cash_flows': [cashJson()],
      'positions': {
        'sh600000': {
          'currency': 'CNY',
          'quantity': 100,
          'basis': 101002,
        }
      },
      'totals': {
        'CNY': {'cash': 99498, 'realized': -123, 'fees': 502}
      },
    };

void main() {
  group('exact ledger values', () {
    test(
        'formats cents with integer arithmetic including large and negative values',
        () {
      expect(formatLedgerMoney(100500, 'CNY'), '¥1,005.00');
      expect(formatLedgerMoney(-123, 'CNY'), '-¥1.23');
      expect(
          formatLedgerMoney(123456789012345, 'USD'), r'$1,234,567,890,123.45');
      expect(formatLedgerMoney(1, 'HKD'), r'HK$0.01');
    });

    test('parses transfer fee input without floating point', () {
      expect(parseLedgerFeeCents('0'), 0);
      expect(parseLedgerFeeCents(' 10,000.00 '), 1000000);
      expect(parseLedgerFeeCents('0.01'), 1);
      expect(parseLedgerFeeCents('9999.999'), isNull);
      expect(parseLedgerFeeCents('10000.01'), isNull);
      expect(parseLedgerFeeCents('-1'), isNull);
      expect(parseLedgerFeeCents('1e2'), isNull);
    });

    test('formats backend bps as decimal text without arithmetic', () {
      expect(formatLedgerBps(8), '8.00');
      expect(formatLedgerBps(8.3), '8.30');
      expect(formatLedgerBps('8.35'), '8.35');
      expect(formatLedgerBps('0'), '0.00');
    });
  });

  group('contract models', () {
    test('reads every account snapshot field and keyed positions and totals',
        () {
      final snapshot = LedgerSnapshot.fromJson(snapshotJson());
      expect(snapshot.account, 'acct-1');
      expect(snapshot.fills.single.request, 'fill-1');
      expect(snapshot.fills.single.price, '10.0500');
      expect(snapshot.fills.single.commission, 25);
      expect(snapshot.fills.single.minTopup, 475);
      expect(snapshot.fills.single.note, 'opening, lot');
      expect(snapshot.cashFlows.single.kind, 'deposit');
      expect(snapshot.cashFlows.single.balance, 99498);
      expect(snapshot.positions.single.symbol, 'sh600000');
      expect(snapshot.positions.single.basis, 101002);
      expect(snapshot.totals.single.currency, 'CNY');
      expect(snapshot.totals.single.realized, -123);
    });

    test('accepts the backend numeric price representation without arithmetic', () {
      final document = snapshotJson();
      document['fills'] = [fillJson(price: '10.05')..['price'] = 10.05];
      final snapshot = LedgerSnapshot.fromJson(document);
      expect(snapshot.fills.single.price, '10.05');
    });

    test('reads merged effective rates and exact cent totals', () {
      final merged = LedgerMerged.fromJson({
        'currency': 'CNY',
        'fills': [fillJson()],
        'cash_flows': [cashJson()],
        'total_cash': -80120,
        'realized_pnl': -30120,
        'fee_total': 120,
        'effective_buy_bps': 8.3,
        'effective_sell_bps': 12.35,
        'round_trip_bps': 10,
      });
      expect(merged.totalCash, -80120);
      expect(merged.realizedPnl, -30120);
      expect(merged.feeTotal, 120);
      expect(merged.effectiveBuyBps, '8.30');
      expect(merged.effectiveSellBps, '12.35');
      expect(merged.roundTripBps, '10.00');
    });
  });

  group('import parsing', () {
    test('parses quoted CSV and preserves decimal strings and notes', () {
      const id1 = '11111111-1111-4111-8111-111111111111';
      const id2 = '22222222-2222-4222-8222-222222222222';
      final records = parseLedgerImport(
        'request_id,kind,symbol,side,quantity,price,currency,amount,note\n'
        '$id1,fill,sh600000,buy,100,10.0500,,,"opening, lot"\n'
        '$id2,deposit,,,,,CNY,2000.00,\n',
        LedgerImportFormat.csv,
      );
      expect(records, hasLength(2));
      expect(records.first['price'], '10.0500');
      expect(records.first['quantity'], 100);
      expect(records.first['note'], 'opening, lot');
      expect(records.first.containsKey('amount'), isFalse);
      expect(records.last['kind'], 'deposit');
      expect(records.last['currency'], 'CNY');
      expect(records.last['amount'], '2000.00');
    });

    test('parses JSON records and wraps them for the backend', () {
      const id = '11111111-1111-4111-8111-111111111111';
      final records = parseLedgerImport(
        '{"records":[{"request_id":"$id","kind":"fill","symbol":"sh600000",'
        '"side":"buy","quantity":100,"price":"10.0500"}]}',
        LedgerImportFormat.json,
      );
      expect(records.single['price'], '10.0500');
      expect(records.single['quantity'], 100);
    });

    test('accepts a JSON array but rejects binary numeric prices', () {
      const id = '11111111-1111-4111-8111-111111111111';
      final array = '[{"request_id":"$id","symbol":"sh600000","side":"buy",'
          '"quantity":100,"price":"10.05"}]';
      expect(parseLedgerImport(array, LedgerImportFormat.json), hasLength(1));
      expect(
        () => parseLedgerImport(
            array.replaceFirst('"10.05"', '10.05'), LedgerImportFormat.json),
        throwsFormatException,
      );
    });

    test('rejects malformed rows and unsupported cash kinds', () {
      expect(() => parseLedgerImport('', LedgerImportFormat.csv),
          throwsFormatException);
      expect(
        () => parseLedgerImport(
            '[{"request_id":"x","kind":"transfer"}]', LedgerImportFormat.json),
        throwsFormatException,
      );
    });
  });

  test('client calls locked routes and decodes conflicts and replay counts',
      () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (request.method == 'PUT') {
        expect(jsonDecode(request.body), {'transfer_fee_cents': 1000000});
        return http.Response('{"transfer_fee_cents":1000000}', 200);
      }
      if (request.url.path.endsWith('/merged')) {
        expect(request.url.queryParameters, {'currency': 'CNY'});
        return http.Response(
            jsonEncode({
              'currency': 'CNY',
              'fills': [],
              'cash_flows': [],
              'total_cash': 0,
              'realized_pnl': 0,
              'fee_total': 0,
              'effective_buy_bps': 0,
              'effective_sell_bps': 0,
              'round_trip_bps': 0,
            }),
            200);
      }
      if (request.method == 'POST') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['records'].single['price'], '10.0500');
        return http.Response.bytes(
            utf8.encode(jsonEncode({
              'imported': 1,
              'skipped': 0,
              'conflicts': [
                {'request_id': 'fill-1', 'reason': '此流水号已用于其他操作'}
              ],
              'snapshot': snapshotJson(),
            })),
            201);
      }
      return http.Response(jsonEncode(snapshotJson()), 200);
    });
    final api = LedgerApi(ChainApi(client,
        base: 'http://localhost:8765', viewer: 'user:u', token: 'session'));
    final snapshot = await api.snapshot('acct 1');
    expect(snapshot.account, 'acct-1');
    expect(requests.single.url.path, '/api/ledger/acct%201');
    expect(requests.single.headers['x-firewatch-session'], 'session');
    await api.merged('acct 1');
    final result = await api.importRecords('acct 1', [
      {
        'request_id': 'fill-1',
        'symbol': 'sh600000',
        'side': 'buy',
        'quantity': 100,
        'price': '10.0500'
      }
    ]);
    expect(result.imported, 1);
    expect(result.skipped, 0);
    expect(result.conflicts.single.reason, '此流水号已用于其他操作');
    expect(result.snapshot.fills.single.amount, 100500);
    expect(await api.setTransferFee('acct 1', 1000000), 1000000);
  });
}
