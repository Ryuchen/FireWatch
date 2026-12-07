import unittest
from uuid import uuid4

from fastapi.testclient import TestClient

from server import app


def user_headers(token, user_id):
    """Desktop clients cannot keep an httponly cookie, so the session travels in a header."""
    return {'x-firewatch-session': token, 'X-FireWatch-Client': 'user:' + user_id}


def register(client, broker, name):
    username = f'{uuid4().hex[:8]}@example.com'
    registered = client.post('/api/identity/register',
                             json={'username': username, 'password': 'passw0rd123', 'broker': broker, 'name': name})
    assert registered.status_code == 201, registered.text
    workspace = client.get('/api/identity/session').json()  # TestClient 的 cookie jar 带上刚种的会话
    assert workspace['user'], workspace.text
    return username, registered.json()['session'], workspace['user']['id'], workspace['accounts'][0]


class WalletChainTests(unittest.TestCase):
    """钱包 → 证券账户 → 成交 must be one accounted chain, not three disconnected ledgers."""

    def setUp(self):
        self.client = self.enterContext(TestClient(app))
        self.url = '/api/paper'
        self.account = {'account': 'chain-a'}
        self.headers = {'X-FireWatch-Client': str(uuid4())}

    def post(self, path, payload, status=200):
        response = self.client.post(self.url + path, params=self.account, headers=self.headers, json=payload)
        self.assertEqual(response.status_code, status, response.text)
        return response.json()

    def get(self, path, status=200):
        response = self.client.get(self.url + path, params=self.account, headers=self.headers)
        self.assertEqual(response.status_code, status, response.text)
        return response.json()

    def test_wallet_topup_replays_without_double_credit(self):
        key = str(uuid4())
        first = self.post('/wallet', {'currency': 'CNY', 'direction': 'topup', 'amount': '50000', 'request_id': key})
        self.assertEqual(first['wallets'], [{'currency': 'CNY', 'balance': 5000000, 'contributed': 5000000}])
        replay = self.post('/wallet', {'currency': 'CNY', 'direction': 'topup', 'amount': '50000', 'request_id': key})
        self.assertEqual(replay['wallets'], first['wallets'])
        self.assertEqual(replay['items'], first['items'])
        other = self.post('/wallet', {'currency': 'CNY', 'direction': 'withdraw', 'amount': '50000',
                                      'request_id': key}, status=409)
        self.assertEqual(other['detail'], '此流水号已用于其他操作')

    def test_wallet_withdraw_cannot_go_negative(self):
        self.post('/wallet', {'currency': 'USD', 'direction': 'topup', 'amount': '10', 'request_id': str(uuid4())})
        self.post('/wallet', {'currency': 'USD', 'direction': 'withdraw', 'amount': '10.01',
                              'request_id': str(uuid4())}, status=409)
        back = self.post('/wallet', {'currency': 'USD', 'direction': 'withdraw', 'amount': '4',
                                     'request_id': str(uuid4())})
        self.assertEqual(back['wallets'][0]['balance'], 600)
        self.assertEqual(back['items'][0]['route'], 'withdraw')
        self.assertEqual(self.get('/wallet')['items'][0]['route'], 'withdraw')
        self.post('/wallet', {'currency': 'CNY', 'direction': 'donate', 'amount': '1',
                              'request_id': str(uuid4())}, status=422)

    def test_wallet_funds_the_account_then_a_fill_consumes_it(self):
        self.post('/wallet', {'currency': 'CNY', 'direction': 'topup', 'amount': '5000', 'request_id': str(uuid4())})
        key = str(uuid4())
        deposit = self.post('/transfers', {'currency': 'CNY', 'direction': 'deposit', 'amount': '2000',
                                           'route': 'wallet', 'request_id': key})
        self.assertEqual(deposit['wallets'][0]['cash'], 200000)
        wallet = self.get('/wallet')
        self.assertEqual(wallet['wallets'][0]['balance'], 300000)
        self.assertEqual(wallet['items'][0]['route'], 'to_account')
        self.post('/transfers', {'currency': 'CNY', 'direction': 'deposit', 'amount': '2000',
                                 'route': 'wallet', 'request_id': key})
        self.assertEqual(self.get('/wallet')['wallets'][0]['balance'], 300000)
        buy = self.post('/fills', {'request_id': str(uuid4()), 'symbol': '002815', 'side': 'buy',
                                   'quantity': 100, 'price': '10', 'fee': '5'})
        self.assertEqual(buy['wallets'][0]['cash'], 99500)
        self.assertEqual(buy['positions'][0]['quantity'], 100)
        self.post('/transfers', {'currency': 'CNY', 'direction': 'withdraw', 'amount': '995',
                                 'route': 'wallet', 'request_id': str(uuid4())})
        self.assertEqual(self.get('/wallet')['wallets'][0]['balance'], 300000 + 99500)
        self.assertEqual(self.get('/wallet')['items'][0]['route'], 'from_account')

    def test_deposit_from_wallet_needs_wallet_balance_and_a_known_route(self):
        self.post('/transfers', {'currency': 'HKD', 'direction': 'deposit', 'amount': '1000',
                                 'route': 'wallet', 'request_id': str(uuid4())}, status=409)
        self.post('/transfers', {'currency': 'CNY', 'direction': 'deposit', 'amount': '1',
                                 'route': 'ledger', 'request_id': str(uuid4())}, status=422)
        external = self.post('/transfers', {'currency': 'CNY', 'direction': 'deposit', 'amount': '300',
                                            'request_id': str(uuid4())})
        self.assertEqual(external['wallets'][0]['cash'], 30000)
        self.assertEqual(self.get('/wallet')['wallets'], [])

    def test_session_header_authenticates_without_a_cookie(self):
        username, token, user, account = register(self.client, '华泰证券', '仿真账户')
        self.client.cookies.clear()  # 桌面客户端没有 cookie，只有本地存的 token
        session = self.client.get('/api/identity/session', headers=user_headers(token, user))
        self.assertEqual(session.status_code, 200, session.text)
        self.assertEqual(session.json()['user']['username'], username)
        self.assertEqual(session.json()['accounts'][0]['id'], account['id'])
        self.client.post('/api/identity/logout', headers=user_headers(token, user), json={})
        self.assertIsNone(self.client.get('/api/identity/session', headers=user_headers(token, user)).json()['user'])

    def test_bound_chain_reports_broker_rules(self):
        username, token, user, account = register(self.client, '华泰证券', '仿真账户')
        headers = user_headers(token, user)
        self.client.put(f'/api/identity/accounts/{account["id"]}/fees', headers=headers,
                        json={'buy_bps': 2.5, 'sell_bps': 2.5, 'minimum': 500})
        chain = self.client.get('/api/paper/chain', params={'account': account['id']}, headers=headers)
        self.assertEqual(chain.status_code, 200, chain.text)
        body = chain.json()
        self.assertTrue(body['bound'])
        self.assertEqual(body['broker'], {'id': account['id'], 'name': '仿真账户', 'broker': '华泰证券',
                                          'buy_bps': 2.5, 'sell_bps': 2.5, 'minimum': 500})
        self.assertEqual(body['wallet']['wallets'], [])
        self.assertEqual(body['account']['positions'], [])
        self.assertEqual(self.client.get('/api/paper/chain', params={'account': account['id']},
                                         headers={'X-FireWatch-Client': str(uuid4())}).status_code, 409)  # 登录用户已变化

    def test_unbound_chain_stays_local(self):
        body = self.get('/chain')
        self.assertFalse(body['bound'])
        self.assertIsNone(body['broker'])


class WalletFundedOrders(unittest.TestCase):
    def test_fee_rules_apply_to_a_wallet_funded_order(self):
        client = self.enterContext(TestClient(app))
        _, token, user, account = register(client, '中信证券', '资金账户')
        headers = user_headers(token, user)
        client.put(f'/api/identity/accounts/{account["id"]}/fees', headers=headers,
                   json={'buy_bps': 50, 'sell_bps': 50, 'minimum': 1000})
        client.post('/api/paper/wallet', params={'account': account['id']}, headers=headers,
                    json={'currency': 'CNY', 'direction': 'topup', 'amount': '40000', 'request_id': str(uuid4())})
        client.post('/api/paper/transfers', params={'account': account['id']}, headers=headers,
                    json={'currency': 'CNY', 'direction': 'deposit', 'amount': '40000', 'route': 'wallet',
                          'request_id': str(uuid4())})
        small = client.post('/api/paper/fills', params={'account': account['id']}, headers=headers,
                            json={'request_id': str(uuid4()), 'symbol': '600519', 'side': 'buy',
                                  'quantity': 100, 'price': '100'}).json()
        self.assertEqual(small['fills'][0]['fee'], 5000)  # 成交额 1 万 × 万分之 50 = 50 元，高于最低 10 元
        self.assertEqual(small['wallets'][0]['cash'], 2995000)
        big = client.post('/api/paper/fills', params={'account': account['id']}, headers=headers,
                          json={'request_id': str(uuid4()), 'symbol': '600519', 'side': 'buy',
                                'quantity': 200, 'price': '100'}).json()
        self.assertEqual(big['fills'][0]['fee'], 10000)  # 成交额 2 万 → 100 元
        self.assertEqual(big['wallets'][0]['cash'], 985000)
        minimum = client.post('/api/paper/fills', params={'account': account['id']}, headers=headers,
                              json={'request_id': str(uuid4()), 'symbol': '600519', 'side': 'sell',
                                    'quantity': 20, 'price': '100'}).json()
        self.assertEqual(minimum['fills'][0]['fee'], 1000)  # 成交额 2000 元 × 万分之 50 = 10 元，等于最低费用
        self.assertEqual(minimum['wallets'][0]['cash'], 1184000)
        self.assertEqual(minimum['wallets'][0]['realized'], -2000)  # 卖出所得减掉摊到 20 股上的加权成本（含手续费）
        chain = client.get('/api/paper/chain', params={'account': account['id']}, headers=headers).json()
        self.assertEqual(chain['wallet']['wallets'][0]['balance'], 0)
        self.assertEqual([row['route'] for row in chain['wallet']['items']], ['to_account', 'topup'])
        self.assertEqual(chain['account']['fills'][0]['symbol'], 'sh600519')


if __name__ == '__main__':
    unittest.main()
