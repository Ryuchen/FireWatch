import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const accountPreference = 'research_accounts_v1';
const sessionPreference = 'firewatch_session_v1';
const viewerPreference = 'firewatch_viewer_v1';
const maxWatchlistSize = 20;
const sectorIds = ['PCB', '封测', '昇腾', '家装'];
const unclassified = '';

/// Money is stored as integer cents everywhere, matching the backend ledger.
final moneyPattern = RegExp(r'^[0-9]{1,10}(?:\.[0-9]{1,2})?$');

String currencySymbol(String currency) => switch (currency) {
      'CNY' => '¥',
      'HKD' => 'HK\$',
      _ => r'$',
    };

/// Parses a user-typed amount into cents, or returns null for anything the
/// backend would reject.
int? parseAmount(String raw) {
  final value = raw.trim();
  if (!moneyPattern.hasMatch(value)) return null;
  final parts = value.split('.');
  final yuan = int.parse(parts.first);
  final cents = parts.length > 1 ? int.parse(parts[1].padRight(2, '0')) : 0;
  if (yuan > 100000000000) return null;
  return yuan * 100 + cents;
}

String groupThousands(String whole) {
  final groups = <String>[];
  var rest = whole;
  while (rest.length > 3) {
    groups.insert(0, rest.substring(rest.length - 3));
    rest = rest.substring(0, rest.length - 3);
  }
  groups.insert(0, rest);
  return groups.join(',');
}

String moneyText(int cents, String currency) {
  final fixed = (cents.abs() / 100).toStringAsFixed(2);
  final parts = fixed.split('.');
  return '${cents < 0 ? '-' : ''}${currencySymbol(currency)}${groupThousands(parts.first)}.${parts.last}';
}

/// Mirrors the backend commission: bps of the traded amount, floored by the
/// account's minimum fee, rounded half up.
int commissionCents(int amountCents, double bps, int minimum) {
  final scaled = amountCents * bps / 10000;
  final rounded = scaled.round();
  return rounded > minimum ? rounded : minimum;
}

class WalletRow {
  const WalletRow(this.currency, this.balance, this.contributed);
  final String currency;
  final int balance;
  final int contributed;

  WalletRow.fromJson(Map<String, dynamic> json)
      : currency = json['currency'] as String,
        balance = json['balance'] as int,
        contributed = json['contributed'] as int;
}

class WalletTransferRow {
  const WalletTransferRow(this.id, this.currency, this.route, this.delta, this.balance,
      {this.createdAt});
  final int id;
  final String currency;
  final String route;
  final int delta;
  final int balance;
  final DateTime? createdAt;

  WalletTransferRow.fromJson(Map<String, dynamic> json)
      : id = json['id'] as int,
        currency = json['currency'] as String,
        route = json['route'] as String,
        delta = json['delta'] as int,
        balance = json['balance'] as int,
        createdAt = DateTime.tryParse(json['created_at']?.toString() ?? '');

  String label(String language) => switch (route) {
        'topup' => language == 'zh' ? '外部注资' : 'External top-up',
        'withdraw' => language == 'zh' ? '提现到外部' : 'Withdrawn to outside',
        'to_account' => language == 'zh' ? '钱包 → 证券账户' : 'Wallet to brokerage',
        'from_account' => language == 'zh' ? '证券账户 → 钱包' : 'Brokerage to wallet',
        _ => route,
      };
}

class AccountCash {
  const AccountCash(this.currency, this.initial, this.cash, this.realized);
  final String currency;
  final int initial;
  final int cash;
  final int realized;

  AccountCash.fromJson(Map<String, dynamic> json)
      : currency = json['currency'] as String,
        initial = json['initial'] as int,
        cash = json['cash'] as int,
        realized = json['realized'] as int;
}

class Holding {
  const Holding(this.symbol, this.currency, this.quantity, this.basis);
  final String symbol;
  final String currency;
  final int quantity;
  final int basis;

  Holding.fromJson(Map<String, dynamic> json)
      : symbol = json['symbol'] as String,
        currency = json['currency'] as String,
        quantity = json['quantity'] as int,
        basis = json['basis'] as int;

  int get averageCost => quantity == 0 ? 0 : basis ~/ quantity;
}

class Fill {
  const Fill(this.id, this.currency, this.symbol, this.side, this.quantity, this.price,
      this.fee, this.amount, this.realized, this.filledAt, this.note, this.anchor);
  final int id;
  final String currency;
  final String symbol;
  final String side;
  final int quantity;
  final String price;
  final int fee;
  final int amount;
  final int? realized;
  final String filledAt;
  final String note;
  final String anchor;

  Fill.fromJson(Map<String, dynamic> json)
      : id = json['id'] as int,
        currency = json['currency'] as String,
        symbol = json['symbol'] as String,
        side = json['side'] as String,
        quantity = json['quantity'] as int,
        price = json['price'] as String,
        fee = json['fee'] as int,
        amount = json['amount'] as int,
        realized = json['realized'] as int?,
        filledAt = json['filled_at'] as String,
        note = json['note'] as String? ?? '',
        anchor = json['anchor'] as String? ?? '';
}

class BrokerAccount {
  const BrokerAccount(this.id, this.name, this.broker, this.buyBps, this.sellBps,
      this.minimum, this.stocks);
  final String id;
  final String name;
  final String broker;
  final double buyBps;
  final double sellBps;
  final int minimum;
  final List<WatchStock> stocks;

  BrokerAccount.fromJson(Map<String, dynamic> json)
      : id = json['id'] as String,
        name = json['name'] as String,
        broker = json['broker'] as String,
        buyBps = (json['buy_bps'] as num).toDouble(),
        sellBps = (json['sell_bps'] as num).toDouble(),
        minimum = json['minimum'] as int,
        stocks = (json['stocks'] as List? ?? const [])
            .map((row) => WatchStock.fromJson(row as Map<String, dynamic>))
            .toList();
}

/// The whole simulated chain in one read: binding, wallet, broker rules, cash,
/// positions and fills.
class ChainSnapshot {
  const ChainSnapshot({
    required this.bound,
    this.broker,
    this.wallets = const [],
    this.transfers = const [],
    this.cash = const [],
    this.positions = const [],
    this.fills = const [],
  });

  final bool bound;
  final BrokerAccount? broker;
  final List<WalletRow> wallets;
  final List<WalletTransferRow> transfers;
  final List<AccountCash> cash;
  final List<Holding> positions;
  final List<Fill> fills;

  factory ChainSnapshot.fromJson(Map<String, dynamic> json) {
    final wallet = json['wallet'] as Map<String, dynamic>? ?? {};
    final account = json['account'] as Map<String, dynamic>? ?? {};
    return ChainSnapshot(
      bound: json['bound'] == true,
      broker: json['broker'] == null
          ? null
          : BrokerAccount.fromJson(json['broker'] as Map<String, dynamic>),
      wallets: (wallet['wallets'] as List? ?? const [])
          .map((row) => WalletRow.fromJson(row as Map<String, dynamic>))
          .toList(),
      transfers: (wallet['items'] as List? ?? const [])
          .map((row) => WalletTransferRow.fromJson(row as Map<String, dynamic>))
          .toList(),
      cash: (account['wallets'] as List? ?? const [])
          .map((row) => AccountCash.fromJson(row as Map<String, dynamic>))
          .toList(),
      positions: (account['positions'] as List? ?? const [])
          .map((row) => Holding.fromJson(row as Map<String, dynamic>))
          .toList(),
      fills: (account['fills'] as List? ?? const [])
          .map((row) => Fill.fromJson(row as Map<String, dynamic>))
          .toList(),
    );
  }
}

class WatchStock {
  const WatchStock(this.symbol, this.sector, {this.name});

  final String symbol;
  final String sector;
  final String? name;

  WatchStock.fromJson(Map<String, dynamic> json)
      : symbol = json['symbol'] as String,
        sector = json['sector'] as String? ?? unclassified,
        name = json['name'] as String?;

  Map<String, Object?> toJson() =>
      {'symbol': symbol, 'sector': sector, if (name != null) 'name': name};
}

class ResearchAccount {
  const ResearchAccount(this.id, this.name, this.stocks);

  final String id;
  final String? name;
  final List<WatchStock> stocks;

  ResearchAccount.fromJson(Map<String, dynamic> json)
      : id = json['id'] as String,
        name = json['name'] as String?,
        stocks = (json['stocks'] as List)
            .map((row) => WatchStock.fromJson(row as Map<String, dynamic>))
            .toList();

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'stocks': stocks.map((stock) => stock.toJson()).toList(),
      };
}

class AccountBook {
  const AccountBook(this.accounts, this.activeId);

  static const initial = AccountBook([
    ResearchAccount('default', null, [
      WatchStock('sz002815', 'PCB', name: '崇达技术'),
      WatchStock('sz002077', '封测', name: '大港股份'),
      WatchStock('sz000158', '昇腾', name: '常山北明'),
      WatchStock('sz002463', 'PCB', name: '沪电股份'),
    ]),
  ], 'default');

  final List<ResearchAccount> accounts;
  final String activeId;

  ResearchAccount get active => accounts.firstWhere((a) => a.id == activeId);

  AccountBook replace(ResearchAccount account) => AccountBook([
        for (final existing in accounts)
          existing.id == account.id ? account : existing,
      ], activeId);

  static Future<AccountBook> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(accountPreference);
    if (raw == null) return initial;
    final document = jsonDecode(raw) as Map<String, dynamic>;
    final accounts = (document['accounts'] as List)
        .map((row) => ResearchAccount.fromJson(row as Map<String, dynamic>))
        .toList();
    if (accounts.isEmpty) throw const FormatException('Missing accounts');
    final activeId = document['active'] as String;
    return AccountBook(accounts,
        accounts.any((a) => a.id == activeId) ? activeId : accounts.first.id);
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(
        accountPreference,
        jsonEncode({
          'active': activeId,
          'accounts': accounts.map((account) => account.toJson()).toList(),
        }));
    if (!saved) throw StateError('Unable to save account data');
  }
}

class SectorStock {
  const SectorStock(this.symbol, this.name, this.nameEn);
  final String symbol;
  final String name;
  final String? nameEn;

  SectorStock.fromJson(Map<String, dynamic> json)
      : symbol = json['symbol'] as String,
        name = json['name'] as String,
        nameEn = json['name_en'] as String?;
}

class SectorSignal {
  SectorSignal.fromJson(Map<String, dynamic> json)
      : symbol = json['symbol'] as String,
        volumeConfirmed = json['volume_confirmed'] == true,
        closeBreakout = json['close_breakout'] == true,
        strictIntervals = json['strict_intervals'] as int,
        relativeVolume = json['relative_volume'] as num;

  final String symbol;
  final bool volumeConfirmed;
  final bool closeBreakout;
  final int strictIntervals;
  final num relativeVolume;
}

/// A v4 id identifying this device's unbound workspace; the backend accepts it
/// as `X-FireWatch-Client` until the user binds to an account.
String uuidV4() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}

const _uuidSource =
    r'[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}';
final _uuidPattern = RegExp('^$_uuidSource\$');

/// Once an account is bound, the backend expects `user:<id>` as the client id,
/// so the bound viewer is persisted alongside the session token.
final _boundViewerPattern = RegExp('^user:$_uuidSource\$');

Future<String> loadViewer() async {
  final prefs = await SharedPreferences.getInstance();
  final saved = prefs.getString(viewerPreference);
  if (saved != null &&
      (_uuidPattern.hasMatch(saved) || _boundViewerPattern.hasMatch(saved))) {
    return saved;
  }
  final created = uuidV4();
  await prefs.setString(viewerPreference, created);
  return created;
}

Future<void> saveViewer(String value) async =>
    (await SharedPreferences.getInstance()).setString(viewerPreference, value);

Future<String?> loadSession() async =>
    (await SharedPreferences.getInstance()).getString(sessionPreference);

Future<void> saveSession(String? token) async {
  final prefs = await SharedPreferences.getInstance();
  if (token == null) {
    await prefs.remove(sessionPreference);
  } else {
    await prefs.setString(sessionPreference, token);
  }
}

class ApiFailure implements Exception {
  ApiFailure(this.message, {this.status});
  final String message;
  final int? status;

  @override
  String toString() => message;
}

/// Talks to the identity and paper endpoints. A desktop client has no cookie
/// jar, so the session token travels in `x-firewatch-session`.
class ChainApi {
  ChainApi(this._http, {required this.base, required this.viewer, this.token});

  final http.Client _http;
  final String base;
  final String viewer;
  final String? token;

  Map<String, String> get _headers => {
        'X-FireWatch-Client': viewer,
        if (token != null) 'x-firewatch-session': token!,
      };

  Uri _url(String path, Map<String, String>? query) => Uri.parse(
      '${base.replaceFirst(RegExp(r'/$'), '')}$path')
      .replace(queryParameters: query);

  Future<Map<String, dynamic>> get(String path, {Map<String, String>? query}) async {
    final response = await _http
        .get(_url(path, query), headers: _headers)
        .timeout(const Duration(seconds: 12));
    return _decode(response);
  }

  Future<Map<String, dynamic>> post(String path, Map<String, Object?> body,
      {Map<String, String>? query, String method = 'post'}) async {
    final request = http.Request(method.toUpperCase(), _url(path, query));
    request.headers.addAll({..._headers, 'Content-Type': 'application/json'});
    request.body = jsonEncode(body);
    final streamed = await _http.send(request).timeout(const Duration(seconds: 12));
    return _decode(await http.Response.fromStream(streamed));
  }

  Map<String, dynamic> _decode(http.Response response) {
    Map<String, dynamic> document = const {};
    try {
      final parsed = jsonDecode(utf8.decode(response.bodyBytes));
      if (parsed is Map<String, dynamic>) document = parsed;
    } catch (_) {/* A non-JSON failure still reports its status. */}
    if (response.statusCode >= 400) {
      throw ApiFailure(
          (document['detail'] as String?) ?? '后端返回了 ${response.statusCode}。',
          status: response.statusCode);
    }
    return document;
  }
}
