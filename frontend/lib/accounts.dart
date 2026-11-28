import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

const accountPreference = 'research_accounts_v1';
const maxWatchlistSize = 20;
const sectorIds = ['PCB', '封测', '昇腾', '家装'];
const unclassified = '';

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
