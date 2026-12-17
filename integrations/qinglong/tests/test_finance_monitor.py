import importlib.util
import json
import io
import socket
import ssl
from contextlib import redirect_stdout
from urllib.error import HTTPError, URLError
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
        sources = patch.dict(monitor.market_sync.PROVIDER_ENDPOINTS, {'tushare': 'https://tushare.invalid/api', 'twelve': 'https://twelve.invalid/api'})
        sources.start()
        self.addCleanup(sources.stop)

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
        with patch.dict(monitor.os.environ, {'HAKO_EQUITY_PROVIDER': 'regional', 'TUSHARE_TOKEN': 'test'}, clear=True):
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
        with patch.dict(monitor.os.environ, {'HAKO_EQUITY_PROVIDER': 'regional', 'TUSHARE_TOKEN': 'test'}, clear=True):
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
        with patch.dict(monitor.os.environ, {'HAKO_EQUITY_PROVIDER': 'regional', 'TWELVE_DATA_API_KEY': 'test'}, clear=True):
            result = monitor.fetch_quote(HTTP(), job)
        self.assertEqual(result['price'], '81.07')
        self.assertEqual(result['previousClose'], '82')

    def test_regional_mainland_etf_uses_intraday_price(self):
        job = self.job()
        job['instrument'].update(symbol='510300.SH', assetType='etf')
        requests = []
        class HTTP:
            def call(self, *args, **options):
                requests.append(options['body'])
                return {'code': 0, 'data': {'fields': ['ts_code', 'close', 'pre_close', 'trade_time'],
                        'items': [['510300.SH', '4', '3.9', datetime.now(timezone.utc).isoformat()]]}}
        with patch.dict(monitor.os.environ, {'HAKO_EQUITY_PROVIDER': 'regional', 'TUSHARE_TOKEN': 'test'}, clear=True):
            result = monitor.fetch_quote(HTTP(), job)
            self.assertEqual(requests[0]['api_name'], 'rt_etf_k')
            self.assertEqual(result['previousClose'], '3.9')
            job['quoteKind'] = 'close'
            with self.assertRaises(monitor.MonitorError): monitor.fetch_quote(HTTP(), job)
            self.assertEqual(len(requests), 1)

    def test_multiple_batches_within_one_five_minute_slot(self):
        batches = [[self.job() for _ in range(20)], [self.job()]]
        claims = []
        class Hako:
            def __init__(self, http): pass
            def call(self, path, body, **options):
                if path == 'checks/claim':
                    claims.append(body)
                    return {'checks': batches.pop(0)}
                return {'deliveries': []}
        with patch.object(monitor, 'Hako', Hako), patch.object(monitor, 'process_check', return_value=True) as check:
            self.assertEqual(monitor.main(), 0)
        self.assertEqual(check.call_count, 21)
        self.assertEqual([c['quoteKinds'] for c in claims], [['price'], ['price']])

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
        with self.assertRaises(monitor.MonitorError) as error:
            monitor.provider_endpoint('unsupported-source')
        self.assertEqual(error.exception.code, 'provider_unavailable')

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


    def test_http_errors_include_operation_status_and_safe_protocol_reason(self):
        with patch.dict(monitor.os.environ, {'HAKO_URL': 'https://hako.invalid', 'HAKO_CLIENT_ID': 'fixture', 'HAKO_CLIENT_SECRET': 'SUPER_SECRET'}):
            for status, payload, expected in [(503, {'error': 'finance_storage_unavailable'}, '金融监控数据库不可用'),
                                               (404, {'error': 'SUPER_SECRET'}, '接口不存在'),
                                               (403, {'error': 'finance_monitor_permission_required'}, '未开启执行金融监控权限'),
                                               (429, {'error': 'rate_limited'}, '请求频率或额度超限')]:
                http = monitor.HTTP()
                error = HTTPError('https://secret.invalid/?token=SUPER_SECRET', status, 'SUPER_SECRET', {}, io.BytesIO(json.dumps(payload).encode()))
                with patch.object(http.opener, 'open', side_effect=error) as request:
                    with self.assertRaises(monitor.MonitorError) as caught:
                        monitor.Hako(http).call('checks/claim', {})
                detail = caught.exception.describe()
                self.assertIn('领取监控检查', detail)
                self.assertIn('HTTP '+str(status), detail)
                self.assertIn(expected, detail)
                self.assertNotIn('SUPER_SECRET', detail)
                self.assertNotIn('secret.invalid', detail)
                self.assertEqual(request.call_count, 1)

    def test_transport_and_response_errors_are_specific_without_exposing_contents(self):
        for error, expected in [(URLError(socket.gaierror(-2, 'SUPER_SECRET')), 'DNS'),
                                (URLError(ssl.SSLError('SUPER_SECRET')), 'TLS'),
                                (TimeoutError('SUPER_SECRET'), '超时')]:
            http = monitor.HTTP()
            with patch.object(http.opener, 'open', side_effect=error):
                with self.assertRaises(monitor.MonitorError) as caught: http.call('https://fixture.invalid')
            self.assertIn(expected, caught.exception.describe())
            self.assertNotIn('SUPER_SECRET', caught.exception.describe())
        for raw, expected in [(b'<html>SUPER_SECRET</html>', 'JSON'), (b'[]', '不是对象'), (b'x'*(1024*1024+1), '1 MiB')]:
            class Response:
                def __enter__(self): return self
                def __exit__(self, *args): pass
                def read(self, limit): return raw
            http = monitor.HTTP()
            with patch.object(http.opener, 'open', return_value=Response()):
                with self.assertRaises(monitor.MonitorError) as caught: http.call('https://fixture.invalid')
            self.assertIn(expected, caught.exception.describe())
            self.assertNotIn('SUPER_SECRET', caught.exception.describe())

    def test_provider_business_failures_keep_code_and_category_without_message(self):
        error = monitor.provider_failure({'code': 40203, 'msg': '没有访问接口的权限 SUPER_SECRET'}, 'Tushare')
        self.assertEqual(error.code, 'provider_permission')
        self.assertIn('40203', error.describe())
        self.assertIn('权限不足', error.describe())
        self.assertNotIn('SUPER_SECRET', error.describe())

    def test_failed_market_check_returns_nonzero_even_when_its_receipt_succeeds(self):
        calls = []
        job = self.job()
        class Hako:
            def __init__(self, http): pass
            def call(self, path, body, **options):
                calls.append(path)
                if path == 'checks/claim': return {'checks': [job]}
                if path == 'deliveries/claim': return {'deliveries': []}
                return {'ok': True}
        output = io.StringIO()
        with patch.object(monitor, 'Hako', Hako), patch.object(monitor, 'fetch_quote', side_effect=monitor.MonitorError('provider_unavailable', 'Tushare HTTP 503：服务暂不可用')) as fetch, redirect_stdout(output):
            result = monitor.main()
        self.assertEqual(result, 1)
        self.assertEqual(fetch.call_count, 1)
        self.assertIn('checks/'+job['id']+'/result', calls)
        self.assertIn('HTTP 503', output.getvalue())
        self.assertIn('失败或结果未确认 1 项', output.getvalue())

    def test_startup_configuration_and_invalid_claims_produce_diagnostic_exit(self):
        output = io.StringIO()
        with patch.dict(monitor.os.environ, {}, clear=True), redirect_stdout(output):
            self.assertEqual(monitor.main(), 1)
        self.assertIn('HAKO_MARKET_USER_AGENT', output.getvalue())
        class Hako:
            def __init__(self, http): pass
            def call(self, *args, **kwargs): return {}
        output = io.StringIO()
        with patch.object(monitor, 'Hako', Hako), redirect_stdout(output):
            self.assertEqual(monitor.main(), 1)
        self.assertIn('领取监控检查', output.getvalue())
        self.assertIn('checks', output.getvalue())


if __name__ == '__main__':
    unittest.main()
