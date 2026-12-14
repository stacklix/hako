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
VERSION = '2.0.4'


class MonitorError(Exception):
    def __init__(self, code, detail='', operation=''):
        super().__init__(code)
        self.code = code
        self.detail = detail
        self.operation = operation

    def describe(self):
        hints = {'credentials_missing': '缺少 Hako 或行情环境配置',
                 'user_agent_invalid': '请配置有效的 HAKO_MARKET_USER_AGENT',
                 'provider_permission': '接口权限不足或凭据无效',
                 'provider_unavailable': '接口不可用或返回数据无效',
                 'invalid_response': '响应缺少必要字段或字段类型错误',
                 'receipt_unconfirmed': '未取得可靠回执，发送结果未确认',
                 'no_data': '尚无有效行情', 'date_unconfirmed': '行情日期无法确认',
                 'stale_quote': '行情已过时', 'slot_expired': '本轮检查已过期'}
        return (self.operation + '：' if self.operation else '') + (self.detail or hints.get(self.code, self.code)) + ' [' + self.code + ']'


def http_reason(status, data):
    hints = {400: '请求参数或协议无效', 401: '鉴权失败，请核对应用凭据', 403: '接口未授权',
             404: '接口不存在，请核对服务地址和版本', 409: '请求与当前服务状态冲突',
             429: '请求频率或额度超限', 500: '服务内部错误', 502: '网关无法连接上游服务', 503: '服务暂不可用', 504: '网关等待上游超时'}
    # Raw server/provider messages can contain credentials; only known codes are logged.
    codes = {'finance_storage_unavailable': '金融监控数据库不可用',
             'finance_worker_upgrade_required': '监控脚本协议版本过旧，请更新脚本',
             'finance_monitor_permission_required': 'Hako 应用未开启执行金融监控权限',
             'finance_claim_invalid': '检查领取凭证无效或已过期',
             'finance_check_expired': '本轮检查已过期', 'invalid_worker_version': '脚本版本格式无效'}
    code = data.get('error') if isinstance(data, dict) else None
    reason = codes.get(code) if isinstance(code, str) else None
    return 'HTTP ' + str(status) + '：' + (reason or hints.get(status, '返回重定向，请配置最终接口地址' if 300 <= status < 400 else 'HTTP 请求被拒绝')) + (' (' + code + ')' if reason else '')


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def provider_failure(data, source):
    code = data.get('code') if isinstance(data, dict) else None
    category = market_sync.tushare_failure(data) if source == 'Tushare' else 'permission' if code in (401, 403) else 'unknown'
    reason = '权限不足' if category == 'permission' else '请求频率超限' if category == 'rate' else '业务请求被拒绝'
    return MonitorError('provider_permission' if category == 'permission' else 'provider_unavailable',
                        source + ' 业务错误，代码 ' + (str(code) if isinstance(code, int) else '未知') + '：' + reason)


def endpoint(name, suffix=''):
    value = os.getenv(name, '').strip().rstrip('/')
    parsed = urlsplit(value)
    if (parsed.scheme != 'https' or not parsed.hostname or parsed.username or parsed.password
            or parsed.query or parsed.fragment or any(c.isspace() for c in value)):
        raise MonitorError('credentials_missing', name + ' 缺失或不是不含账号、查询参数和片段的 HTTPS 地址')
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
        source = {'hako': 'Hako', 'tushare': 'Tushare', 'twelve': 'Twelve Data', 'bark': 'Bark'}.get(label, '接口')
        if label == 'tushare' and isinstance(body, dict) and body.get('api_name') in ('rt_k', 'rt_etf_k', 'rt_hk_k', 'fund_daily'):
            source += ' ' + body['api_name']
        if label == 'twelve':
            source += ' quote'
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
                raise MonitorError('provider_unavailable', source + ' 响应超过 1 MiB 上限')
            try:
                data = json.loads(raw, parse_float=Decimal)
            except ValueError:
                raise MonitorError('provider_unavailable', source + ' 返回内容不是有效 JSON') from None
            if not isinstance(data, dict):
                raise MonitorError('provider_unavailable', source + ' 返回的 JSON 不是对象')
            return data
        except HTTPError as error:
            status = error.code
            try:
                data = json.loads(error.read(8192))
            except (ValueError, OSError, HTTPException):
                data = None
            finally:
                error.close()
            raise MonitorError('provider_permission' if status in (401, 403) else 'provider_unavailable', source + ' ' + http_reason(status, data)) from None
        except (URLError, OSError, HTTPException) as error:
            raise MonitorError('receipt_unconfirmed' if label == 'bark' else 'provider_unavailable', source + ' ' + market_sync.transport_failure(error)) from None


class Hako:
    def __init__(self, http):
        self.http = http
        self.url = endpoint('HAKO_URL') + '/api/v1/finance-monitor/worker/'
        client, secret = os.getenv('HAKO_CLIENT_ID', '').strip(), os.getenv('HAKO_CLIENT_SECRET', '').strip()
        if not client or not secret or '\n' in client + secret or '\r' in client + secret:
            raise MonitorError('credentials_missing', '请配置有效的 HAKO_CLIENT_ID 和 HAKO_CLIENT_SECRET')
        self.headers = {'X-Hako-Client': client, 'Authorization': 'Bearer ' + secret}

    def call(self, path, body, *, report=False):
        operation = '领取监控检查' if path == 'checks/claim' else '领取 Bark 推送' if path == 'deliveries/claim' else '回传监控结果' if path.startswith('checks/') else '回传 Bark 结果'
        # Only immutable receipts are retried; never repeat claims or market calls.
        for attempt in range(3 if report else 1):
            try:
                return self.http.call(self.url + path, body=body, headers=self.headers)
            except MonitorError as error:
                if not report or attempt == 2:
                    error.operation = operation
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
            raise MonitorError('credentials_missing', '缺少 TWELVE_DATA_API_KEY')
        data = http.call(provider_endpoint('twelve', '/quote'), label='twelve', deadline=deadline,
                         query={'symbol': symbol, 'mic_code': instrument['exchange'], 'apikey': key,
                                'timezone': 'America/New_York', 'prepost': 'false'})
        if not isinstance(data, dict) or data.get('status') == 'error':
            raise provider_failure(data, 'Twelve Data')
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
        raise MonitorError('credentials_missing', '缺少 TUSHARE_TOKEN')
    if market == 'CN_A' and instrument['assetType'] == 'etf':
        if job.get('quoteKind') != 'close':
            raise MonitorError('no_data')
        data = http.call(provider_endpoint('tushare'), label='tushare', deadline=deadline,
                         body={'api_name': 'fund_daily', 'token': token,
                               'params': {'ts_code': symbol, 'trade_date': job['tradeDate'].replace('-', '')},
                               'fields': 'ts_code,trade_date,close,pre_close'})
        if not isinstance(data, dict) or data.get('code') != 0:
            raise provider_failure(data, 'Tushare')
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
        raise provider_failure(data, 'Tushare')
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
        skipped = error.code in ('no_data', 'date_unconfirmed', 'stale_quote', 'slot_expired')
        print(('本轮行情检查跳过：' if skipped else '行情检查失败：') + error.describe())
        result = {'status': 'no_data' if skipped else 'failed', 'error': error.code}
    except (KeyError, TypeError, ValueError):
        print('行情检查未完成：响应缺少必要字段或字段类型错误 [invalid_response]')
        result = {'status': 'failed', 'error': 'provider_unavailable'}
    hako.call('checks/' + job['id'] + '/result', {'claimToken': job['claimToken'], **result}, report=True)
    return result['status'] != 'failed'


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
        print('Bark 推送未完成：' + error.describe())
        result = {'status': 'unknown', 'error': 'receipt_unconfirmed'} if error.code == 'receipt_unconfirmed' else {'status': 'failed', 'error': 'bark_unavailable'}
    hako.call('deliveries/' + delivery['id'] + '/result', {'claimToken': delivery['claimToken'], **result}, report=True)
    if result['status'] == 'failed':
        print('Bark 推送失败：服务拒绝推送或未返回成功回执 [' + result['error'] + ']')
    return result['status'] == 'accepted'


def main():
    try:
        http = HTTP()
        hako = Hako(http)
        result = hako.call('checks/claim', {'version': VERSION, 'protocolVersion': 2, 'quoteKinds': ['price', 'close'], 'maxChecks': 6})
        if result.get('calendarRequests'):
            print('部分市场缺少已确认交易日历，请先通过行情同步应用的交易日历接口补齐；未使用周一至周五猜测。')
        checks = result.get('checks')
        if not isinstance(checks, list):
            raise MonitorError('invalid_response', 'Hako 响应缺少 checks 列表', '领取监控检查')
        failed = 0
        for job in checks:
            try:
                if not process_check(http, hako, job):
                    failed += 1
            except MonitorError as error:
                failed += 1
                print('检查结果回执未确认：' + error.describe() + '；没有重新获取行情。')
        bark_ready = False
        if os.getenv('BARK_DEVICE_KEY', '').strip():
            try:
                endpoint('BARK_URL')
                bark_ready = True
            except MonitorError:
                pass
        deliveries = hako.call('deliveries/claim', {'ready': bark_ready}).get('deliveries')
        if not isinstance(deliveries, list):
            raise MonitorError('invalid_response', 'Hako 响应缺少 deliveries 列表', '领取 Bark 推送')
        for delivery in deliveries:
            try:
                if not process_bark(http, hako, delivery):
                    failed += 1
            except MonitorError as error:
                failed += 1
                print('Bark 结果回执未确认：' + error.describe() + '；没有重复发送。')
        print(f'金融监控完成：领取 {len(checks)} 只股票的检查，处理 {len(deliveries)} 条 Bark 推送，失败或结果未确认 {failed} 项。')
        return 1 if failed else 0
    except (MonitorError, KeyError, TypeError, ValueError) as error:
        detail = error.describe() if isinstance(error, MonitorError) else '响应缺少必要字段或字段类型错误 [invalid_response]'
        print('金融监控未完成：' + detail)
        return 1


if __name__ == '__main__':
    sys.exit(main())
