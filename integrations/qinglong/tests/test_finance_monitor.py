import importlib.util
import json
from pathlib import Path
import sys
import unittest
from datetime import datetime, timezone, timedelta
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
spec = importlib.util.spec_from_file_location('finance_monitor', Path(__file__).resolve().parents[1] / 'hako_finance_monitor.py')
monitor = importlib.util.module_from_spec(spec)
spec.loader.exec_module(monitor)


class FinanceMonitorTests(unittest.TestCase):
    def setUp(self):
        environment = patch.dict(monitor.os.environ, {'HAKO_MARKET_USER_AGENT': 'Fixture-Qinglong/1.0'})
        environment.start()
        self.addCleanup(environment.stop)
        sources = patch.object(monitor.market_sync, 'MARKET_SOURCES')
        self.sources = sources.start()
        self.addCleanup(sources.stop)
        self.sources.read_text.return_value = json.dumps({'tushare': 'https://tushare.invalid/api', 'twelve': 'https://twelve.invalid/api'})

    def job(self):
        now = datetime.now(timezone.utc)
        return {'id': 'check', 'claimToken': 'claim', 'tradeDate': now.astimezone(monitor.ZoneInfo('Asia/Shanghai')).date().isoformat(),
                'scheduledAt': int(now.timestamp() * 1000), 'expiresAt': int(now.timestamp()*1000)+300000, 'instrument': {'market': 'CN_A', 'symbol': '600036.SH', 'assetType': 'stock', 'exchange': 'SH', 'currency': 'CNY'}}

    def test_provider_error_never_repeats_market_fetch(self):
        calls = []
        class Hako:
            def call(self, path, body, **options):
                calls.append((path, body, options))
        with patch.object(monitor, 'fetch_quote', side_effect=monitor.MonitorError('provider_unavailable')) as fetch:
            monitor.process_check(None, Hako(), self.job())
            self.assertEqual(fetch.call_count, 1)
        self.assertEqual(calls[0][1]['status'], 'failed')
        self.assertTrue(calls[0][2]['report'])

    def test_hong_kong_without_quote_date_does_not_use_retrieval_time(self):
        job = self.job(); job['instrument']['market'] = 'HK'; job['instrument']['symbol'] = '00700.HK'
        class HTTP:
            def call(self, *args, **options):
                return {'code': 0, 'data': {'fields': ['ts_code', 'close', 'pre_close'], 'items': [['00700.HK', '500', '490']]}}
        with patch.dict(monitor.os.environ, {'TUSHARE_TOKEN': 'test'}, clear=True):
            with self.assertRaises(monitor.MonitorError) as error:
                monitor.fetch_quote(HTTP(), job)
            self.assertEqual(error.exception.code, 'date_unconfirmed')

    def test_old_market_date_is_rejected(self):
        with self.assertRaises(monitor.MonitorError):
            monitor.confirm_date(self.job(), datetime(2000, 1, 1, tzinfo=timezone.utc))

    def test_bark_transport_uncertain_is_reported_unknown(self):
        results = []
        class HTTP:
            def call(self, *args, **options):
                self.body = options['body']; raise monitor.MonitorError('receipt_unconfirmed')
        class Hako:
            def call(self, path, body, **options): results.append(body)
        http = HTTP()
        with patch.dict(monitor.os.environ, {'BARK_URL': 'https://bark.invalid', 'BARK_DEVICE_KEY': 'test'}):
            monitor.process_bark(http, Hako(), {'id': 'delivery', 'claimToken': 'lease', 'event': {'importance': 'critical', 'title': 'Stock', 'body': 'Open'}})
        self.assertEqual(http.body['level'], 'critical')
        self.assertEqual(results[0]['status'], 'unknown')

    def test_price_precision_does_not_round_thresholds(self):
        self.assertEqual(monitor.price('35.000010'), '35.00001')
        for value in ('0', '-1', 'nan', '1.0000001'):
            with self.assertRaises(monitor.MonitorError): monitor.price(value)

    def test_one_quote_contains_both_price_and_previous_close(self):
        job = self.job()
        requests = []
        class HTTP:
            def call(self, *args, **options):
                requests.append(options)
                return {'code': 0, 'data': {'fields': ['ts_code', 'close', 'pre_close', 'trade_time'],
                        'items': [['600036.SH', '38', '40', datetime.now(monitor.ZoneInfo('Asia/Shanghai')).isoformat()]]}}
        with patch.dict(monitor.os.environ, {'TUSHARE_TOKEN': 'test'}, clear=True):
            result = monitor.fetch_quote(HTTP(), job)
        self.assertEqual(len(requests), 1)
        self.assertEqual(result['price'], '38')
        self.assertEqual(result['previousClose'], '40')
        self.assertNotIn('open', requests[0]['body']['fields'].split(','))

    def test_us_quote_uses_last_quote_time_instead_of_daily_bar_open(self):
        job = self.job(); job['instrument'].update(market='US', symbol='TLT', exchange='XNMS', currency='USD')
        job['tradeDate'] = datetime.now(monitor.ZoneInfo('America/New_York')).date().isoformat()
        class HTTP:
            def call(self, *args, **options):
                return {'symbol': 'TLT', 'mic_code': 'XNMS', 'currency': 'USD', 'is_market_open': True,
                        'timestamp': 1000000000, 'last_quote_at': int(datetime.now(timezone.utc).timestamp()),
                        'open': '90', 'close': '81.07', 'previous_close': '82'}
        with patch.dict(monitor.os.environ, {'TWELVE_DATA_API_KEY': 'test'}, clear=True):
            result = monitor.fetch_quote(HTTP(), job)
        self.assertEqual(result['price'], '81.07')
        self.assertEqual(result['previousClose'], '82')

    def test_mainland_etf_uses_only_confirmed_daily_close(self):
        job = self.job(); job['instrument'].update(symbol='510300.SH', assetType='etf')
        close = datetime(2026, 12, 11, 15, tzinfo=monitor.ZoneInfo('Asia/Shanghai'))
        job.update(quoteKind='close', tradeDate='2026-12-11', scheduledAt=int((close+timedelta(hours=1)).timestamp()*1000), expiresAt=int((close+timedelta(hours=9)).timestamp()*1000))
        requests = []
        class HTTP:
            def call(self, *args, **options):
                requests.append(options['body'])
                return {'code': 0, 'data': {'fields': ['ts_code', 'close', 'pre_close', 'trade_date'],
                        'items': [['510300.SH', '4', '3.9', '20261211']]}}
        with patch.dict(monitor.os.environ, {'TUSHARE_TOKEN': 'test'}, clear=True), patch.object(monitor.time, 'time', return_value=(close+timedelta(hours=2)).timestamp()):
            result = monitor.fetch_quote(HTTP(), job)
            self.assertEqual(requests[0]['api_name'], 'fund_daily')
            self.assertEqual(result['sourceTime'], close.astimezone(timezone.utc).isoformat(timespec='seconds'))
            job['quoteKind'] = 'price'
            with self.assertRaises(monitor.MonitorError): monitor.fetch_quote(HTTP(), job)
            self.assertEqual(len(requests), 1, 'An old intraday ETF job must not call a realtime provider')

    def test_stale_quote_and_expired_slot_skip_alert(self):
        with self.assertRaises(monitor.MonitorError) as error:
            monitor.confirm_date(self.job(), datetime.now(timezone.utc)-timedelta(minutes=6))
        self.assertEqual(error.exception.code, 'stale_quote')
        job = self.job(); job['expiresAt'] = 1
        with self.assertRaises(monitor.MonitorError) as error:
            monitor.fetch_quote(None, job)
        self.assertEqual(error.exception.code, 'slot_expired')

    def test_monitor_reuses_sync_endpoints_without_monitor_environment(self):
        with patch.dict(monitor.os.environ, {}, clear=True):
            self.assertEqual(monitor.provider_endpoint('tushare'), monitor.market_sync.provider_endpoint('tushare'))
            self.assertEqual(monitor.provider_endpoint('twelve', '/quote'), 'https://twelve.invalid/api/quote')
        self.sources.read_text.side_effect = FileNotFoundError()
        with self.assertRaises(monitor.MonitorError) as error:
            monitor.provider_endpoint('tushare')
        self.assertEqual(error.exception.code, 'credentials_missing')

    def test_monitor_reuses_sync_proxy_setting(self):
        with patch.dict(monitor.os.environ, {'HAKO_MARKET_USE_PROXY': '1', 'HAKO_MARKET_USER_AGENT': 'Fixture-Qinglong/1.0'}, clear=True), patch.object(monitor, 'ProxyHandler') as handler:
            monitor.HTTP()
        handler.assert_called_once_with()


    def test_monitor_sends_shared_user_agent_and_keeps_auth_headers(self):
        with patch.dict(monitor.os.environ, {'HAKO_MARKET_USER_AGENT': 'Custom-Qinglong/3.0'}, clear=True):
            http = monitor.HTTP()
        requests = []
        class Response:
            def __enter__(self): return self
            def __exit__(self, *args): pass
            def read(self, limit): return b'{}'
        class Opener:
            def open(self, request, timeout):
                requests.append(request)
                return Response()
        http.opener = Opener()
        http.call('https://fixture.invalid', headers={'Authorization': 'Bearer fixture'})
        self.assertEqual(requests[0].get_header('User-agent'), 'Custom-Qinglong/3.0')
        self.assertEqual(requests[0].get_header('Authorization'), 'Bearer fixture')
        with patch.dict(monitor.os.environ, {}, clear=True):
            with self.assertRaises(monitor.MonitorError) as error: monitor.HTTP()
            self.assertEqual(error.exception.code, 'user_agent_invalid')


if __name__ == '__main__':
    unittest.main()
