#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Hako 价格与涨跌幅盘中监控（Python 3.10+，仅标准库）
cron: 0 * * * * *
new Env('Hako 金融监控');

Hako owns rules, calendars, claims and delivery history. No local business DB.
Each claimed stock makes at most ONE market request, including on transport errors.
"""
import json
import os
import re
import sys
import time
from datetime import datetime, timedelta, timezone
from decimal import Decimal, InvalidOperation
from http.client import HTTPException
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener
from zoneinfo import ZoneInfo
import hako_market_sync as market_sync

UTC = timezone.utc
VERSION = '2.0.3'


class MonitorError(Exception):
    def __init__(self, code):
        super().__init__(code)
        self.code = code


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def endpoint(name, suffix=''):
    value = os.getenv(name, '').strip().rstrip('/')
    parsed = urlsplit(value)
    if (parsed.scheme != 'https' or not parsed.hostname or parsed.username or parsed.password
            or parsed.query or parsed.fragment or any(c.isspace() for c in value)):
        raise MonitorError('credentials_missing')
    return value + suffix


class HTTP:
    def __init__(self):
        self.opener = build_opener(NoRedirect(), ProxyHandler() if os.getenv('HAKO_MARKET_USE_PROXY') == '1' else ProxyHandler({}))
        try:
            self.user_agent = market_sync.market_user_agent()
        except market_sync.SyncError:
            raise MonitorError('user_agent_invalid') from None
        self.next_request = {}

    def call(self, url, *, body=None, query=None, headers=None, label='hako', deadline=None):
        if query:
            url += '?' + urlencode(query)
        delay = self.next_request.get(label, 0) - time.monotonic()
        if deadline is not None and time.time() + max(0, delay) >= deadline:
            raise MonitorError('slot_expired')
        if delay > 0:
            time.sleep(delay)
        if deadline is not None and time.time() >= deadline:
            raise MonitorError('slot_expired')
        self.next_request[label] = time.monotonic() + {'hako': 0.3, 'tushare': 1.3, 'twelve': 8, 'bark': 0.3}.get(label, 0.3)
        payload = None if body is None else json.dumps(body, ensure_ascii=False, separators=(',', ':')).encode('utf-8')
        request = Request(url, data=payload, headers={'Accept': 'application/json', 'Content-Type': 'application/json', **(headers or {}), 'User-Agent': self.user_agent})
        try:
            with self.opener.open(request, timeout=20 if deadline is None else min(20, max(0.1, deadline-time.time()))) as response:
                raw = response.read(1024 * 1024 + 1)
            if len(raw) > 1024 * 1024:
                raise MonitorError('provider_unavailable')
            return json.loads(raw, parse_float=Decimal)
        except HTTPError as error:
            status = error.code
            error.close()
            raise MonitorError('provider_permission' if status in (401, 403) else 'provider_unavailable') from None
        except (URLError, OSError, ValueError, HTTPException):
            raise MonitorError('receipt_unconfirmed' if label == 'bark' else 'provider_unavailable') from None


class Hako:
    def __init__(self, http):
        self.http = http
        self.url = endpoint('HAKO_URL') + '/api/v1/finance-monitor/worker/'
        client, secret = os.getenv('HAKO_CLIENT_ID', '').strip(), os.getenv('HAKO_CLIENT_SECRET', '').strip()
        if not client or not secret or '\n' in client + secret or '\r' in client + secret:
            raise MonitorError('credentials_missing')
        self.headers = {'X-Hako-Client': client, 'Authorization': 'Bearer ' + secret}

    def call(self, path, body, *, report=False):
        # Only immutable receipts are retried; never repeat claims or market calls.
        for attempt in range(3 if report else 1):
            try:
                return self.http.call(self.url + path, body=body, headers=self.headers)
            except MonitorError:
                if not report or attempt == 2:
                    raise
                time.sleep(1 + attempt)


def price(value):
    try:
        number = Decimal(str(value))
        if not number.is_finite() or number <= 0 or number >= 1_000_000_000:
            raise MonitorError('invalid_price')
        text = format(number, 'f')
        if '.' in text:
            text = text.rstrip('0').rstrip('.')
        if not re.fullmatch(r'(0|[1-9][0-9]{0,8})(\.[0-9]{1,6})?', text):
            raise MonitorError('invalid_price')
        return text
    except (InvalidOperation, ValueError):
        raise MonitorError('invalid_price') from None


def source_stamp(value, zone):
    try:
        if isinstance(value, (int, Decimal)):
            result = datetime.fromtimestamp(int(value), UTC)
        else:
            result = datetime.fromisoformat(str(value))
            if result.tzinfo is None:
                result = result.replace(tzinfo=zone)
        return result.astimezone(UTC)
    except (ValueError, TypeError, OverflowError, OSError):
        raise MonitorError('date_unconfirmed') from None


def confirm_date(job, observed, now=None):
    now = now or datetime.now(UTC)
    zone = ZoneInfo({'CN_A': 'Asia/Shanghai', 'US': 'America/New_York', 'HK': 'Asia/Hong_Kong'}[job['instrument']['market']])
    earliest = max(datetime.fromtimestamp(job['scheduledAt'] / 1000, UTC) - timedelta(minutes=5), now - timedelta(minutes=5))
    if (observed.astimezone(zone).date().isoformat() != job['tradeDate']
            or observed > now + timedelta(minutes=2)):
        raise MonitorError('date_unconfirmed')
    if observed < earliest:
        raise MonitorError('stale_quote')


def optional_price(value):
    try:
        return price(value)
    except MonitorError:
        return ''


def provider_endpoint(provider, suffix=''):
    try:
        return market_sync.provider_endpoint(provider, suffix)
    except market_sync.SyncError:
        raise MonitorError('provider_unavailable') from None


def fetch_quote(http, job):
    deadline = job['expiresAt'] / 1000
    if time.time() >= deadline:
        raise MonitorError('slot_expired')
    instrument = job['instrument']
    symbol, market = instrument['symbol'], instrument['market']
    if market == 'US':
        key = os.getenv('TWELVE_DATA_API_KEY', '').strip()
        if not key:
            raise MonitorError('credentials_missing')
        data = http.call(provider_endpoint('twelve', '/quote'), label='twelve', deadline=deadline,
                         query={'symbol': symbol, 'mic_code': instrument['exchange'], 'apikey': key,
                                'timezone': 'America/New_York', 'prepost': 'false'})
        if not isinstance(data, dict) or data.get('status') == 'error':
            raise MonitorError('provider_permission' if isinstance(data, dict) and data.get('code') in (401, 403) else 'provider_unavailable')
        if data.get('symbol') != symbol or data.get('currency') != instrument['currency']:
            raise MonitorError('date_unconfirmed')
        if data.get('mic_code') != instrument['exchange']:
            raise MonitorError('date_unconfirmed')
        if data.get('is_market_open') is not True:
            raise MonitorError('no_data')
        observed = source_stamp(data.get('last_quote_at'), ZoneInfo('America/New_York'))
        confirm_date(job, observed)
        return {'status': 'completed', 'tradeDate': job['tradeDate'], 'price': price(data.get('close')), 'previousClose': optional_price(data.get('previous_close')),
                'source': 'twelve', 'sourceTime': observed.isoformat(timespec='seconds')}
    if market not in ('CN_A', 'HK'):
        raise MonitorError('provider_unavailable')
    token = os.getenv('TUSHARE_TOKEN', '').strip()
    if not token:
        raise MonitorError('credentials_missing')
    if market == 'CN_A' and instrument['assetType'] == 'etf':
        if job.get('quoteKind') != 'close':
            raise MonitorError('no_data')
        data = http.call(provider_endpoint('tushare'), label='tushare', deadline=deadline,
                         body={'api_name': 'fund_daily', 'token': token,
                               'params': {'ts_code': symbol, 'trade_date': job['tradeDate'].replace('-', '')},
                               'fields': 'ts_code,trade_date,close,pre_close'})
        if not isinstance(data, dict) or data.get('code') != 0:
            category = market_sync.tushare_failure(data)
            raise MonitorError('provider_permission' if category == 'permission' else 'provider_unavailable')
        table = data.get('data') or {}
        fields, items = table.get('fields', []), table.get('items', [])
        if not items:
            raise MonitorError('no_data')
        if len(items) != 1 or len(fields) != len(set(fields)) or len(items[0]) != len(fields):
            raise MonitorError('provider_unavailable')
        row = dict(zip(fields, items[0]))
        if row.get('ts_code') != symbol or row.get('trade_date') != job['tradeDate'].replace('-', ''):
            raise MonitorError('date_unconfirmed')
        # The confirmed exchange close is supplied by the server's calendar slot.
        observed = datetime.fromtimestamp(job['scheduledAt'] / 1000, UTC) - timedelta(hours=1)
        if observed.astimezone(ZoneInfo('Asia/Shanghai')).date().isoformat() != job['tradeDate'] or time.time() < job['scheduledAt'] / 1000:
            raise MonitorError('date_unconfirmed')
        return {'status': 'completed', 'tradeDate': job['tradeDate'], 'price': price(row.get('close')),
                'previousClose': optional_price(row.get('pre_close')), 'source': 'tushare', 'sourceTime': observed.isoformat(timespec='seconds')}
    api = 'rt_hk_k' if market == 'HK' else 'rt_k'
    fields = 'ts_code,close,pre_close' if market == 'HK' else 'ts_code,close,pre_close,trade_time'
    params = {'ts_code': symbol}
    data = http.call(provider_endpoint('tushare'), label='tushare', deadline=deadline,
                     body={'api_name': api, 'token': token, 'params': params, 'fields': fields})
    if not isinstance(data, dict) or data.get('code') != 0:
        raise MonitorError('provider_permission' if isinstance(data, dict) and data.get('code') in (-2001, -2002, 2002, 401, 403) else 'provider_unavailable')
    table = data.get('data')
    if not isinstance(table, dict) or not isinstance(table.get('fields'), list) or not isinstance(table.get('items'), list):
        raise MonitorError('provider_unavailable')
    if not table['items']:
        raise MonitorError('no_data')
    if len(table['items']) != 1 or len(table['fields']) != len(set(table['fields'])) or len(table['items'][0]) != len(table['fields']):
        raise MonitorError('provider_unavailable')
    row = dict(zip(table['fields'], table['items'][0]))
    if row.get('ts_code') != symbol:
        raise MonitorError('date_unconfirmed')
    # rt_hk_k currently supplies no market date/time. Retrieval time is not proof
    # that the value belongs to today; record no-data instead of a false alert.
    observed = source_stamp(row.get('trade_time'), ZoneInfo('Asia/Hong_Kong' if market == 'HK' else 'Asia/Shanghai'))
    confirm_date(job, observed)
    return {'status': 'completed', 'tradeDate': job['tradeDate'], 'price': price(row.get('close')), 'previousClose': optional_price(row.get('pre_close')),
            'source': 'tushare', 'sourceTime': observed.isoformat(timespec='seconds')}


def process_check(http, hako, job):
    try:
        result = fetch_quote(http, job)
    except MonitorError as error:
        result = {'status': 'no_data' if error.code in ('no_data', 'date_unconfirmed', 'stale_quote', 'slot_expired') else 'failed', 'error': error.code}
    except (KeyError, TypeError, ValueError):
        result = {'status': 'failed', 'error': 'provider_unavailable'}
    hako.call('checks/' + job['id'] + '/result', {'claimToken': job['claimToken'], **result}, report=True)


def process_bark(http, hako, delivery):
    event = delivery['event']
    if event.get('importance') != 'critical':
        raise MonitorError('provider_unavailable')
    try:
        data = http.call(endpoint('BARK_URL', '/push'), label='bark',
                         body={'device_key': os.getenv('BARK_DEVICE_KEY', '').strip(),
                               'title': event['title'], 'body': event['body'], 'level': 'critical',
                               'group': 'Hako 金融监控', 'isArchive': '1'})
        result = {'status': 'accepted'} if isinstance(data, dict) and data.get('code') == 200 else {'status': 'failed', 'error': 'bark_rejected'}
    except MonitorError as error:
        result = {'status': 'unknown', 'error': 'receipt_unconfirmed'} if error.code == 'receipt_unconfirmed' else {'status': 'failed', 'error': 'bark_unavailable'}
    hako.call('deliveries/' + delivery['id'] + '/result', {'claimToken': delivery['claimToken'], **result}, report=True)


def main():
    http = HTTP()
    try:
        hako = Hako(http)
        result = hako.call('checks/claim', {'version': VERSION, 'protocolVersion': 2, 'quoteKinds': ['price', 'close'], 'maxChecks': 6})
        if result.get('calendarRequests'):
            print('部分市场缺少已确认交易日历，请先通过行情同步应用的交易日历接口补齐；未使用周一至周五猜测。')
        checks = result.get('checks', [])
        failed = 0
        for job in checks:
            try:
                process_check(http, hako, job)
            except MonitorError:
                failed += 1
                print('检查结果回执未确认，请在金融通知中心核对；没有重新获取行情。')
        bark_ready = False
        if os.getenv('BARK_DEVICE_KEY', '').strip():
            try:
                endpoint('BARK_URL')
                bark_ready = True
            except MonitorError:
                pass
        deliveries = hako.call('deliveries/claim', {'ready': bark_ready}).get('deliveries', [])
        for delivery in deliveries:
            try:
                process_bark(http, hako, delivery)
            except MonitorError:
                failed += 1
                print('Bark 结果回执未确认，请在金融通知中心核对；没有重复发送。')
        print(f'金融监控完成：领取 {len(checks)} 只股票的盘中检查，处理 {len(deliveries)} 条 Bark 推送，回执未确认 {failed} 条。')
        return 1 if failed else 0
    except (MonitorError, KeyError, TypeError, ValueError) as error:
        code = error.code if isinstance(error, MonitorError) else 'invalid_response'
        print('金融监控未完成：' + code + '。请检查应用权限、环境配置或服务端状态。')
        return 1


if __name__ == '__main__':
    sys.exit(main())
