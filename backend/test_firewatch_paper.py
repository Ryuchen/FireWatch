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
