using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace Kage.Core;

internal sealed partial class DevicePairing
{
    internal const string TerminalCommand = "terminal.open";
    internal const string TerminalPrefix = "/agent/v1/terminal/";
    private readonly Dictionary<string, TerminalTicket> waiting = new();
    private readonly SemaphoreSlim terminals = new(AgentSshTunnel.MaxSessions);
    private CancellationTokenSource authorization = new();

    internal sealed record TerminalTicket(string Id, byte[] Key, long Expires, CancellationToken Revoked);

    // Called under the pairing lock. A grant change also closes already upgraded sockets.
    private void ResetTerminals()
    {
        waiting.Clear();
        var old = authorization;
        authorization = new();
        _ = old.CancelAsync();
    }

    private object IssueTerminal()
    {
        var now = Environment.TickCount64;
        foreach (var expired in waiting.Where(p => p.Value.Expires <= now).Select(p => p.Key).ToArray()) waiting.Remove(expired);
        if (waiting.Count >= AgentSshTunnel.MaxSessions) throw new InvalidDataException();
        var id = Guid.NewGuid().ToString("D");
        var key = RandomNumberGenerator.GetBytes(32);
        waiting.Add(id, new(id, key, now + 15000, authorization.Token));
        return new { id, key };
    }

    internal TerminalTicket TakeTerminal(string path, string? header)
    {
        if (!path.StartsWith(TerminalPrefix, StringComparison.Ordinal) ||
            header?.Length != 51 || !header.StartsWith("Bearer ", StringComparison.Ordinal)) throw new InvalidDataException();
        var id = path[TerminalPrefix.Length..];
        lock (gate)
        {
            if (!waiting.TryGetValue(id, out var ticket) || ticket.Expires <= Environment.TickCount64)
                throw new InvalidDataException();
            var grant = Credentials(false);
            try
            {
                var expected = HMACSHA256.HashData(grant.AsSpan(32), Encoding.UTF8.GetBytes("GET " + path));
                if (!CryptographicOperations.FixedTimeEquals(expected, Convert.FromBase64String(header[7..])))
                    throw new InvalidDataException();
            }
            finally { CryptographicOperations.ZeroMemory(grant); }
            waiting.Remove(id);
            return ticket;
        }
    }

    internal async Task RunTerminalAsync(TerminalTicket ticket, WebSocket socket, CancellationToken stopping)
    {
        using var life = CancellationTokenSource.CreateLinkedTokenSource(ticket.Revoked, stopping);
        var token = life.Token;
        var prefix = "terminal:" + ticket.Id + ":";
        ulong sent = 0, received = 0;
        async Task Send(int kind, byte[] data, CancellationToken cancellation)
        {
            using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
            deadline.CancelAfter(TimeSpan.FromSeconds(10));
            if (kind == 0)
            {
                await socket.CloseOutputAsync(WebSocketCloseStatus.NormalClosure, null, deadline.Token);
                life.Cancel();
                return;
            }
            var plain = new byte[1 + data.Length];
            plain[0] = (byte)kind;
            data.CopyTo(plain, 1);
            var encrypted = AgentLanEndpoint.Seal(ticket.Key, plain, prefix + "server:" + sent++);
            await socket.SendAsync(encrypted.AsMemory(), WebSocketMessageType.Binary, true, deadline.Token);
        }
        Task Status(string value) => Send(1, Encoding.UTF8.GetBytes(value), token);
        if (!terminals.Wait(0)) { await Status("ssh_busy"); return; }
        try
        {
            await Status("terminal_transport_ready");
            await using var ssh = new AgentSshTunnel(ticket.Id, Send, token, webAdmin: true);
            var buffer = new byte[65564];
            while (!token.IsCancellationRequested)
            {
                var count = 0;
                while (true)
                {
                    var frame = await socket.ReceiveAsync(buffer.AsMemory(count), token);
                    if (frame.MessageType == WebSocketMessageType.Close) return;
                    if (frame.MessageType != WebSocketMessageType.Binary) throw new InvalidDataException();
                    count += frame.Count;
                    if (frame.EndOfMessage) break;
                    if (count == buffer.Length) throw new InvalidDataException();
                }
                var plain = AgentLanEndpoint.Open(ticket.Key, buffer[..count], prefix + "client:" + received++);
                try
                {
                    if (plain.Length < 2 || !ssh.TryWrite(plain[0], plain[1..])) throw new InvalidDataException();
                }
                finally { CryptographicOperations.ZeroMemory(plain); }
            }
        }
        finally
        {
            terminals.Release();
            CryptographicOperations.ZeroMemory(ticket.Key);
        }
    }
}
