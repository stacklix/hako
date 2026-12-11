import importlib.util
from pathlib import Path
import unittest
from datetime import datetime, timezone
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('finance_monitor', Path(__file__).resolve().parents[1] / 'hako_finance_monitor.py')
monitor = importlib.util.module_from_spec(spec)
spec.loader.exec_module(monitor)


class FinanceMonitorTests(unittest.TestCase):
    def job(self):
        now = datetime.now(timezone.utc)
        return {'id': 'check', 'claimToken': 'claim', 'tradeDate': now.astimezone(monitor.ZoneInfo('Asia/Shanghai')).date().isoformat(),
                'scheduledAt': int(now.timestamp() * 1000), 'instrument': {'market': 'CN_A', 'symbol': '600036.SH', 'assetType': 'stock', 'exchange': 'SH', 'currency': 'CNY'}}

    def test_provider_error_never_repeats_market_fetch(self):
        calls = []
        class Hako:
            def call(self, path, body, **options):
                calls.append((path, body, options))
        with patch.object(monitor, 'fetch_open', side_effect=monitor.MonitorError('provider_unavailable')) as fetch:
            monitor.process_check(None, Hako(), self.job())
            self.assertEqual(fetch.call_count, 1)
        self.assertEqual(calls[0][1]['status'], 'failed')
        self.assertTrue(calls[0][2]['report'])

    def test_hong_kong_without_quote_date_does_not_use_retrieval_time(self):
        job = self.job(); job['instrument']['market'] = 'HK'; job['instrument']['symbol'] = '00700.HK'
        class HTTP:
            def call(self, *args, **options):
                return {'code': 0, 'data': {'fields': ['ts_code', 'open'], 'items': [['00700.HK', '500']]}}
        with patch.dict(monitor.os.environ, {'TUSHARE_TOKEN': 'test', 'HAKO_MONITOR_TUSHARE_URL': 'https://provider.invalid'}):
            with self.assertRaises(monitor.MonitorError) as error:
                monitor.fetch_open(HTTP(), job)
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


if __name__ == '__main__':
    unittest.main()
