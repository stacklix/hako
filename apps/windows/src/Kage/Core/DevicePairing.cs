using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Kage.Platform;

namespace Kage.Core;

// A local grant is independent of the account, workshop and server-issued LAN tickets.
internal sealed partial class DevicePairing(string profile, IAgentDispatcher dispatcher, TimeProvider? timeProvider = null)
{
    internal const string PathName = "/agent/v1/paired";
    private readonly string file = Path.Combine(profile, "device-pairing.dat");
    private readonly object gate = new();
    private readonly Dictionary<Guid, long> seen = new();
    private Guid session = Guid.NewGuid();
    private byte[]? pending;
    private readonly TimeProvider clock = timeProvider ?? TimeProvider.System;
    private long started;

    private readonly string identityPath = Path.Combine(profile, "device-identity.txt");
    internal string DeviceId
    {
        get
        {
            lock (gate)
            {
                if (!File.Exists(identityPath))
                    SaveIdentity(Convert.ToHexString(RandomNumberGenerator.GetBytes(12)));
                var id = File.ReadAllText(identityPath);
                if (!ValidIdentity(id)) throw new InvalidDataException("Invalid device identity.");
                return id;
            }
        }
    }

    private static bool ValidIdentity(string id) => id.Length is > 0 and <= 121 &&
        id.All(c => char.IsAsciiLetterOrDigit(c) || c is '-' or '_');

    private void SaveIdentity(string id)
    {
        Directory.CreateDirectory(profile);
        var temporary = identityPath + "." + Guid.NewGuid().ToString("N");
        try { File.WriteAllText(temporary, id); File.Move(temporary, identityPath, true); }
        finally { File.Delete(temporary); }
    }

    // Only a server-authenticated identity may replace the offline device ID.
    internal void Registered(string id)
    {
        if (!ValidIdentity(id)) return;
        lock (gate)
        {
            if (File.Exists(identityPath) && File.ReadAllText(identityPath) == id) return;
            SaveIdentity(id);
            Cancel();
            ResetTerminals();
            session = Guid.NewGuid();
            seen.Clear();
        }
    }

    internal string Begin()
    {
        lock (gate)
        {
            Cancel();
            string code;
            do { code = RandomNumberGenerator.GetString("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789", 8); }
            while (!code.Any(char.IsAsciiLetterUpper) || !code.Any(char.IsAsciiDigit));
            pending = Encoding.UTF8.GetBytes(code);
            started = clock.GetTimestamp();
            return code[..4] + "-" + code[4..];
        }
    }

    internal void Cancel()
    {
        lock (gate)
        {
            if (pending != null) CryptographicOperations.ZeroMemory(pending);
            pending = null;
        }
    }

    internal void Revoke()
    {
        lock (gate)
        {
            Cancel();
            File.Delete(file);
            ResetTerminals();
            session = Guid.NewGuid();
            seen.Clear();
        }
    }

    internal bool Paired => File.Exists(file);

    private byte[] Credentials(bool pairing)
    {
        if (!pairing)
        {
            if (!Paired) throw new InvalidDataException();
            var grant = DataProtection.Unprotect(File.ReadAllBytes(file));
            if (grant.Length != 64) throw new InvalidDataException();
            return grant;
        }
        if (pending == null || clock.GetElapsedTime(started) >= TimeSpan.FromMinutes(3)) { Cancel(); throw new InvalidDataException(); }
        return SHA512.HashData(pending);
    }

    private byte[] Issue()
    {
        var grant = RandomNumberGenerator.GetBytes(64);
        Directory.CreateDirectory(profile);
        var temporary = file + "." + Guid.NewGuid().ToString("N");
        try
        {
            File.WriteAllBytes(temporary, DataProtection.Protect(grant));
            File.Move(temporary, file, true);
        }
        finally { File.Delete(temporary); }
        Cancel();
        ResetTerminals();
        session = Guid.NewGuid();
        seen.Clear();
        return grant;
    }

    private IEnumerable<AgentCapability> Capabilities => dispatcher.Capabilities
        .Where(c => c.Name != AgentLanEndpoint.Command && c.Name != SecretCommands.Connection)
        .Concat(GuardianDispatcher.AdminCapabilities).Append(new AgentCapability(TerminalCommand, 1));

    internal async Task<byte[]> HandleAsync(byte[] body, string? authorization, CancellationToken token)
    {
        if (authorization == null || authorization.Length != 51 || !authorization.StartsWith("Bearer ", StringComparison.Ordinal))
            throw new InvalidDataException();
        using var envelope = JsonDocument.Parse(body);
        var wire = envelope.RootElement;
        if (wire.GetProperty("version").GetInt32() != 1) throw new InvalidDataException();
        var pairing = wire.GetProperty("pair").GetBoolean();
        var prefix = pairing ? "pair:" : "paired:";
        byte[] key;
        string id, method;
        int version;
        JsonElement parameters;
        object? result = null;
        // Consume the code or reserve the request ID atomically, before any side effect.
        lock (gate)
        {
            var grant = Credentials(pairing);
            try
            {
                var proof = HMACSHA256.HashData(grant.AsSpan(32), body);
                if (!CryptographicOperations.FixedTimeEquals(proof, Convert.FromBase64String(authorization[7..])))
                    throw new InvalidDataException();
                key = grant[..32];
            }
            finally { CryptographicOperations.ZeroMemory(grant); }
            var plain = AgentLanEndpoint.Open(key, wire.GetProperty("payload").GetBytesFromBase64(), prefix + "request");
            try
            {
                using var request = JsonDocument.Parse(plain);
                var root = request.RootElement;
                id = root.GetProperty("id").GetString() ?? "";
                method = root.GetProperty("method").GetString() ?? "";
                version = root.GetProperty("version").GetInt32();
                parameters = root.GetProperty("params").Clone();
                var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                if (!Guid.TryParse(id, out var uuid) || Math.Abs((double)now - root.GetProperty("timestamp").GetInt64()) > 30000
                    || pairing != (method == "pair") || parameters.ValueKind != JsonValueKind.Object)
                    throw new InvalidDataException();
                if (pairing || method == "hello")
                {
                    if (version != 1 || parameters.EnumerateObject().Any(p => p.Name != "deviceId")) throw new InvalidDataException();
                    var deviceId = DeviceId;
                    if (parameters.TryGetProperty("deviceId", out var requested) && requested.GetString() != deviceId)
                        throw new InvalidDataException();
                    var issued = pairing ? Issue() : null;
                    result = new { deviceId, grant = issued, session, name = Environment.MachineName, capabilities = Capabilities.ToArray() };
                }
                else
                {
                    if (root.GetProperty("session").GetGuid() != session ||
                        !Capabilities.Any(c => c.Name == method && c.Version == version)) throw new InvalidDataException();
                    foreach (var expired in seen.Where(p => p.Value < now).Select(p => p.Key).ToArray()) seen.Remove(expired);
                    if (seen.Count >= 4096 || !seen.TryAdd(uuid, now + 60000)) throw new InvalidDataException();
                    if (method == TerminalCommand)
                    {
                        if (parameters.EnumerateObject().Any()) throw new InvalidDataException();
                        result = IssueTerminal();
                    }
                }
            }
            finally { CryptographicOperations.ZeroMemory(plain); }
        }
        object reply;
        try
        {
            if (result == null)
            {
                using var budget = CancellationTokenSource.CreateLinkedTokenSource(token);
                budget.CancelAfter(TimeSpan.FromSeconds(10));
                result = method.StartsWith("admin.", StringComparison.Ordinal)
                    ? await LocalRpc.CallAsync(LocalRpc.GuardianPipe(profile), new("admin", method, version, parameters), budget.Token)
                    : await dispatcher.InvokeAsync(method, version, parameters, budget.Token);
            }
            reply = new { id, result };
        }
        catch (AgentActionException e) { reply = new { id, error = new { code = e.Code, message = e.Message } }; }
        catch (Exception) when (!token.IsCancellationRequested)
        { reply = new { id, error = new { code = "request_failed", message = "直连请求失败，请先确认执行结果。" } }; }
        var bytes = JsonSerializer.SerializeToUtf8Bytes(reply, AgentConnection.Json);
        try
        {
            var data = bytes.Length <= 65536 ? bytes : JsonSerializer.SerializeToUtf8Bytes(new
                { id, error = new { code = "result_too_large", message = "直连结果过大。" } });
            return JsonSerializer.SerializeToUtf8Bytes(new { version = 1, payload = AgentLanEndpoint.Seal(key, data, prefix + "response") });
        }
        finally { CryptographicOperations.ZeroMemory(bytes); CryptographicOperations.ZeroMemory(key); }
    }
}
