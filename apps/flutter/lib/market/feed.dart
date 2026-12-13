import 'dart:convert';

import '../accounts.dart' show SectorStock, sectorIds;
import 'symbols.dart';

/// Parsed independently of the socket so malformed frames never reset live state.
class TickFrame {
  TickFrame._(this.rows, this.errors, this.catalog);
  final List<Map<String, dynamic>> rows;
  final List<String> errors;
  final Map<String, List<SectorStock>>? catalog;

  static TickFrame? parse(Object? event) {
    if (event is! String) return null;
    final dynamic frame;
    try {
      frame = jsonDecode(event);
    } on FormatException {
      return null;
    }
    if (frame is! Map || frame['type'] != 'ticks' || frame['quotes'] is! List) {
      return null;
    }
    final status = frame['status'];
    final errors = status is Map ? status['provider_errors'] : null;
    final sectors = frame['sectors'];
    return TickFrame._(
      (frame['quotes'] as List).whereType<Map<String, dynamic>>().toList(),
      errors is Map ? errors.keys.whereType<String>().toList() : const [],
      sectors is Map
          ? {
              for (final id in sectorIds)
                if (sectors[id] case final List rows)
                  id: [
                    for (final row in rows.whereType<Map<String, dynamic>>())
                      if (row['symbol'] is String &&
                          row['name'] is String &&
                          (row['name_en'] == null || row['name_en'] is String))
                        SectorStock.fromJson(row),
                  ],
            }
          : null,
    );
  }
}

/// One instance per desk. Never retain ticks from a previous subscription.
class MarketFeed {
  final catalog = <String, List<SectorStock>>{};
  final quotes = <String, Map<String, dynamic>>{};
  final trace = <String, List<double>>{};
  List<String> errors = const [];

  void retain(Set<String> symbols) {
    quotes.removeWhere((symbol, _) => !symbols.contains(symbol));
    trace.removeWhere((symbol, _) => !symbols.contains(symbol));
  }

  void apply(TickFrame frame, Set<String> subscribed) {
    errors = frame.errors;
    if (frame.catalog case final update?) catalog.addAll(update);
    for (final row in frame.rows) {
      final raw = row['symbol'];
      if (raw is! String) continue;
      final symbol = normalSymbol(raw);
      if (!subscribed.contains(symbol)) continue;
      final previous = quotes[symbol];
      quotes[symbol] = row;
      final price = row['price'];
      if (price is! num || row['stale'] == true) continue;
      if (previous?['as_of'] == row['as_of'] && previous?['price'] == price)
        continue;
      final line = trace.putIfAbsent(symbol, () => []);
      line.add(price.toDouble());
      if (line.length > 180) line.removeAt(0);
    }
  }
}
