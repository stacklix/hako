using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Kage.Platform;

// Header snapshots retain duplicates. Credential values, dynamic paths, bodies
// and exception messages must never enter this log.
internal sealed class WorkshopLocalConnectionLog(string? profileDirectory, string role, long maximumBytes = 1_048_576)
{
    private static readonly object gate = new();
    private string Role => role;

    internal sealed class Connection(WorkshopLocalConnectionLog log, IPEndPoint? peer, int localPort)
    {
        internal string Id { get; } = Guid.NewGuid().ToString("N");
        internal string Stage = "peer";
        internal string? Reason;
        internal string? Method;
        internal string? Version;
        internal string? Endpoint;
        internal string? Header;
        internal int? HeaderCount;
        internal bool? HasOrigin;
        internal int? Status;
        private HeaderEntry[]? requestHeaders;
        private readonly Stopwatch elapsed = Stopwatch.StartNew();

        internal void CaptureHeaders(IEnumerable<string> lines)
        {
            var snapshot = new List<HeaderEntry>();
            foreach (var line in lines)
            {
                var colon = line.IndexOf(':');
                if (colon < 1) continue;
                var name = HeaderName(line[..colon].Trim());
                snapshot.Add(new(name, HeaderValue(name, line[(colon + 1)..].Trim())));
            }
            requestHeaders = snapshot.ToArray();
            HeaderCount = requestHeaders.Length;
            HasOrigin = snapshot.Exists(entry => entry.Name == "origin");
        }

        internal InvalidDataException Reject(string reason)
        {
            Reason = reason;
            return new InvalidDataException(reason);
        }

        internal void Write(string name, Exception? error = null) => log.Write(new {
            time = DateTimeOffset.UtcNow, processId = Environment.ProcessId, connectionId = Id,
            role = log.Role, @event = name, stage = Stage, reason = Reason,
            peerAddress = peer?.Address.IsIPv4MappedToIPv6 == true
                ? peer.Address.MapToIPv4().ToString() : peer?.Address.ToString(),
            peerPort = peer?.Port, localPort, elapsedMs = elapsed.ElapsedMilliseconds,
            method = Method, httpVersion = Version, endpoint = Endpoint, header = Header,
            headerCount = HeaderCount, hasOrigin = HasOrigin, httpStatus = Status, requestHeaders,
            errorType = error?.GetType().Name, hResult = error?.HResult,
            socketError = (error as SocketException ?? error?.InnerException as SocketException)?.SocketErrorCode.ToString(),
            webSocketError = (error as WebSocketException)?.WebSocketErrorCode.ToString()
        });
    }

    internal sealed record HeaderEntry(string Name, string Value);

    internal static string HeaderName(string name)
    {
        if (name.Length is 0 or > 128 || !Regex.IsMatch(name, "^[!#$%&'*+.^_`|~0-9A-Za-z-]+$")) return "[invalid]";
        if (Regex.IsMatch(name, "[0-9a-fA-F]{32,}")) return "[REDACTED]";
        return name.ToLowerInvariant();
    }

    private static string HeaderValue(string name, string value)
    {
        // Unknown extension headers can contain arbitrary application credentials.
        // Keep their names while limiting visible values to protocol/proxy metadata.
        if (name is not ("host" or "origin" or "connection" or "upgrade" or "content-length" or "transfer-encoding"
            or "sec-websocket-version" or "sec-websocket-extensions" or "x-app-id"
            or "x-forwarded-for" or "x-forwarded-host" or "x-forwarded-proto" or "x-forwarded-port"
            or "x-forwarded-server" or "x-forwarded-scheme" or "x-forwarded-ssl" or "x-real-ip" or "forwarded"
            or "via" or "user-agent" or "accept" or "accept-encoding" or "accept-language"
            or "cache-control" or "pragma" or "te" or "cdn-loop")) return "[REDACTED]";
        if (name is "x-forwarded-for" or "x-real-ip")
            foreach (var address in value.Split(','))
                if (!IPAddress.TryParse(address.Trim(), out _)) return "[REDACTED]";
        if (name == "origin" && value != "null"
            && (!Uri.TryCreate(value, UriKind.Absolute, out var origin) || origin.UserInfo.Length != 0
                || origin.Query.Length != 0 || origin.Fragment.Length != 0 || origin.AbsolutePath != "/")) return "[REDACTED]";
        value = Regex.Replace(value, "[0-9a-fA-F]{32,}", "[REDACTED]");
        return value.Length <= 512 ? value : value[..512] + "[truncated]";
    }

    internal Connection Begin(IPEndPoint? peer, int localPort) => new(this, peer, localPort);

    private void Write(object record)
    {
        if (profileDirectory is null) return;
        try
        {
            lock (gate)
            {
                var directory = Path.Combine(profileDirectory, "logs");
                Directory.CreateDirectory(directory);
                var filename = role switch {
                    "device" => "device-local-connection.jsonl",
                    "command" => "command-workshop-local-connection.jsonl",
                    _ => "workshop-local-connection.jsonl"
                };
                var path = Path.Combine(directory, filename);
                if (File.Exists(path) && new FileInfo(path).Length >= maximumBytes)
                    File.Move(path, path + ".previous", true);
                File.AppendAllText(path, JsonSerializer.Serialize(record) + "\n");
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Security.SecurityException)
        { Debug.WriteLine("Local connection log unavailable: " + error.GetType().Name); }
    }
}
