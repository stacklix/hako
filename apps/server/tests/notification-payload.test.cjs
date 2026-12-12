const test = require('node:test');
const assert = require('node:assert/strict');

test('APNs editor preserves original custom numbers and nested application data', async () => {
  const { apnsWebhookBody } = await import('../web/notifications/shared/payload.ts');
  const raw = '{"aps":{"alert":{"title":"构建完成","body":"已发布"},"badge":0},"sequence":9007199254740993,"custom":{"items":[null,true,"text"]}}';
  const body = apnsWebhookBody(raw);
  assert.equal(body, '{"channel":"apns","message":' + raw + '}');
  assert.ok(body.includes('9007199254740993'));
  assert.equal(JSON.parse(body).channel, 'apns');
});

test('APNs editor rejects malformed JSON and envelope injection before submission', async () => {
  const { apnsWebhookBody } = await import('../web/notifications/shared/payload.ts');
  for (const raw of ['null', '[]', '"text"', '{}', '{"aps":[]}', '{"aps":{}}', '{"aps":false}',
    '{"aps":{"alert":"text"}},"channel":"wechat"', '{"aps":']) {
    assert.throws(() => apnsWebhookBody(raw), /APNs Payload/);
  }
});
