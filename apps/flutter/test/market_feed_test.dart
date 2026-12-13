import 'dart:convert';
import 'package:firewatch/market/feed.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late MarketFeed feed;
  setUp(() => feed = MarketFeed());
  void tick(num? price, int time, {bool stale = false}) {
    final event = jsonEncode({
      'type': 'ticks',
      'quotes': [
        {'symbol': '700.hk', 'price': price, 'as_of': time, 'stale': stale},
        {'symbol': 'AAPL', 'price': 10},
      ]
    });
    feed.apply(TickFrame.parse(event)!, {'0700.HK'});
  }

  test('invalid transport data is ignored', () {
    for (final event in [null, 1, '{', '{}', '{"type":"ticks","quotes":{}}']) {
      expect(TickFrame.parse(event), isNull);
    }
  });
  test(
      'zero is valid; duplicates, stale and missing prices do not extend history',
      () {
    tick(0, 1);
    tick(0, 1);
    tick(3, 2, stale: true);
    tick(null, 3);
    expect(feed.trace['0700.HK'], [0]);
    expect(feed.quotes.keys, ['0700.HK']);
    expect(feed.quotes['0700.HK']!['price'], isNull);
  });
  test('rolling history and subscription cleanup', () {
    for (var i = 0; i < 181; i++) {
      tick(i, i);
    }
    expect(feed.trace['0700.HK']!.length, 180);
    expect(feed.trace['0700.HK']!.first, 1);
    feed.retain({});
    expect(feed.trace, isEmpty);
    expect(feed.quotes, isEmpty);
  });
  test('catalog and provider errors update independently of prices', () {
    final frame = TickFrame.parse(
        '{"type":"ticks","quotes":[],"status":{"provider_errors":{"source":"offline"}},"sectors":{"PCB":[{"symbol":"A","name":"A"},{"name":"bad"}]}}')!;
    feed.apply(frame, {});
    expect(feed.errors, ['source']);
    expect(feed.catalog['PCB']!.single.symbol, 'A');
    tick(1, 1);
    expect(feed.catalog['PCB']!.single.symbol, 'A');
    expect(feed.errors, isEmpty);
  });
}
