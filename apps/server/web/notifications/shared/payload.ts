// Validate the editor's shape without serializing it again: JavaScript numbers
// cannot represent every integer that can appear in application custom data.
export function apnsWebhookBody(raw: string): string {
  let message: unknown;
  try { message = JSON.parse(raw); }
  catch { throw new Error('APNs Payload JSON 格式不正确。'); }
  if (!message || typeof message !== 'object' || Array.isArray(message)) {
    throw new Error('APNs Payload 必须为包含 aps 对象的 JSON。');
  }
  const aps = (message as { aps?: unknown }).aps;
  if (!aps || typeof aps !== 'object' || Array.isArray(aps) || Object.keys(aps).length === 0) {
    throw new Error('APNs Payload 必须包含非空的 aps 对象。');
  }
  return `{"channel":"apns","message":${raw}}`;
}
