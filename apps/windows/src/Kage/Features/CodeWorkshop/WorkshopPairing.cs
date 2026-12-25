using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using Kage.Core;

namespace Kage.Platform;

// Workshop grants never use the device-management or internal command credentials.
internal sealed class WorkshopPairing(string directory, TimeProvider? timeProvider = null)
{
    internal const string PairPath = "/workshop/v1/pair";
    internal const string Header = "X-Workshop-Auth";
    private readonly object gate = new();
    private readonly TimeProvider clock = timeProvider ?? TimeProvider.System;
    private readonly Dictionary<Guid, long> seen = new();
    private readonly Dictionary<string, CancellationTokenSource> lifetimes = new();
    private readonly Dictionary<bool, (byte[] Key, long Started)> pending = new();
    private const string Phone = "phone";
    private string FileFor(string id) => Path.Combine(directory, $"workshop-{id}.dat");
    internal bool PhonePaired => File.Exists(FileFor(Phone));
    internal record Browser(string Id, string Origin, long Created, BrowserUsage? Usage)
    {
        public override string ToString()
        {
            var recent = Usage is { } visit
                ? $"{visit.Browser} · {visit.OperatingSystem} · 最近使用 {DateTimeOffset.FromUnixTimeMilliseconds(visit.LastUsed).LocalDateTime:g}"
                : "暂无使用记录";
            return $"{Id[..8]} · {recent} · {Origin} · 授权于 {DateTimeOffset.FromUnixTimeMilliseconds(Created).LocalDateTime:g}";
        }
    }

    internal sealed record BrowserUsage(long LastUsed, string Browser, string OperatingSystem)
    {
        internal static BrowserUsage From(long now, string userAgent)
        {
            bool Has(string token) => userAgent.Contains(token, StringComparison.OrdinalIgnoreCase);
            var browser = Has("MicroMessenger/") ? "微信"
                : Has("Edg/") || Has("EdgA/") || Has("EdgiOS/") || Has("Edge/") ? "Edge"
                : Has("OPR/") || Has("Opera/") || Has("OPT/") ? "Opera"
                : Has("SamsungBrowser/") ? "Samsung Internet"
                : Has("Firefox/") || Has("FxiOS/") ? "Firefox"
                : Has("Chromium/") ? "Chromium"
                : Has("Chrome/") || Has("CriOS/") ? "Chrome"
                : Has("Version/") && Has("Safari/") ? "Safari" : "未知浏览器";
            var system = Has("iPad") ? "iPadOS"
                : Has("iPhone") || Has("iPod") ? "iOS"
                : Has("HarmonyOS") ? "HarmonyOS"
                : Has("Android") ? "Android"
                : Has("CrOS ") ? "ChromeOS"
                : Has("Windows NT") ? "Windows"
                : Has("Macintosh") || Has("Mac OS X") ? "macOS"
                : Has("Linux") ? "Linux" : "未知系统";
            return new(now, browser, system);
        }
    }

    // Keep grant files immutable. Their write time is the original pairing time.
    private readonly Dictionary<string, BrowserUsage> visits = new(StringComparer.OrdinalIgnoreCase);
    private string UsageFile(string id) => Path.Combine(directory, $"workshop-{id}.usage.json");

    private BrowserUsage? ReadUsage(string id)
    {
        if (visits.TryGetValue(id, out var recent)) return recent;
        try
        {
            if (File.Exists(UsageFile(id)))
                return JsonSerializer.Deserialize<BrowserUsage>(File.ReadAllBytes(UsageFile(id)));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException) { }
        return null;
    }

    internal void RecordBrowserAction(Access access, Dictionary<string, string> headers)
    {
        lock (gate)
        {
            if (!headers.TryGetValue("X-Workshop-Grant", out var id) ||
                !lifetimes.TryGetValue(id, out var lifetime) || lifetime.Token != access.Revoked) return;
            RecordUsage(id, headers.GetValueOrDefault("User-Agent") ?? "");
        }
    }

    private void RecordUsage(string id, string agent)
    {
        var visit = BrowserUsage.From(clock.GetUtcNow().ToUnixTimeMilliseconds(), agent);
        visits[id] = visit;
        var file = UsageFile(id);
        var temp = file + "." + Guid.NewGuid().ToString("N");
        try
        {
            try
            {
                File.WriteAllBytes(temp, JsonSerializer.SerializeToUtf8Bytes(visit));
                File.Move(temp, file, true);
            }
            finally { File.Delete(temp); }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            // An unavailable activity file must not interrupt authenticated requests.
        }
    }

    internal Browser[] Browsers()
    {
        lock (gate)
        {
            var items = new List<Browser>();
            foreach (var file in Directory.EnumerateFiles(directory, "workshop-*.dat"))
            {
                var id = Path.GetFileNameWithoutExtension(file)["workshop-".Length..];
                if (id.Length != 32 || !id.All(Uri.IsHexDigit)) continue;
                var origin = "无法读取来源";
                try
                {
                    var data = DataProtection.Unprotect(File.ReadAllBytes(file));
                    if (data.Length > 32) origin = Encoding.UTF8.GetString(data, 32, data.Length - 32);
                    CryptographicOperations.ZeroMemory(data);
                }
                catch (Exception error) when (error is CryptographicException or IOException or System.ComponentModel.Win32Exception) { }
                items.Add(new Browser(id, origin, new DateTimeOffset(File.GetLastWriteTimeUtc(file)).ToUnixTimeMilliseconds(), ReadUsage(id)));
            }
            return items.OrderByDescending(item => item.Usage?.LastUsed).ThenByDescending(item => item.Created)
                .ThenBy(item => item.Id, StringComparer.Ordinal).ToArray();
        }
    }

    internal string Begin(bool web)
    {
        lock (gate)
        {
            Cancel(web);
            string code;
            do { code = RandomNumberGenerator.GetString("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789", 8); }
            while (!code.Any(char.IsAsciiLetterUpper) || !code.Any(char.IsAsciiDigit));
            pending[web] = (SHA256.HashData(Encoding.UTF8.GetBytes("hako-workshop-v1:" + code)), clock.GetTimestamp());
            return code[..4] + "-" + code[4..];
        }
    }

    internal void Cancel(bool? web = null, string? expectedCode = null)
    {
        lock (gate)
        {
            if (web == null) { Cancel(false); Cancel(true); return; }
            if (!pending.TryGetValue(web.Value, out var entry)) return;
            if (expectedCode != null && !CryptographicOperations.FixedTimeEquals(entry.Key,
                SHA256.HashData(Encoding.UTF8.GetBytes("hako-workshop-v1:" + expectedCode.Replace("-", ""))))) return;
            pending.Remove(web.Value);
            CryptographicOperations.ZeroMemory(entry.Key);
        }
    }

    private void Disconnect(string id)
    {
        if (lifetimes.Remove(id, out var previous)) _ = previous.CancelAsync();
    }

    internal void RevokePhone()
    {
        lock (gate)
        {
            Cancel();
            File.Delete(FileFor(Phone));
            Disconnect(Phone);
        }
    }

    internal void RevokeBrowser(string id)
    {
        if (id.Length != 32 || !id.All(Uri.IsHexDigit)) throw new InvalidDataException();
        lock (gate)
        {
            File.Delete(FileFor(id.ToUpperInvariant()));
            Disconnect(id.ToUpperInvariant());
            visits.Remove(id);
            try { File.Delete(UsageFile(id.ToUpperInvariant())); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }

    // Only the encrypted mobile socket reaches these operations. Check the grant
    // under the same lock as rotation, including calls queued before revocation.
    internal object Manage(Access access, string method, JsonElement parameters)
    {
        lock (gate)
        {
            if (!lifetimes.TryGetValue(Phone, out var phone) || access.Revoked != phone.Token)
                throw new WorkshopException("pairing_required", "请先配对工坊手机。");
            switch (method)
            {
                case "pairing.browser.begin": return new { code = Begin(true) };
                case "pairing.browser.revoke": RevokeBrowser(CodexJson.Text(parameters, "id")); break;
                case "pairing.browser.list": break;
                default: throw new InvalidDataException();
            }
            return new { browsers = Browsers() };
        }
    }

    internal sealed record Access(byte[] Key, string Nonce, CancellationToken Revoked, byte[]? Receipt)
    {
        private string? stream;
        private ulong outgoing, incoming;
        // A fresh server salt also prevents recorded client frames crossing listener restarts.
        internal byte[] Seal(byte[] plain)
        {
            var salt = stream == null ? RandomNumberGenerator.GetBytes(16) : Array.Empty<byte>();
            stream ??= "workshop:" + Nonce + ":" + Convert.ToHexString(salt) + ":";
            var data = AgentLanEndpoint.Seal(Key, plain, stream + "server:" + outgoing++);
            return salt.Length == 0 ? data : [.. salt, .. data];
        }
        internal byte[] Open(byte[] data) => AgentLanEndpoint.Open(Key, data, stream + "client:" + incoming++);
    }

    internal Access? Authorize(string method, string path, Dictionary<string, string> headers, string computer)
    {
        var web = headers.TryGetValue("Origin", out var origin);
        var pair = method == "POST" && path == PairPath;
        if (!headers.TryGetValue(Header, out var value)) return null;
        var fields = value.Split('.');
        var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        if (fields.Length != 3 || !long.TryParse(fields[0], out var time) || Math.Abs((double)now - time) > 30000
            || !Guid.TryParseExact(fields[1], "D", out var id) || fields[2].Length != 64 || !fields[2].All(Uri.IsHexDigit)) return null;
        var nonce = fields[0] + "." + fields[1];
        var target = headers.GetValueOrDefault("X-Workshop-Computer-Id") ?? "";
        if (target != computer && !(pair && target.Length == 0)) return null;
        var digest = headers.GetValueOrDefault("X-Content-SHA256") ?? "";
        var slot = web ? headers.GetValueOrDefault("X-Workshop-Grant") ?? "" : Phone;
        if (web && (slot.Length != 32 || !slot.All(Uri.IsHexDigit))) return null;
        var message = string.Join("\n", "workshop-v1", nonce, method, path, target, digest, origin ?? "");
        lock (gate)
        {
            var file = FileFor(slot);
            byte[] key;
            if (pair)
            {
                if (!pending.TryGetValue(web, out var entry)) return null;
                if (clock.GetElapsedTime(entry.Started) >= TimeSpan.FromMinutes(3)) { Cancel(web); return null; }
                key = entry.Key.ToArray();
                if (web && slot != Convert.ToHexString(SHA256.HashData(key)[..16])) return null;
            }
            else
            {
                if (!File.Exists(file)) return null;
                var grant = DataProtection.Unprotect(File.ReadAllBytes(file));
                if (grant.Length < 32 || Encoding.UTF8.GetString(grant, 32, grant.Length - 32) != (origin ?? "")) return null;
                key = grant[..32];
                CryptographicOperations.ZeroMemory(grant);
            }
            var mac = HMACSHA256.HashData(key, Encoding.UTF8.GetBytes(message));
            if (!CryptographicOperations.FixedTimeEquals(mac, Convert.FromHexString(fields[2]))) return null;
            foreach (var item in seen.Where(p => p.Value < now).Select(p => p.Key).ToArray()) seen.Remove(item);
            if (seen.Count >= 8192 || !seen.TryAdd(id, now + 60000)) return null;
            byte[]? receipt = null;
            if (pair)
            {
                var grant = RandomNumberGenerator.GetBytes(32);
                var wrapped = Convert.ToHexString(AgentLanEndpoint.Seal(key, grant, "workshop-pair:" + nonce + ":" + computer));
                var proof = HMACSHA256.HashData(key, Encoding.UTF8.GetBytes("paired\n" + nonce + "\n" + computer + "\n" + wrapped));
                if (web) slot = Convert.ToHexString(SHA256.HashData(grant)[..16]);
                file = FileFor(slot);
                var temp = file + "." + Guid.NewGuid().ToString("N");
                try
                {
                    File.WriteAllBytes(temp, DataProtection.Protect([.. grant, .. Encoding.UTF8.GetBytes(origin ?? "")]));
                    File.Move(temp, file, true);
                }
                finally { File.Delete(temp); }
                if (web) Cancel(true); else Cancel();
                Disconnect(slot);
                receipt = JsonSerializer.SerializeToUtf8Bytes(new { computerId = computer, grant = wrapped, proof = Convert.ToHexString(proof) });
                CryptographicOperations.ZeroMemory(key);
                key = grant;
            }
            if (!lifetimes.TryGetValue(slot, out var lifetime)) lifetimes[slot] = lifetime = new();
            return new Access(key, nonce, lifetime.Token, receipt);
        }
    }
}
