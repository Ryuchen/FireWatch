import 'dart:async';
import 'dart:convert';

import 'package:firewatch/accounts.dart';
import 'package:firewatch/eod_audit_workspace.dart';
import 'package:firewatch/l10n/app_localizations.dart';
import 'package:firewatch/main.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class FakeEodClient extends http.BaseClient {
  final replies = <String, List<http.Response>>{};
  final pending = <String, Completer<http.Response>>{};
  final requests = <String>[];
  final bodies = <String, String>{};
  final headers = <String, Map<String, String>>{};
  final hits = <String, int>{};

  String key(http.BaseRequest request) =>
      '${request.method} ${request.url.path}';

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final key = this.key(request);
    requests.add(key);
    headers[key] = request.headers;
    if (request is http.Request) bodies[key] = request.body;
    final seen = hits[key] ?? 0;
    hits[key] = seen + 1;
    final response = pending[key]?.future ??
        Future.value(replies[key]![seen.clamp(0, replies[key]!.length - 1)]);
    final resolved = await response;
    return http.StreamedResponse(
      Stream.value(resolved.bodyBytes),
      resolved.statusCode,
      headers: resolved.headers,
      reasonPhrase: resolved.reasonPhrase,
    );
  }
}

const accountSession = '''
{"user":{"id":"user-1","username":"researcher"},"accounts":[
{"id":"acct-1","name":"Long term","broker":"First Securities","buy_bps":0,"sell_bps":0,"minimum":0,"stocks":[],"has_reference":false},
{"id":"acct-2","name":"Satellite","broker":"Second Securities","buy_bps":0,"sell_bps":0,"minimum":0,"stocks":[],"has_reference":false}
]}''';

Map<String, dynamic> auditDocument({bool triggers = true}) => {
      'ok': true,
      'generated_at': '2026-12-12T15:00:00+00:00',
      'account_id': 'acct-1',
      'tier_allocation': [
        {
          'currency': 'CNY',
          'tier': 'core_etf',
          'pct': 58.25,
          'band': '50-60',
          'within_band': true,
        },
        {
          'currency': 'CNY',
          'tier': 'satellite_core_equity',
          'pct': 41.75,
          'band': '30-40',
          'within_band': false,
        },
      ],
      'per_name_caps_exceeded': triggers
          ? [
              {
                'symbol': 'sh510300',
                'weight_pct': 28.4,
                'cap_pct': 25,
                'exceeded': true,
              }
            ]
          : [],
      'count_checks': triggers
          ? [
              {
                'currency': 'CNY',
                'tier': 'satellite_core_equity',
                'count': 5,
                'bounds': '3-4',
                'ok': false,
              }
            ]
          : [],
      'small_positions': triggers
          ? [
              {
                'symbol': 'sh600001',
                'value_cents': 999999,
                'threshold_cents': 1000000,
                'under_threshold': true,
              }
            ]
          : [],
      'stock_stop_losses_triggered': triggers
          ? [
              {
                'symbol': 'sh600001',
                'return_pct': -8.25,
                'triggered': true,
                'rule': 'stock_hard_stop_loss(-8)',
              }
            ]
          : [],
      'etf_drawdowns_triggered': triggers
          ? [
              {
                'symbol': 'sh510300',
                'return_pct': -10.5,
                'triggered': true,
                'rule': 'etf_drawdown(-10)',
              }
            ]
          : [],
      'partial_profit_triggers': triggers
          ? [
              {
                'symbol': 'sh600002',
                'return_pct': 15.01,
                'threshold_pct': 15,
                'triggered': true,
              }
            ]
          : [],
      'losing_position_add_warnings': triggers
          ? [
              {
                'symbol': 'sh600003',
                'return_pct': -9.75,
                'threshold': -8,
                'warn_against_add': true,
              }
            ]
          : [],
      'monthly_turnover': {
        'turnover_pct': 55.55,
        'cap_pct': 50,
        'exceeded': triggers,
        'numerator_cents': 555500,
        'denominator_cents': 1000000,
      },
    };

http.Response jsonResponse(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

EodAuditWorkspace workspace(FakeEodClient client) => EodAuditWorkspace(
      repository: EodAuditRepository(
        ChainApi(client, base: 'http://localhost', viewer: 'user:user-1', token: 'token'),
      ),
    );

Future<void> pumpWorkspace(
  WidgetTester tester,
  FakeEodClient client, {
  Size size = const Size(1280, 960),
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: workspace(client)),
  ));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('parses the complete audit response without numeric arithmetic', () {
    final result = EodAuditResult.fromJson(auditDocument());

    expect(result.generatedAt, '2026-12-12T15:00:00+00:00');
    expect(result.tiers.first.percent, '58.25');
    expect(result.tiers.last.band, '30-40');
    expect(result.nameCaps.single.weightPercent, '28.4');
    expect(result.nameCaps.single.capPercent, '25');
    expect(result.stopLosses.map((trigger) => trigger.returnPercent),
        ['-8.25', '-10.5']);
    expect(result.profitTriggers.single.thresholdPercent, '15');
    expect(result.turnover.percent, '55.55');
    expect(result.turnover.numeratorCents, 555500);
    expect(result.turnover.denominatorCents, 1000000);
    expect(result.hasMarketDataCompleteness, isFalse);
  });

  test('repository uses locked routes, session header, and empty POST body', () async {
    final client = FakeEodClient()
      ..replies.addAll({
        'GET /api/identity/session': [jsonResponse(jsonDecode(accountSession))],
        'GET /api/eod-audit/acct-2/audit/history': [
          jsonResponse({'history': [auditDocument()]})
        ],
        'POST /api/eod-audit/acct-2/audit': [jsonResponse(auditDocument())],
      });
    final repository = EodAuditRepository(ChainApi(
      client,
      base: 'http://localhost',
      viewer: 'user:user-1',
      token: 'secret-token',
    ));

    expect((await repository.accounts()).map((account) => account.id),
        ['acct-1', 'acct-2']);
    expect((await repository.history('acct-2')).single.accountId, 'acct-1');
    expect((await repository.run('acct-2')).turnover.percent, '55.55');
    expect(client.requests, [
      'GET /api/identity/session',
      'GET /api/eod-audit/acct-2/audit/history',
      'POST /api/eod-audit/acct-2/audit',
    ]);
    expect(client.bodies['POST /api/eod-audit/acct-2/audit'], '{}');
    expect(client.headers['POST /api/eod-audit/acct-2/audit']
        ?['x-firewatch-session'], 'secret-token');
  });

  test('repository preserves backend error details', () async {
    final client = FakeEodClient()
      ..replies['GET /api/identity/session'] = [
        jsonResponse({'detail': 'Please sign in again'}, 401)
      ];
    final repository = EodAuditRepository(
      ChainApi(client, base: 'http://localhost', viewer: 'user:user-1'),
    );

    expect(
      repository.accounts(),
      throwsA(isA<ApiFailure>()
          .having((error) => error.message, 'message', 'Please sign in again')
          .having((error) => error.status, 'status', 401)),
    );
  });

  testWidgets('loads accounts and shows empty history without implying a pass',
      (tester) async {
    final client = FakeEodClient()
      ..replies.addAll({
        'GET /api/identity/session': [jsonResponse(jsonDecode(accountSession))],
        'GET /api/eod-audit/acct-1/audit/history': [
          jsonResponse({'history': []})
        ],
      });
    await pumpWorkspace(tester, client);
    await tester.pumpAndSettle();

    expect(find.text('EOD risk audit'), findsOneWidget);
    expect(find.text('Long term · First Securities'), findsOneWidget);
    expect(find.text('No audit history'), findsOneWidget);
    expect(find.textContaining('latest 30 audits'), findsOneWidget);
    expect(find.text('Market data completeness unknown'), findsOneWidget);
    expect(find.textContaining('Missing data can leave rules unevaluated'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('runs once while in flight, refreshes history, and keeps the result',
      (tester) async {
    final client = FakeEodClient()
      ..replies.addAll({
        'GET /api/identity/session': [jsonResponse(jsonDecode(accountSession))],
        'GET /api/eod-audit/acct-1/audit/history': [
          jsonResponse({'history': []}),
          jsonResponse({'history': []}),
        ],
        'POST /api/eod-audit/acct-1/audit': [jsonResponse(auditDocument())],
      });
    final pendingAudit = Completer<http.Response>();
    client.pending['POST /api/eod-audit/acct-1/audit'] = pendingAudit;
    await pumpWorkspace(tester, client);
    await tester.pumpAndSettle();

    final run = find.widgetWithText(FilledButton, 'Run audit');
    await tester.tap(run);
    await tester.pump();
    final runningBtn = find.widgetWithText(FilledButton, 'Running audit…');
    await tester.tap(runningBtn, warnIfMissed: false);
    await tester.pump();
    expect(tester.widget<FilledButton>(runningBtn).onPressed, isNull);
    expect(client.hits['POST /api/eod-audit/acct-1/audit'], 1);
    expect(find.text('Running audit…'), findsOneWidget);

    pendingAudit.complete(jsonResponse(auditDocument()));
    await tester.pumpAndSettle();
    expect(client.hits['POST /api/eod-audit/acct-1/audit'], 1);
    expect(client.hits['GET /api/eod-audit/acct-1/audit/history'], 2);
    expect(find.text('Current audit result'), findsOneWidget);
    expect(find.text('58.25%'), findsOneWidget);
    expect(find.text('41.75%'), findsOneWidget);
    expect(find.textContaining('28.4%'), findsOneWidget);
    expect(find.textContaining('cap 25%'), findsOneWidget);
    expect(find.textContaining('sh600001'), findsAtLeastNWidgets(2));
    expect(find.text('-8.25%'), findsOneWidget);
    expect(find.text('-10.5%'), findsOneWidget);
    expect(find.text('+15.01%'), findsOneWidget);
    expect(find.textContaining('-9.75%'), findsOneWidget);
    expect(find.text('55.55%'), findsOneWidget);
    expect(find.text('Cap 50%'), findsOneWidget);
    expect(find.text('¥5,555.00 / ¥10,000.00'), findsOneWidget);
    expect(find.text('Triggered'), findsAtLeastNWidgets(4));
    expect(find.text('Data gap'), findsOneWidget);
    expect(find.textContaining('latest 30 audits'), findsOneWidget);
    expect(find.text('No audit history'), findsOneWidget);
  });

  testWidgets('selects another owned account before running', (tester) async {
    final client = FakeEodClient()
      ..replies.addAll({
        'GET /api/identity/session': [jsonResponse(jsonDecode(accountSession))],
        'GET /api/eod-audit/acct-1/audit/history': [
          jsonResponse({'history': []})
        ],
        'GET /api/eod-audit/acct-2/audit/history': [
          jsonResponse({'history': []})
        ],
        'POST /api/eod-audit/acct-2/audit': [jsonResponse(auditDocument())],
      });
    await pumpWorkspace(tester, client);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Long term · First Securities'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Satellite · Second Securities').last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Run audit'));
    await tester.pumpAndSettle();

    expect(client.hits['POST /api/eod-audit/acct-2/audit'], 1);
    expect(client.hits['POST /api/eod-audit/acct-1/audit'], isNull);
  });

  testWidgets('shows history API failures with a working retry', (tester) async {
    final client = FakeEodClient()
      ..replies.addAll({
        'GET /api/identity/session': [jsonResponse(jsonDecode(accountSession))],
        'GET /api/eod-audit/acct-1/audit/history': [
          jsonResponse({'detail': 'History unavailable'}, 503),
          jsonResponse({'history': []}),
        ],
      });
    await pumpWorkspace(tester, client);
    await tester.pumpAndSettle();

    expect(find.text('History unavailable'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Try again'));
    await tester.pumpAndSettle();
    expect(find.text('No audit history'), findsOneWidget);
    expect(client.hits['GET /api/eod-audit/acct-1/audit/history'], 2);
  });

  testWidgets('validates that an owned account is required', (tester) async {
    final client = FakeEodClient()
      ..replies['GET /api/identity/session'] = [
        jsonResponse({'user': null, 'accounts': []})
      ];
    await pumpWorkspace(tester, client);
    await tester.pumpAndSettle();

    expect(find.text('Sign in to choose a brokerage account.'), findsOneWidget);
    expect(tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Run audit')).onPressed, isNull);
    expect(client.requests, ['GET /api/identity/session']);
  });

  testWidgets('compact layout exposes loading and trigger states without overflow',
      (tester) async {
    final client = FakeEodClient()
      ..replies.addAll({
        'GET /api/identity/session': [jsonResponse(jsonDecode(accountSession))],
        'GET /api/eod-audit/acct-1/audit/history': [
          jsonResponse({'history': []})
        ],
        'POST /api/eod-audit/acct-1/audit': [
          jsonResponse({...auditDocument(triggers: false), 'missing_quotes': <String>[]})
        ],
      });
    final sessionPending = Completer<http.Response>();
    client.pending['GET /api/identity/session'] = sessionPending;
    await pumpWorkspace(tester, client, size: const Size(390, 844));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsAtLeastNWidgets(1));
    sessionPending.complete(jsonResponse(jsonDecode(accountSession)));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Run audit'));
    await tester.pumpAndSettle();

    expect(find.text('Not triggered'), findsAtLeastNWidgets(2));
    expect(find.text('Data gap'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('history shows missing prices without declaring an audit pass', (tester) async {
    final prior = {...auditDocument(triggers: false), 'missing_quotes': ['sh600008']};
    final client = FakeEodClient()
      ..replies.addAll({
        'GET /api/identity/session': [jsonResponse(jsonDecode(accountSession))],
        'GET /api/eod-audit/acct-1/audit/history': [
          jsonResponse({'history': [prior]})
        ],
      });
    await pumpWorkspace(tester, client);
    await tester.pumpAndSettle();
    await tester.tap(find.text(prior['generated_at'] as String));
    await tester.pumpAndSettle();
    expect(find.textContaining('sh600008'), findsOneWidget);
    expect(find.text('Not triggered'), findsNothing);
    expect(find.text('Data gap'), findsOneWidget);
  });

  testWidgets('the desk integrates the EOD audit destination', (tester) async {
    final client = FakeEodClient()
      ..replies.addAll({
        'GET /api/identity/session': [jsonResponse(jsonDecode(accountSession))],
        'GET /api/eod-audit/acct-1/audit/history': [
          jsonResponse({'history': []})
        ],
      });
    await tester.pumpWidget(App(connectOnStart: false, moneyClient: client));
    await tester.pumpAndSettle();

    await tester.tap(find.text('EOD audit'));
    await tester.pumpAndSettle();
    expect(find.text('EOD risk audit'), findsOneWidget);
  });
}
