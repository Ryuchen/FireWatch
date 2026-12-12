import 'dart:convert';

import 'accounts.dart';

String formatLedgerMoney(int cents, String currency) {
  final absolute = cents.abs();
  final whole = groupThousands('${absolute ~/ 100}');
  final fraction = (absolute % 100).toString().padLeft(2, '0');
  return '${cents < 0 ? '-' : ''}${currencySymbol(currency)}$whole.$fraction';
}

int? parseLedgerFeeCents(String raw) {
  final value = raw.trim().replaceAll(',', '');
  if (!RegExp(r'^[0-9]{1,5}(?:\.[0-9]{1,2})?$').hasMatch(value)) return null;
  final parts = value.split('.');
  final cents = int.parse(parts.first) * 100 +
      (parts.length == 1 ? 0 : int.parse(parts.last.padRight(2, '0')));
  return cents <= 1000000 ? cents : null;
}

String formatLedgerBps(Object? value) {
  final text = value?.toString() ?? '';
  final match = RegExp(r'^([+-]?)([0-9]+)(?:\.([0-9]+))?$').firstMatch(text);
  if (match == null || (match[3]?.length ?? 0) > 2) {
    throw const FormatException('Invalid basis-point value');
  }
  return '${match[1]}${match[2]}.${(match[3] ?? '').padRight(2, '0')}';
}

class LedgerFill {
  const LedgerFill({
    required this.id,
    required this.request,
    required this.orderId,
    required this.source,
    required this.currency,
    required this.symbol,
    required this.side,
    required this.quantity,
    required this.price,
    required this.amount,
    required this.commission,
    required this.stamp,
    required this.transfer,
    required this.minTopup,
    required this.fee,
    required this.realized,
    required this.filledAt,
    required this.note,
  });

  final int id;
  final String request;
  final String orderId;
  final String source;
  final String currency;
  final String symbol;
  final String side;
  final int quantity;
  final String price;
  final int amount;
  final int commission;
  final int stamp;
  final int transfer;
  final int minTopup;
  final int fee;
  final int? realized;
  final String filledAt;
  final String note;

  LedgerFill.fromJson(Map<String, dynamic> json)
      : id = json['id'] as int,
        request = json['request'] as String,
        orderId = json['order_id'] as String,
        source = json['source'] as String,
        currency = json['currency'] as String,
        symbol = json['symbol'] as String,
        side = json['side'] as String,
        quantity = json['quantity'] as int,
        price = json['price'].toString(),
        amount = json['amount'] as int,
        commission = json['commission'] as int,
        stamp = json['stamp'] as int,
        transfer = json['transfer'] as int,
        minTopup = json['min_topup'] as int,
        fee = json['fee'] as int,
        realized = json['realized'] as int?,
        filledAt = json['filled_at'] as String,
        note = json['note'] as String;
}

class LedgerCashFlow {
  const LedgerCashFlow({
    required this.id,
    required this.request,
    required this.kind,
    required this.currency,
    required this.delta,
    required this.balance,
    required this.createdAt,
    required this.source,
  });

  final int id;
  final String request;
  final String kind;
  final String currency;
  final int delta;
  final int balance;
  final String createdAt;
  final String source;

  LedgerCashFlow.fromJson(Map<String, dynamic> json)
      : id = json['id'] as int,
        request = json['request'] as String,
        kind = json['kind'] as String,
        currency = json['currency'] as String,
        delta = json['delta'] as int,
        balance = json['balance'] as int,
        createdAt = json['created_at'] as String,
        source = json['source'] as String;
}

class LedgerPosition {
  const LedgerPosition(this.symbol, this.currency, this.quantity, this.basis);

  final String symbol;
  final String currency;
  final int quantity;
  final int basis;
}

class LedgerTotal {
  const LedgerTotal(this.currency, this.cash, this.realized, this.fees);

  final String currency;
  final int cash;
  final int realized;
  final int fees;
}

List<LedgerFill> _fills(Object? value) => [
      for (final row in value as List? ?? const [])
        LedgerFill.fromJson(row as Map<String, dynamic>),
    ];

List<LedgerCashFlow> _cashFlows(Object? value) => [
      for (final row in value as List? ?? const [])
        LedgerCashFlow.fromJson(row as Map<String, dynamic>),
    ];

class LedgerSnapshot {
  const LedgerSnapshot({
    required this.account,
    required this.fills,
    required this.cashFlows,
    this.transferFeeCents,
    this.cnyBuySchedule = false,
    required this.positions,
    required this.totals,
  });

  final String account;
  final List<LedgerFill> fills;
  final List<LedgerCashFlow> cashFlows;
  final int? transferFeeCents;
  final bool cnyBuySchedule;
  final List<LedgerPosition> positions;
  final List<LedgerTotal> totals;

  factory LedgerSnapshot.fromJson(Map<String, dynamic> json) {
    final positions = json['positions'] as Map<String, dynamic>;
    final totals = json['totals'] as Map<String, dynamic>;
    return LedgerSnapshot(
      account: json['account'] as String,
      fills: _fills(json['fills']),
      cashFlows: _cashFlows(json['cash_flows']),
      transferFeeCents: json['transfer_fee_cents'] as int?,
      cnyBuySchedule: json['cny_buy_schedule'] == true,
      positions: [
        for (final entry in positions.entries)
          LedgerPosition(
            entry.key,
            entry.value['currency'] as String,
            entry.value['quantity'] as int,
            entry.value['basis'] as int,
          ),
      ],
      totals: [
        for (final entry in totals.entries)
          LedgerTotal(
            entry.key,
            entry.value['cash'] as int,
            entry.value['realized'] as int,
            entry.value['fees'] as int,
          ),
      ],
    );
  }
}

class LedgerMerged {
  const LedgerMerged({
    required this.currency,
    required this.fills,
    required this.cashFlows,
    required this.totalCash,
    required this.realizedPnl,
    required this.feeTotal,
    required this.effectiveBuyBps,
    required this.effectiveSellBps,
    required this.roundTripBps,
  });

  final String currency;
  final List<LedgerFill> fills;
  final List<LedgerCashFlow> cashFlows;
  final int totalCash;
  final int realizedPnl;
  final int feeTotal;
  final String effectiveBuyBps;
  final String effectiveSellBps;
  final String roundTripBps;

  factory LedgerMerged.fromJson(Map<String, dynamic> json) => LedgerMerged(
        currency: json['currency'] as String,
        fills: _fills(json['fills']),
        cashFlows: _cashFlows(json['cash_flows']),
        totalCash: json['total_cash'] as int,
        realizedPnl: json['realized_pnl'] as int,
        feeTotal: json['fee_total'] as int,
        effectiveBuyBps: formatLedgerBps(json['effective_buy_bps']),
        effectiveSellBps: formatLedgerBps(json['effective_sell_bps']),
        roundTripBps: formatLedgerBps(json['round_trip_bps']),
      );
}

class LedgerAccount {
  const LedgerAccount(this.id, this.name, this.broker);

  final String id;
  final String name;
  final String broker;

  LedgerAccount.fromJson(Map<String, dynamic> json)
      : id = json['id'] as String,
        name = json['name'] as String? ?? json['id'] as String,
        broker = json['broker'] as String? ?? '';
}

enum LedgerRowsView { fills, cashFlows, positions }

enum LedgerImportFormat { csv, json }

const _cashKinds = {
  'deposit',
  'withdraw',
  'dividend',
  'dividend_tax',
  'interest'
};
const _fillFields = {
  'request_id',
  'kind',
  'symbol',
  'side',
  'quantity',
  'price',
  'order',
  'note'
};
const _cashFields = {'request_id', 'kind', 'currency', 'amount'};

List<Map<String, Object?>> parseLedgerImport(
    String input, LedgerImportFormat format) {
  final records = switch (format) {
    LedgerImportFormat.csv => _parseCsv(input),
    LedgerImportFormat.json => _parseJson(input),
  };
  if (records.isEmpty) throw const FormatException('No ledger records');
  return [for (final record in records) _validateRecord(record)];
}

List<Map<String, Object?>> _parseJson(String input) {
  final Object? decoded;
  try {
    decoded = jsonDecode(input);
  } on FormatException {
    rethrow;
  }
  final rows = decoded is List
      ? decoded
      : decoded is Map<String, dynamic>
          ? decoded['records']
          : null;
  if (rows is! List) throw const FormatException('Expected a records list');
  return [
    for (final row in rows)
      if (row is Map<String, dynamic>)
        Map<String, Object?>.from(row)
      else
        throw const FormatException('Every record must be an object'),
  ];
}

List<Map<String, Object?>> _parseCsv(String input) {
  final rows = _csvRows(input);
  if (rows.isEmpty) throw const FormatException('Missing CSV header');
  final headers = rows.first.map((cell) => cell.trim()).toList();
  if (headers.toSet().length != headers.length ||
      !headers.contains('request_id')) {
    throw const FormatException(
        'CSV needs unique headers including request_id');
  }
  final supported = {..._fillFields, ..._cashFields};
  if (headers.any((header) => !supported.contains(header))) {
    throw const FormatException('CSV contains an unsupported column');
  }
  return [
    for (final row in rows.skip(1))
      if (row.any((cell) => cell.trim().isNotEmpty))
        {
          for (var index = 0; index < headers.length; index++)
            if (row[index].trim().isNotEmpty) headers[index]: row[index].trim(),
        },
  ];
}

List<List<String>> _csvRows(String input) {
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  for (var index = 0; index < input.length; index++) {
    final char = input[index];
    if (quoted) {
      if (char == '"') {
        if (index + 1 < input.length && input[index + 1] == '"') {
          cell.write('"');
          index++;
        } else {
          quoted = false;
        }
      } else {
        cell.write(char);
      }
    } else if (char == '"' && cell.isEmpty) {
      quoted = true;
    } else if (char == ',') {
      row.add(cell.toString());
      cell.clear();
    } else if (char == '\n' || char == '\r') {
      if (char == '\r' && index + 1 < input.length && input[index + 1] == '\n')
        index++;
      row.add(cell.toString());
      cell.clear();
      if (row.length > 1 || row.single.isNotEmpty) rows.add(row);
      row = <String>[];
    } else {
      cell.write(char);
    }
  }
  if (quoted) throw const FormatException('Unclosed CSV quote');
  row.add(cell.toString());
  if (row.length > 1 || row.single.isNotEmpty) rows.add(row);
  final width = rows.isEmpty ? 0 : rows.first.length;
  if (rows.any((row) => row.length != width)) {
    throw const FormatException('CSV rows have different column counts');
  }
  return rows;
}

Map<String, Object?> _validateRecord(Map<String, Object?> record) {
  final request = record['request_id'];
  if (request is! String || request.trim().isEmpty) {
    throw const FormatException('Every record needs request_id');
  }
  final kind = record['kind'] ?? 'fill';
  final cash = _cashKinds.contains(kind);
  if (kind != 'fill' && !cash)
    throw const FormatException('Unsupported record kind');
  final allowed = cash ? _cashFields : _fillFields;
  if (record.keys.any((key) => !allowed.contains(key))) {
    throw const FormatException('Record contains an unsupported field');
  }
  if (cash) {
    if (record['currency'] is! String ||
        (record['currency'] as String).isEmpty) {
      throw const FormatException('Cash record needs currency');
    }
    if (record['amount'] is! String || (record['amount'] as String).isEmpty) {
      throw const FormatException('Cash amount must be a decimal string');
    }
  } else {
    if (record['symbol'] is! String || (record['symbol'] as String).isEmpty) {
      throw const FormatException('Fill needs symbol');
    }
    if (record['side'] != 'buy' && record['side'] != 'sell') {
      throw const FormatException('Fill side must be buy or sell');
    }
    final quantity = record['quantity'] is String
        ? int.tryParse(record['quantity'] as String)
        : record['quantity'];
    if (quantity is! int)
      throw const FormatException('Fill quantity must be an integer');
    record['quantity'] = quantity;
    if (record['price'] is! String || (record['price'] as String).isEmpty) {
      throw const FormatException('Fill price must be a decimal string');
    }
  }
  record['kind'] = kind;
  record['request_id'] = request.trim();
  return record;
}

class LedgerConflict {
  const LedgerConflict(this.requestId, this.reason);

  final String? requestId;
  final String reason;

  LedgerConflict.fromJson(Map<String, dynamic> json)
      : requestId = json['request_id'] as String?,
        reason = json['reason'] as String;
}

class LedgerImportResult {
  const LedgerImportResult({
    required this.imported,
    required this.skipped,
    required this.conflicts,
    required this.snapshot,
  });

  final int imported;
  final int skipped;
  final List<LedgerConflict> conflicts;
  final LedgerSnapshot snapshot;

  LedgerImportResult.fromJson(Map<String, dynamic> json)
      : imported = json['imported'] as int,
        skipped = json['skipped'] as int,
        conflicts = [
          for (final row in json['conflicts'] as List)
            LedgerConflict.fromJson(row as Map<String, dynamic>),
        ],
        snapshot =
            LedgerSnapshot.fromJson(json['snapshot'] as Map<String, dynamic>);
}

class LedgerApi {
  const LedgerApi(this._chain);

  final ChainApi _chain;

  Future<LedgerSnapshot> snapshot(String account) async =>
      LedgerSnapshot.fromJson(
          await _chain.get('/api/ledger/${Uri.encodeComponent(account)}'));

  Future<LedgerMerged> merged(String account,
          {String currency = 'CNY'}) async =>
      LedgerMerged.fromJson(await _chain.get(
        '/api/ledger/${Uri.encodeComponent(account)}/merged',
        query: {'currency': currency},
      ));

  Future<LedgerImportResult> importRecords(
          String account, List<Map<String, Object?>> records) async =>
      LedgerImportResult.fromJson(await _chain.post(
        '/api/ledger/${Uri.encodeComponent(account)}/import',
        {'records': records},
      ));

  Future<int> setTransferFee(String account, int cents, {bool? schedule}) async {
    final result = await _chain.post(
      '/api/ledger/${Uri.encodeComponent(account)}/fees',
      {'transfer_fee_cents': cents, if (schedule != null) 'cny_buy_schedule': schedule},
      method: 'put',
    );
    return result['transfer_fee_cents'] as int;
  }
}
