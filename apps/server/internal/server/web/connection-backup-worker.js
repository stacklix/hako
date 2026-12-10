'use strict';
// hash-wasm 4.12.0 is vendored locally; no password or configuration is sent to
// a CDN. A fresh worker is terminated after every operation.
importScripts('/consilium/connection-backup-argon.js');
(() => {
  const encoder = new TextEncoder(), maxBytes = 1024 * 1024;
  const params = {memoryKiB:65536, iterations:3, parallelism:4};
  function encode(bytes) {
    let text = '';
    for (let i = 0; i < bytes.length; i += 8192) text += String.fromCharCode(...bytes.subarray(i, i + 8192));
    return btoa(text);
  }
  function decode(value, min, max) {
    if (typeof value !== 'string' || value.length > 4 * Math.ceil(max / 3)) throw new Error('备份格式无效。');
    const bytes = Uint8Array.from(atob(value), x => x.charCodeAt(0));
    if (bytes.length < min || bytes.length > max || encode(bytes) !== value) throw new Error('备份格式无效。');
    return bytes;
  }
  function aad(value) {
    return encoder.encode(JSON.stringify(['hako.connection-backup', value.formatVersion, value.owner, value.kind, value.scope,
      value.kdf, value.kdfParams.memoryKiB, value.kdfParams.iterations, value.kdfParams.parallelism, value.salt, value.cipher, value.nonce]));
  }
  self.onmessage = async ({data}) => {
    let password, keyBytes, plain;
    try {
      if (!['encrypt','decrypt'].includes(data.operation) || typeof data.password !== 'string' || !data.password.length || data.password.length > 1024) throw new Error('请输入有效的备份密码（最多 1024 个字符）。');
      if (typeof data.owner !== 'string' || !data.owner || !((data.kind === 'workshop' && data.scope === 'all') || (data.kind === 'terminal' && /^[A-Za-z0-9_-]{1,80}$/.test(data.scope)))) throw new Error('备份范围无效。');
      password = encoder.encode(data.password); data.password = '';
      let value;
      if (data.operation === 'encrypt') {
        plain = encoder.encode(JSON.stringify(data.payload));
        if (plain.length > maxBytes) throw new Error('连接配置超过 1 MiB，请减少连接后重试。');
        value = {formatVersion:1, owner:data.owner, kind:data.kind, scope:data.scope, kdf:'argon2id', kdfParams:{...params},
          salt:encode(crypto.getRandomValues(new Uint8Array(16))), cipher:'AES-256-GCM', nonce:encode(crypto.getRandomValues(new Uint8Array(12)))};
      } else {
        value = data.envelope;
        if (!value || value.formatVersion !== 1 || value.owner !== data.owner || value.kind !== data.kind || value.scope !== data.scope ||
            value.kdf !== 'argon2id' || value.cipher !== 'AES-256-GCM' || value.kdfParams?.memoryKiB !== params.memoryKiB ||
            value.kdfParams?.iterations !== params.iterations || value.kdfParams?.parallelism !== params.parallelism) throw new Error('备份格式或所属账号、设备不匹配。');
      }
      const salt = decode(value.salt, 16, 16), nonce = decode(value.nonce, 12, 12);
      const ciphertext = data.operation === 'decrypt' ? decode(value.ciphertext, 17, maxBytes + 16) : null;
      keyBytes = await hashwasm.argon2id({password, salt, parallelism:params.parallelism, iterations:params.iterations,
        memorySize:params.memoryKiB, hashLength:32, outputType:'binary'});
      const key = await crypto.subtle.importKey('raw', keyBytes, 'AES-GCM', false, [data.operation]);
      const algorithm = {name:'AES-GCM', iv:nonce, additionalData:aad(value), tagLength:128};
      if (data.operation === 'encrypt') {
        value.ciphertext = encode(new Uint8Array(await crypto.subtle.encrypt(algorithm, key, plain)));
        self.postMessage({result:value});
      } else {
        try { plain = new Uint8Array(await crypto.subtle.decrypt(algorithm, key, ciphertext)); }
        catch { throw new Error('密码错误或备份已损坏，本地配置未修改。'); }
        self.postMessage({result:JSON.parse(new TextDecoder('utf-8', {fatal:true}).decode(plain))});
      }
    } catch (error) {
      self.postMessage({error:error.message || '无法处理加密备份。'});
    } finally {
      data.password = ''; password?.fill(0); keyBytes?.fill(0); plain?.fill(0);
    }
  };
})();
