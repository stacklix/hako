using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Kage.Platform;

namespace Kage.Core;

internal sealed record SecretSummary(string Key, string Description);
internal sealed record SecretValue(string Key, string Value);

internal sealed partial class SecretStore(string directory)
{
    private sealed record Entry(string Description, string Value);
    private sealed record FileEnvelope(int Version, byte[] ProtectedKey, byte[] Nonce, byte[] Tag, byte[] Ciphertext);
    private sealed record Vault(byte[] Key, Dictionary<string, Entry> Entries) : IDisposable
    {
        public void Dispose() => CryptographicOperations.ZeroMemory(Key);
    }

    internal const int MaximumValueBytes = 4096;
    private const int MaximumFileBytes = 8 * 1024 * 1024;
    private static ReadOnlySpan<byte> AssociatedData => "Kage.secrets:v1"u8;
    private readonly string path = Path.Combine(directory, "secrets.dat");
    private readonly SemaphoreSlim gate = new(1, 1);

    [GeneratedRegex(@"\A[A-Za-z0-9][A-Za-z0-9._-]{0,119}\z")]
    private static partial Regex KeyPattern();

    internal Task<SecretSummary[]> ListAsync(CancellationToken token) =>
        AccessAsync(vault => vault is null ? [] : Summaries(vault.Entries), token);

    internal Task<SecretValue> GetAsync(string key, CancellationToken token)
    {
        ValidateKey(key);
        return AccessAsync(vault => new SecretValue(key, Find(Existing(vault).Entries, key).Value), token);
    }

    internal Task<SecretSummary> AddAsync(string key, string description, string value, CancellationToken token)
    {
        ValidateKey(key);
        ValidateEntry(description, value);
        return AccessAsync(vault =>
        {
            using var created = vault is null ? new Vault(RandomNumberGenerator.GetBytes(32), new(StringComparer.Ordinal)) : null;
            var data = created ?? vault!;
            if (!data.Entries.TryAdd(key, new Entry(description, value)))
                throw new AgentActionException("secret_exists", "此 Key 已存在，请编辑现有密钥。");
            Commit(data, token);
            return new SecretSummary(key, description);
        }, token);
    }

    internal Task<SecretSummary> UpdateAsync(string key, string newKey, string description, string? value, CancellationToken token)
    {
        ValidateKey(key);
        ValidateKey(newKey);
        ValidateEntry(description, value);
        return AccessAsync(vault =>
        {
            var data = Existing(vault);
            var old = Find(data.Entries, key);
            if (newKey != key)
            {
                if (data.Entries.ContainsKey(newKey))
                    throw new AgentActionException("secret_exists", "此 Key 已存在，请使用其他 Key。");
                data.Entries.Remove(key);
            }
            data.Entries[newKey] = new Entry(description, value ?? old.Value);
            Commit(data, token);
            return new SecretSummary(newKey, description);
        }, token);
    }

    internal Task<bool> DeleteAsync(string key, CancellationToken token)
    {
        ValidateKey(key);
        return AccessAsync(vault =>
        {
            var data = Existing(vault);
            if (!data.Entries.Remove(key)) throw Missing();
            Commit(data, token);
            return true;
        }, token);
    }

    private static Vault Existing(Vault? vault) => vault ?? throw Missing();

    private static AgentActionException Missing() => new("secret_not_found", "此 Key 对应的密钥不存在。");

    private static Entry Find(Dictionary<string, Entry> entries, string key) =>
        entries.TryGetValue(key, out var entry) ? entry : throw Missing();

    private static void ValidateKey(string key)
    {
        if (!KeyPattern().IsMatch(key))
            throw new AgentActionException("invalid_secret_key", "Key 须以英文字母或数字开头，可包含 . _ -，最多 120 个字符。");
    }

    private static void ValidateEntry(string description, string? value)
    {
        if (description.Length > 240)
            throw new AgentActionException("invalid_description", "描述最多 240 个字符。");
        if (value is not null && (value.Length == 0 || Encoding.UTF8.GetByteCount(value) > MaximumValueBytes))
            throw new AgentActionException("invalid_secret_value", "密钥值须为 1 到 4096 字节的 UTF-8 文本。");
    }

    private static SecretSummary[] Summaries(Dictionary<string, Entry> entries) =>
        entries.OrderBy(entry => entry.Key, StringComparer.Ordinal)
            .Select(entry => new SecretSummary(entry.Key, entry.Value.Description)).ToArray();

    private async Task<T> AccessAsync<T>(Func<Vault?, T> access, CancellationToken token)
    {
        await gate.WaitAsync(token);
        try
        {
            using var vault = Load();
            token.ThrowIfCancellationRequested();
            return access(vault);
        }
        catch (Exception error) when (error is IOException or InvalidDataException or UnauthorizedAccessException or JsonException
            or CryptographicException or System.ComponentModel.Win32Exception)
        { throw new AgentActionException("secret_store_error", "Kage 无法读取、解密或写入本机密钥文件。"); }
        finally { gate.Release(); }
    }

    private Vault? Load()
    {
        FileStream file;
        try { file = File.OpenRead(path); }
        catch (FileNotFoundException) { return null; }
        catch (DirectoryNotFoundException) { return null; }
        using (file)
        {
            if (file.Length is <= 0 or > MaximumFileBytes) throw new InvalidDataException();
            var envelope = JsonSerializer.Deserialize<FileEnvelope>(file, CliWire.Json);
            if (envelope is not { Version: 1, ProtectedKey.Length: > 0 and <= 4096, Nonce.Length: 12, Tag.Length: 16,
                Ciphertext.Length: > 0 }) throw new InvalidDataException();
            var key = DataProtection.Unprotect(envelope.ProtectedKey);
            try
            {
                if (key.Length != 32) throw new CryptographicException();
                var bytes = new byte[envelope.Ciphertext.Length];
                try
                {
                    using var cipher = new AesGcm(key, 16);
                    cipher.Decrypt(envelope.Nonce, envelope.Ciphertext, envelope.Tag, bytes, AssociatedData);
                    var entries = JsonSerializer.Deserialize<Dictionary<string, Entry>>(bytes, CliWire.Json) ?? throw new InvalidDataException();
                    return new Vault(key, entries);
                }
                finally { CryptographicOperations.ZeroMemory(bytes); }
            }
            catch
            {
                CryptographicOperations.ZeroMemory(key);
                throw;
            }
        }
    }

    private void Commit(Vault vault, CancellationToken token)
    {
        // Keep every metadata list within the device transport's response limit.
        if (vault.Entries.Count > 128 || JsonSerializer.SerializeToUtf8Bytes(Summaries(vault.Entries), AgentConnection.Json).Length > 48 * 1024)
            throw new AgentActionException("secret_store_full", "密钥数量或描述总长度已达到上限。");
        var bytes = JsonSerializer.SerializeToUtf8Bytes(vault.Entries, CliWire.Json);
        var nonce = RandomNumberGenerator.GetBytes(12);
        var tag = new byte[16];
        var encrypted = new byte[bytes.Length];
        try
        {
            using var cipher = new AesGcm(vault.Key, 16);
            cipher.Encrypt(nonce, bytes, encrypted, tag, AssociatedData);
        }
        finally { CryptographicOperations.ZeroMemory(bytes); }
        var envelope = new FileEnvelope(1, DataProtection.Protect(vault.Key), nonce, tag, encrypted);
        Directory.CreateDirectory(directory);
        var temporary = Path.Combine(directory, "secrets." + Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            using (var file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                JsonSerializer.Serialize(file, envelope, CliWire.Json);
                file.Flush(flushToDisk: true);
            }
            token.ThrowIfCancellationRequested();
            File.Move(temporary, path, overwrite: true);
        }
        finally { File.Delete(temporary); }
    }
}
