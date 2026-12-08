from datetime import datetime
import unittest
from unittest.mock import patch
from uuid import uuid4

from fastapi.testclient import TestClient

from server import app


class PaperTradingTests(unittest.TestCase):
    def setUp(self):
        self.client = self.enterContext(TestClient(app))
        self.url = '/api/paper'
        self.account = {'account': 'research-a'}
        self.headers = {'X-FireWatch-Client': str(uuid4())}

    def post(self, path, payload, status=200):
        response = self.client.post(self.url + path, params=self.account, headers=self.headers, json=payload)
        self.assertEqual(response.status_code, status, response.text)
        return response.json()

    def trade(self, **data):
        return {'request_id': str(uuid4()), 'symbol': '002815', 'side': 'buy',
                'quantity': 100, 'price': '10', 'fee': '5', **data}

    def test_cash_weighted_cost_and_retries_are_consistent(self):
        self.post('/fund', {'currency': 'CNY', 'initial': '10000'})
        buy = self.trade(anchor='branch:original', note='验证突破')
        first = self.post('/fills', buy)
        self.assertEqual(first['wallets'][0]['cash'], 899500)
        self.assertEqual(first['positions'][0]['basis'], 100500)
        self.assertEqual(self.post('/fills', buy), first)
        self.post('/fills', self.trade(price='12'))
        sell = self.post('/fills', self.trade(side='sell', quantity=50, price='13', fee='2'))
        self.assertEqual(sell['positions'][0], {'symbol': 'sz002815', 'currency': 'CNY', 'quantity': 150, 'basis': 165750})
        self.assertEqual(sell['wallets'][0]['cash'], 843800)
        self.assertEqual(sell['wallets'][0]['realized'], 9550)
        self.assertEqual(sell['fills'][-1]['anchor'], 'branch:original')
        self.post('/fills', self.trade(side='sell', quantity=151), status=409)
        self.post('/fills', self.trade(quantity=5000), status=409)
        current = self.client.get(self.url, params=self.account, headers=self.headers).json()
        self.assertEqual(current, sell)
        closed = self.post('/fills', self.trade(side='sell', quantity=150, price='13', fee='0'))
        self.assertFalse(closed['positions'])
        self.assertEqual(closed['wallets'][0]['realized'], 38800)

    def test_closed_cycles_link_exact_fills_and_exclude_open_positions(self):
        def ledger(path, **filters):
            response = self.client.get(self.url + path, params={**self.account, "currency": "CNY", **filters},
                                       headers=self.headers)
            self.assertEqual(response.status_code, 200, response.text)
            return response.json()

        self.post('/fund', {'currency': 'CNY', 'initial': '20000'})
        self.post('/fills', self.trade())
        self.post('/fills', self.trade(side='sell', quantity=40, price='13', fee='2'))
        self.post('/fills', self.trade(symbol='600018', quantity=1))
        self.assertEqual(ledger('/closures')['closures'], [])
        self.post('/fills', self.trade(quantity=40, price='12', fee='3'))
        final_order = self.trade(side='sell', quantity=100, price='11', fee='1')
        self.post('/fills', final_order)
        self.post('/fills', final_order)
        self.post('/fills', self.trade())
        self.post('/fills', self.trade(side='sell', price='9'))
        newer, older = ledger('/closures')['closures']
        self.assertEqual((newer['profit'], older['profit']), (-11000, 12900))
        self.assertEqual((older['cost'], older['proceeds'], older['fees'], older['quantity']), (148800,161700,1100,140))
        details = ledger('/fills', symbol='002815.SZ', first=older['first_id'], last=older['last_id'])['fills']
        self.assertEqual(len(details), 4)
        self.assertEqual(sum(row['realized'] or 0 for row in details), older['profit'])
        self.assertEqual(len(ledger('/fills', side='sell', symbol='002815.SZ')['fills']), 3)
        self.assertEqual(ledger('/closures', before=newer['last_id'])['closures'], [older])
        self.assertFalse(ledger('/closures', account='other')['closures'])
        self.assertFalse(ledger('/fills', currency='USD')['fills'])

    def test_snapshot_daily_activity_uses_all_fills_and_exchange_local_dates(self):
        with patch('firewatch_paper.datetime', wraps=datetime) as clock:
            clock.now.return_value = datetime.fromisoformat('2026-12-02T15:59:59+00:00')
            self.post('/fund', {'currency': 'CNY', 'initial': '10000'})
            self.post('/fund', {'currency': 'USD', 'initial': '10000'})
            self.post('/fills', self.trade(quantity=100))
            clock.now.return_value = datetime.fromisoformat('2026-12-03T02:00:00+00:00')
            for _ in range(31):
                self.post('/fills', self.trade(quantity=1, price='2', fee='0.5'))
            self.post('/fills', self.trade(quantity=5, side='sell', price='3', fee='1'))
            self.post('/fills', self.trade(symbol='AAPL', quantity=1, price='10', fee='1'))
            self.post('/transfers', {'currency': 'CNY', 'direction': 'deposit', 'amount': '100', 'request_id': str(uuid4())})
            async def imported_income():
                db = app.state.paper.db
                owner = self.headers['X-FireWatch-Client']
                with db:
                    db.execute("""INSERT INTO paper_transfers(client,account,currency,request,delta,balance,created_at)
                        VALUES(?,?,'CNY','broker-import:gw:income:fixture',325,0,'2026-12-03')""", (owner, 'research-a'))
                    db.execute("UPDATE paper_wallets SET cash=cash+325 WHERE client=? AND account=? AND currency='CNY'",
                               (owner, 'research-a'))

            self.client.portal.call(imported_income)
            snapshot = self.client.get(self.url, params=self.account, headers=self.headers).json()
            self.assertEqual(len(snapshot['fills']), 30)
            self.assertEqual(snapshot['daily'], {
                'CNY': {'day': '2026-12-03', 'trades': [{'symbol': 'sz002815', 'shares': 26, 'cash': -6350}], 'income': 325},
                'USD': {'day': '2026-12-02', 'trades': [{'symbol': 'AAPL', 'shares': 1, 'cash': -1100}], 'income': 0},
            })
            cny = next(row for row in snapshot['wallets'] if row['currency'] == 'CNY')
            self.assertEqual(cny['net_contributions'], 1010000)
            clock.now.return_value = datetime.fromisoformat('2026-12-03T15:00:00+00:00')
            snapshot = self.client.get(self.url, params=self.account, headers=self.headers).json()
            self.assertEqual(snapshot['daily']['USD'], {'day': '2026-12-03', 'trades': [], 'income': 0})
            other = self.client.get(self.url, params={'account': 'paper-other'}, headers=self.headers).json()
            self.assertEqual(other['daily'], {})

    def sorted_page(self, path, **filters):
        response = self.client.get(self.url + path, params={**self.account, "currency": "CNY", **filters},
                                   headers=self.headers)
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    @patch('firewatch_paper.PAGE', 2)
    def test_sorted_fills_stay_on_snapshot_with_stable_ties_and_nulls_last(self):
        self.post('/fund', {'currency': 'CNY', 'initial': '10000'})
        orders = []
        for price in ('10', '2', '2', '100', '2'):
            orders.append(self.post('/fills', self.trade(quantity=1, price=price, fee='0'))['fills'][0])
        first = self.sorted_page('/fills', order='price', direction='asc')
        def ids(page):
            return [row['id'] for row in page['fills']]
        self.assertEqual(ids(first), [orders[4]['id'], orders[2]['id']])
        fresh = self.post('/fills', self.trade(quantity=1, price='1', fee='0'))['fills'][0]
        second = self.sorted_page('/fills', order='price', direction='asc', through=first['through'], offset=first['next'])
        third = self.sorted_page('/fills', order='price', direction='asc', through=second['through'], offset=second['next'])
        self.assertEqual(ids(second), [orders[1]['id'], orders[0]['id']])
        self.assertEqual(ids(third), [orders[3]['id']])
        self.assertIsNone(third['next'])
        self.assertEqual(ids(self.sorted_page('/fills'))[0], fresh['id'])
        sell = self.post('/fills', self.trade(side='sell', quantity=1, price='20'))['fills'][0]
        for direction in ('desc', 'asc'):
            with self.subTest(direction=direction):
                rows = self.sorted_page('/fills', order='realized', direction=direction)['fills']
                self.assertEqual(rows[0]['id'], sell['id'])
                self.assertIsNone(rows[1]['realized'])
        invalid = self.client.get(self.url + '/fills', params={**self.account, 'order': 'note', 'direction': 'asc'},
                                  headers=self.headers)
        self.assertEqual(invalid.status_code, 422)

    @patch('firewatch_paper.PAGE', 2)
    def test_sorting_closures_and_transfers_keeps_signed_values_and_scope(self):
        self.post('/fund', {'currency': 'CNY', 'initial': '10000'})
        for price in ('30', '2', '12'):
            self.post('/fills', self.trade(quantity=1, fee='0'))
            self.post('/fills', self.trade(quantity=1, price=price, side='sell', fee='0'))
        first = self.sorted_page('/closures', order='profit', direction='asc')
        second = self.sorted_page('/closures', order='profit', direction='asc', through=first['through'], offset=first['next'])
        self.assertEqual([row['profit'] for row in first['closures'] + second['closures']], [-800, 200, 2000])
        self.assertFalse(self.sorted_page('/closures', order='profit', direction='asc', symbol='600018.SH')['closures'])
        for direction, amount in (('withdraw', '20'), ('deposit', '15'), ('withdraw', '100')):
            self.post('/transfers', {'currency': 'CNY', 'direction': direction, 'amount': amount,
                                     'request_id': str(uuid4())})
        first = self.sorted_page('/transfers', order='delta', direction='asc')
        second = self.sorted_page('/transfers', order='delta', direction='asc', through=first['through'], offset=first['next'])
        self.assertEqual([row['delta'] for row in first['items'] + second['items']], [-10000, -2000, 1500])
        self.assertEqual(self.sorted_page('/transfers')['items'][1]['delta'], 1500)

    def test_scope_currency_snapshot_and_account_deletion(self):
        self.post('/fund', {'currency': 'USD', 'initial': '1000'})
        self.post('/fills', self.trade(), status=409)
        stamp = '2026-11-27T20:59:59+00:00'
        with patch('server.Market.quote_at', return_value={'price': 10.0}) as lookup:
            trade = self.trade(symbol='AAPL', quantity=1, price='10', quote_as_of=stamp)
            filled = self.post('/fills', trade)
            lookup.assert_called_once_with('AAPL', stamp)
            self.assertEqual(filled['fills'][0]['quote_as_of'], stamp)
            self.post('/fills', {**trade, 'request_id': str(uuid4()), 'price': '9'}, status=409)
        other = self.client.get(self.url, params={'account': 'research-b'}, headers=self.headers).json()
        self.assertFalse(other['positions'])
        foreign = self.client.get(self.url, params=self.account, headers={**self.headers, 'Origin': 'https://example.com'})
        self.assertEqual(foreign.status_code, 403)
        self.assertEqual(self.client.request('DELETE', self.url + '/account', params=self.account,
                                             headers=self.headers, json={}).status_code, 200)
        self.assertEqual(self.client.get(self.url, params=self.account, headers=self.headers).json(), other)

    def test_report_can_open_an_older_fill_by_id_only_in_its_own_account(self):
        self.post('/fund', {'currency': 'CNY', 'initial': '100000'})
        first = self.post('/fills', self.trade(note='old record'))['fills'][0]
        for _ in range(31):
            self.post('/fills', self.trade(quantity=1))
        self.assertNotIn(first['id'], [row['id'] for row in self.client.get(
            self.url, params=self.account, headers=self.headers).json()['fills']])
        url = f"{self.url}/fills/{first['id']}"
        self.assertEqual(self.client.get(url, params=self.account, headers=self.headers).json(), first)
        self.assertEqual(self.client.get(url, params={'account': 'research-b'}, headers=self.headers).status_code, 404)
        self.assertEqual(self.client.get(url, params=self.account,
                                         headers={'X-FireWatch-Client': str(uuid4())}).status_code, 404)

    def test_station_brief_reads_current_account_and_links_realized_fill(self):
        self.post('/fund', {'currency': 'CNY', 'initial': '10000'})
        self.post('/fills', self.trade(price='10', fee='0'))
        fill = self.post('/fills', self.trade(side='sell', quantity=40, price='12', fee='0'))['fills'][0]

        async def bars(research, symbol, period, adjustment, at):
            rows = [dict(time='2026-11-26', close=10, high=11, low=9, volume=100),
                    dict(time='2026-11-27', close=11, high=12, low=10, volume=120)]
            return rows, adjustment, 'https://ifzq.gtimg.cn/sample', None

        with patch('server.MarketResearch.series', bars):
            request = {'kind': 'post', 'boards': [], 'watch': []}
            report = self.client.post('/api/station/briefs', params=self.account, headers=self.headers, json=request).json()
            other = self.client.post('/api/station/briefs', params={'account': 'research-b'}, headers=self.headers, json=request).json()
        self.assertEqual(report['positions'][0]['quantity'], 60)
        self.assertEqual(report['positions'][0]['fill_id'], fill['id'])
        self.assertEqual(report['wallets'][0]['realized'], 8000)
        self.assertEqual(report['wallets'][0]['unrealized'], 6000)
        self.assertEqual(report['wallets'][0]['total_return'], 14000)
        self.assertEqual(other['wallets'], [])
        self.assertEqual(other['fills'], [])
