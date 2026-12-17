import hashlib
import hmac
import json
import os
import sys
import time
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import hako_finance_monitor as monitor
import hako_market_sync as sync


class LongbridgeTests(unittest.TestCase):
    def setUp(self):
        env = patch.dict(os.environ, {'LONGBRIDGE_HTTP_URL': 'https://quotes.invalid/',
                                      'LONGBRIDGE_APP_KEY': 'key', 'LONGBRIDGE_APP_SECRET': 'secret',
                                      'LONGBRIDGE_ACCESS_TOKEN': 'token', 'HAKO_MARKET_USER_AGENT': 'fixture'}, clear=True)
        env.start()
        self.addCleanup(env.stop)
        self.target = dict(kind='latest', symbol='510300.SH', exchange='XSHG', currency='CNY', assetType='etf',
                           fromDate='2026-12-11', throughDate='2026-12-11')
        self.row = dict(symbol='510300.SH', trade_status=0, last_done='4.25', prev_close='4.1',
                        timestamp=str(int(datetime(2026, 12, 11, 2, tzinfo=timezone.utc).timestamp())))
        self.payload = {'code': 0, 'data': {'secu_quote': [self.row]}}

    def test_signature_on_actual_post_for_both_tasks(self):
        for http in (sync.HTTP(time.monotonic()+60), monitor.HTTP()):
            with self.subTest(client=type(http)), patch.object(http.opener, 'open') as opened:
                opened.return_value.__enter__.return_value.read.return_value = json.dumps(self.payload).encode()
                if isinstance(http, sync.HTTP):
                    rows, complete = sync.Providers(http).fetch(self.target)
                    self.assertFalse(complete)
                    self.assertEqual(rows[0]['value'], '4.25')
                    self.assertEqual(rows[0]['observedAt'], '2026-12-11T02:00:00Z')
                else:
                    job = self.job()
                    with patch.object(monitor, 'confirm_date') as confirm:
                        result = monitor.fetch_quote(http, job)
                    self.assertEqual(result['source'], 'longbridge')
                    self.assertEqual(result['previousClose'], '4.1')
                    confirm.assert_called_once()
                req = opened.call_args.args[0]
                self.assertEqual(req.full_url, 'https://quotes.invalid/v1/quote/quotes')
                self.assertEqual(req.get_method(), 'POST')
                self.assertEqual(json.loads(req.data), {'symbol': ['510300.SH']})
                self.assertEqual(req.get_header('X-papertrading'), 'true')
                self.assertEqual(req.get_header('Authorization'), 'token')
                stamp = req.get_header('X-timestamp')
                signed = 'authorization;x-api-key;x-timestamp'
                canonical = f'POST|/v1/quote/quotes||authorization:token\nx-api-key:key\nx-timestamp:{stamp}\n|{signed}|{hashlib.sha1(req.data).hexdigest()}'
                message = 'HMAC-SHA256|' + hashlib.sha1(canonical.encode()).hexdigest()
                digest = hmac.new(b'secret', message.encode(), hashlib.sha256).hexdigest()
                self.assertEqual(req.get_header('X-api-signature'), f'HMAC-SHA256 SignedHeaders={signed}, Signature={digest}')

    def job(self):
        now = int(time.time())
        return dict(instrument=dict(self.target, market='CN_A'), scheduledAt=now*1000, expiresAt=(now+300)*1000,
                    tradeDate=datetime.now(sync.ZoneInfo('Asia/Shanghai')).date().isoformat(), quoteKind='price')

    def test_monitor_validates_source_time_symbol_and_status(self):
        http = Mock()
        http.call.return_value = self.payload
        for change in [dict(timestamp=str(int(time.time())-360)), dict(symbol='159941.SZ'),
                       dict(trade_status=1), dict(timestamp=None)]:
            with patch.dict(self.row, change), self.assertRaises(monitor.MonitorError):
                monitor.fetch_quote(http, self.job())
        self.assertEqual(http.call.call_count, 4)

    def test_exchange_mapping_and_raw_daily_prices(self):
        for raw, venue, currency, expected in [('000001', 'SZSE', 'CNY', '000001.SZ'), ('00700.HK', 'HK_CONNECT', 'HKD', '700.HK'),
                                              ('SPY', 'ARCX', 'USD', 'SPY.US'), ('AAPL.US', 'XNAS', 'USD', 'AAPL.US')]:
            with self.subTest(symbol=raw):
                http = Mock()
                ts = int(datetime(2026, 12, 11, 8, tzinfo=timezone.utc).timestamp())
                http.request.return_value = {'code': 0, 'data': {'symbol': expected, 'candlesticks': [{'timestamp': ts, 'close': '30.15'}]}}
                target = dict(self.target, kind='daily_close', symbol=raw, exchange=venue, currency=currency)
                rows, complete = sync.Providers(http).fetch(target)
                self.assertTrue(complete)
                self.assertEqual(rows[0]['date'], '2026-12-11')
                body = http.request.call_args.kwargs['body']
                self.assertEqual(body['symbol'], expected)
                self.assertEqual(body['adjust_type'], 0)
                self.assertEqual(body['date_request'], {'start_date': '20261211', 'end_date': '20261211'})

    def test_history_splits_long_ranges_and_checks_response(self):
        http = Mock()
        data = {'symbol': self.target['symbol'], 'candlesticks': []}
        http.request.return_value = {'code': 0, 'data': data}
        target = dict(self.target, kind='daily_close', fromDate='2023-12-11')
        provider = sync.Providers(http)
        provider.fetch(target)
        self.assertEqual(http.request.call_count, 2)
        data['candlesticks'] = [dict(timestamp=self.row['timestamp'], close='4')]
        with self.assertRaises(sync.SyncError):
            provider.fetch(target)

    def test_no_regional_fallback_or_config_leak(self):
        http = Mock()
        provider = sync.Providers(http, 'old-key', 'old-token')
        for key, value in [('LONGBRIDGE_HTTP_URL', 'http://quotes.invalid'), ('LONGBRIDGE_APP_SECRET', ''),
                           ('HAKO_EQUITY_PROVIDER', 'typo')]:
            with patch.dict(os.environ, {key: value}), self.assertRaises(sync.SyncError):
                provider.fetch(self.target)
        http.request.assert_not_called()
        http.request.return_value = {'code': 403, 'message': 'PRIVATE'}
        with self.assertRaises(sync.SyncError) as error:
            provider.fetch(self.target)
        self.assertNotIn('PRIVATE', str(error.exception))
        self.assertEqual(http.request.call_count, 1)
