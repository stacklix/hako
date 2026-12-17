using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Kage.Core;

// The session key is delivered only through the authenticated cloud connection.
// HTTP carries AES-GCM ciphertext, never this key or unencrypted device data.
internal sealed class AgentLanEndpoint(IAgentDispatcher dispatcher, SecretCommands? secrets = null)
{
    internal const string Command = "query.network.lan";
    internal const string SecretPath = "/agent/v1/secrets";
    private sealed record SecretTicket(byte[] Key, long Expires);
    private readonly byte[] key = RandomNumberGenerator.GetBytes(32);
    private readonly Dictionary<Guid, SecretTicket> tickets = new();
    internal DevicePairing? Pairing { get; init; }
    internal int Port { get; set; }
    internal Func<string, WebSocket, CancellationToken, Task>? OpenStream { get; set; }
    internal object Snapshot() => new { enabled = Port > 0, protocol = "hako-agent-lan-v1", port = Port,
        addresses = Addresses(), token = Port > 0 ? Convert.ToBase64String(key) : null };
    internal object IssueSecretTicket()
    {
        var port = Port;
        if (port <= 0 || secrets is null)
            throw new AgentActionException("secret_direct_required", "请先在 Kage 启用设备直连。");
        var id = Guid.NewGuid();
        var now = Environment.TickCount64;
        var ticket = new SecretTicket(RandomNumberGenerator.GetBytes(32), now + 30000);
        lock (tickets)
        {
            foreach (var expired in tickets.Where(item => item.Value.Expires <= now).Select(item => item.Key).ToArray())
                tickets.Remove(expired);
            if (tickets.Count >= 64)
                throw new AgentActionException("secret_channel_busy", "密钥连接请求较多，请稍后重试。");
            tickets.Add(id, ticket);
        }
        return new { id, port, addresses = Addresses(), token = Convert.ToBase64String(ticket.Key) };
    }

    internal void ClearSecretTickets()
    {
        lock (tickets) tickets.Clear();
    }
    internal static string[] Addresses() => Kage.Platform.WorkshopRegistration.Snapshot(1).Addresses.Order().ToArray();
    internal static bool IsPrivateIPv4(IPAddress address)
    {
        if (address.AddressFamily != AddressFamily.InterNetwork) return false;
        var b = address.GetAddressBytes();
        return b[0] == 10 || b[0] == 172 && b[1] is >= 16 and <= 31 || b[0] == 192 && b[1] == 168;
    }
    internal static byte[] Seal(byte[] key, byte[] plain, string direction)
    {
        var combined = new byte[12 + plain.Length + 16];
        RandomNumberGenerator.Fill(combined.AsSpan(0, 12));
        using var cipher = new AesGcm(key, 16);
        cipher.Encrypt(combined.AsSpan(0, 12), plain, combined.AsSpan(12, plain.Length), combined.AsSpan(12 + plain.Length),
            Encoding.UTF8.GetBytes("hako-agent-lan-v1:" + direction));
        return combined;
    }
    internal static byte[] Open(byte[] key, byte[] combined, string direction)
    {
        if (combined.Length is < 28 or > 65564) throw new InvalidDataException("Invalid LAN payload size.");
        var plain = new byte[combined.Length - 28];
        using var cipher = new AesGcm(key, 16);
        cipher.Decrypt(combined.AsSpan(0, 12), combined.AsSpan(12, plain.Length), combined.AsSpan(12 + plain.Length), plain,
            Encoding.UTF8.GetBytes("hako-agent-lan-v1:" + direction));
        return plain;
    }
    internal async Task<byte[]> HandleAsync(byte[] body, CancellationToken token, bool secretChannel = false)
    {
        using var wire = JsonDocument.Parse(body);
        if (wire.RootElement.GetProperty("version").GetInt32() != 1) throw new InvalidDataException("Invalid LAN version.");
        var cipherKey = key;
        var ticketId = Guid.Empty;
        if (secretChannel)
        {
            if (!Guid.TryParse(wire.RootElement.GetProperty("ticketId").GetString(), out ticketId)) throw new InvalidDataException("Invalid ticket.");
            lock (tickets)
            {
                if (!tickets.TryGetValue(ticketId, out var ticket) || ticket.Expires <= Environment.TickCount64)
                    throw new InvalidDataException("Expired ticket.");
                cipherKey = ticket.Key;
            }
        }
        var context = secretChannel ? "secrets:" : "";
        var decoded = Open(cipherKey, Convert.FromBase64String(wire.RootElement.GetProperty("payload").GetString()!), context + "request");
        object reply;
        string? id;
        try
        {
            using var request = JsonDocument.Parse(decoded);
            var root = request.RootElement;
            id = root.GetProperty("id").GetString();
            if (!Guid.TryParse(id, out _) || Math.Abs((double)DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() - root.GetProperty("timestamp").GetInt64()) > 30000)
                throw new InvalidDataException("Expired LAN request.");
            if (secretChannel)
            {
                // Consume only an authenticated ticket, before any mutation can run.
                lock (tickets)
                {
                    if (!tickets.Remove(ticketId, out var ticket) || ticket.Expires <= Environment.TickCount64)
                        throw new InvalidDataException("Ticket already consumed or expired.");
                }
            }
            try
            {
                var method = root.GetProperty("method").GetString()!;
                var version = root.GetProperty("version").GetInt32();
                var parameters = root.GetProperty("params");
                using var budget = CancellationTokenSource.CreateLinkedTokenSource(token);
                budget.CancelAfter(TimeSpan.FromSeconds(8));
                object? result;
                if (secretChannel)
                {
                    if (secrets is null || !SecretCommands.IsSecret(method))
                        throw new AgentActionException("unsupported_method", "密钥通道只处理密钥命令。");
                    result = await secrets.InvokeAsync(method, version, parameters, budget.Token);
                }
                else
                {
                    if (method == SecretCommands.Connection || SecretCommands.IsSecret(method))
                        throw new AgentActionException("secret_direct_required", "请使用独立的密钥通道。");
                    if (!method.StartsWith("query.", StringComparison.Ordinal))
                        throw new AgentActionException("query_only", "局域网数据通道只支持 query 命令。");
                    result = await dispatcher.InvokeAsync(method, version, parameters, budget.Token);
                }
                reply = new { id, result };
            }
            catch (AgentActionException error) { reply = new { id, error = new { code = error.Code, message = error.Message } }; }
            catch (Exception error) when (error is not OperationCanceledException || !token.IsCancellationRequested)
            { reply = new { id, error = new { code = "query_failed", message = secretChannel ? "密钥请求失败。" : "局域网数据查询失败。" } }; }
        }
        finally { CryptographicOperations.ZeroMemory(decoded); }
        var plain = JsonSerializer.SerializeToUtf8Bytes(reply, AgentConnection.Json);
        try
        {
            var payload = plain.Length <= 65536 ? plain :
                JsonSerializer.SerializeToUtf8Bytes(new { id, error = new { code = "result_too_large", message = "查询结果超过大小限制。" } });
            return JsonSerializer.SerializeToUtf8Bytes(new { version = 1, payload = Convert.ToBase64String(Seal(cipherKey, payload, context + "response")) });
        }
        finally { CryptographicOperations.ZeroMemory(plain); }
    }
}
