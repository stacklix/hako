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
using Kage.Core;

namespace Kage.Platform;

// A separate, explicitly enabled LAN endpoint. It shares the dispatcher and
// durable Workshop workers with the cloud transport; closing a socket never
// cancels an execution. Device traffic uses a separate listener and dispatcher.
internal sealed partial class WorkshopLocalServer : IAsyncDisposable
{
    private readonly IWorkshopDispatcher dispatcher;
    private readonly Func<string?> computerId;
    private readonly string localId;
    private readonly string? accessToken;
    private readonly AgentLanEndpoint? lan;
    private readonly bool deviceOnly;
    private readonly WorkshopPairing? pairing;
    private readonly string? legacyComputerId;
    private readonly Func<string?>? browserOrigin;
    private readonly WorkshopLocalConnectionLog diagnostics;
    private readonly CancellationTokenSource stopping = new();
    private readonly HashSet<Task> clients = new();
    private readonly object gate = new();
    private readonly SemaphoreSlim capacity = new(16, 16);
    private readonly Task accepting;
    private volatile bool recovering;
    public int Port { get; }
    internal bool IsListening => !stopping.IsCancellationRequested && !accepting.IsCompleted && !recovering;

    internal WorkshopLocalServer(IWorkshopDispatcher dispatcher, int port, Func<string?> computerId, string identity, string? accessToken = null, AgentLanEndpoint? lan = null, IPAddress? bindAddress = null, bool deviceOnly = false, string? legacyComputerId = null, string? profileDirectory = null, Func<string?>? browserOrigin = null, WorkshopPairing? pairing = null, bool isolatedFixture = false,
        Func<TcpListener, CancellationToken, ValueTask<TcpClient>>? acceptClient = null)
    {
        this.browserOrigin = browserOrigin;
        this.pairing = pairing;
        if (!deviceOnly && accessToken == null && pairing == null && !(isolatedFixture && port == 0))
            throw new ArgumentException("Workshop listener requires independent pairing.");
        this.legacyComputerId = legacyComputerId;
        this.deviceOnly = deviceOnly;
        if (deviceOnly && lan is null) throw new ArgumentException("Device listener requires its dispatcher.");
        this.lan = lan;
        this.dispatcher = dispatcher; this.computerId = computerId;
        this.accessToken = accessToken;
        diagnostics = new(profileDirectory, deviceOnly ? "device" : accessToken is null ? "workshop" : "command");
        localId = "lan-" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(identity)))[..16].ToLowerInvariant();
        var address = bindAddress ?? (accessToken is null ? WorkshopRegistration.BindAddress : IPAddress.Loopback);
        var listener = Listen(address, port);
        Port = ((IPEndPoint)listener.LocalEndpoint).Port;
        accepting = AcceptAsync(listener, address, acceptClient ?? ((source, token) => source.AcceptTcpClientAsync(token)));
    }

    private static TcpListener Listen(IPAddress address, int port)
    {
        var listener = new TcpListener(address, port);
        try
        {
            if (address.Equals(IPAddress.IPv6Any)) listener.Server.DualMode = true;
            listener.Start(16);
            return listener;
        }
        catch { listener.Dispose(); throw; }
    }

    private async Task AcceptAsync(TcpListener? listener, IPAddress address,
        Func<TcpListener, CancellationToken, ValueTask<TcpClient>> acceptClient)
    {
        // This loop owns the listening socket. A rebind must never race shutdown
        // or cancel work already handed to a connected client.
        var token = stopping.Token;
        var failures = 0;
        try
        {
            while (!token.IsCancellationRequested)
            {
                TcpClient client;
                try
                {
                    listener ??= Listen(address, Port);
                    var pending = acceptClient(listener, token);
                    if (recovering && !pending.IsFaulted && !pending.IsCanceled)
                    {
                        recovering = false;
                        var trace = diagnostics.Begin(null, Port);
                        trace.Stage = "accept";
                        trace.Write("listener_recovered");
                    }
                    client = await pending.ConfigureAwait(false);
                    failures = 0;
                }
                catch (Exception error) when (!token.IsCancellationRequested && error is not OutOfMemoryException)
                {
                    recovering = true;
                    var trace = diagnostics.Begin(null, Port);
                    trace.Stage = listener == null ? "bind" : "accept";
                    trace.Write("listener_failed", error);
                    // A reset while accepting usually leaves the socket usable.
                    // Replace a broken listener, always on the original endpoint.
                    failures = Math.Min(failures + 1, 7);
                    if (failures >= 3 || error is InvalidOperationException)
                    {
                        listener?.Dispose();
                        listener = null;
                    }
                    await Task.Delay(Math.Min(5000, 100 << (failures - 1)), token).ConfigureAwait(false);
                    continue;
                }
                if (!capacity.Wait(0))
                {
                    client.Dispose();
                    var trace = diagnostics.Begin(null, Port);
                    trace.Reason = "capacity_exceeded"; trace.Write("rejected");
                    continue;
                }
                var work = Task.Run(() => RunClientAsync(client));
                lock (gate) clients.Add(work);
                _ = work.ContinueWith(_ => { lock (gate) clients.Remove(work); }, TaskScheduler.Default);
            }
        }
        catch (Exception e) when (stopping.IsCancellationRequested && e is OperationCanceledException or SocketException or ObjectDisposedException) { }
        finally { listener?.Dispose(); }
    }

    private async Task RunClientAsync(TcpClient client)
    {
        WorkshopLocalConnectionLog.Connection? trace = null;
        try
        {
            // RemoteEndPoint can itself throw if the peer reset after accept.
            trace = diagnostics.Begin(client.Client.RemoteEndPoint as IPEndPoint, Port);
            trace.Write("accepted");
            await ServeAsync(client, trace);
        }
        catch (Exception error) when (error is not OutOfMemoryException)
        {
            (trace ?? diagnostics.Begin(null, Port)).Write("client_failed", error);
        }
        finally { client.Dispose(); capacity.Release(); }
    }

    internal static bool IsLANPeer(IPAddress address)
    {
        if (address.IsIPv4MappedToIPv6) address = address.MapToIPv4();
        if (IPAddress.IsLoopback(address)) return true;
        var raw = address.GetAddressBytes();
        var privateAddress = raw.Length == 4
            ? raw[0] == 10 || raw[0] == 192 && raw[1] == 168 || raw[0] == 172 && raw[1] is >= 16 and <= 31 || raw[0] == 169 && raw[1] == 254
            : (raw[0] & 0xfe) == 0xfc || raw[0] == 0xfe && (raw[1] & 0xc0) == 0x80;
        if (!privateAddress) return false;
        foreach (var adapter in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (adapter.OperationalStatus != OperationalStatus.Up || adapter.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
            foreach (var local in adapter.GetIPProperties().UnicastAddresses)
            {
                var own = local.Address;
                if (own.AddressFamily != address.AddressFamily || local.PrefixLength <= 0) continue;
                var peer = address.GetAddressBytes(); var bytes = own.GetAddressBytes();
                var count = local.PrefixLength;
                var matches = true;
                for (var index = 0; index < peer.Length && count > 0; index++, count -= 8)
                {
                    var mask = (byte)(0xff << Math.Max(0, 8 - count));
                    if ((peer[index] & mask) != (bytes[index] & mask)) { matches = false; break; }
                }
                if (matches) return true;
            }
        }
        return false;
    }

    private async Task ServeAsync(TcpClient client, WorkshopLocalConnectionLog.Connection trace)
    {
        using (var lifetime = CancellationTokenSource.CreateLinkedTokenSource(stopping.Token))
        {
            try
            {
                if (client.Client.RemoteEndPoint is not IPEndPoint peer || !IsLANPeer(peer.Address))
                { trace.Reason = "non_lan_peer"; trace.Write("rejected"); return; }
                client.NoDelay = true;
                var stream = client.GetStream();
                using var handshake = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
                handshake.CancelAfter(TimeSpan.FromSeconds(15));
                trace.Stage = "headers";
                DevicePairing.TerminalTicket? terminal = null;
                WorkshopPairing.Access? access = null;
                var path = await AcceptRequestAsync(stream, handshake, accessToken, trace, ticket => terminal = ticket,
                    grant => access = grant);
                using var revocation = access?.Revoked.Register(lifetime.Cancel);
                if (path is null)
                {
                    // A rejected HTTP upload may still have bytes in flight.
                    // Send FIN before draining them so closing the socket does
                    // not replace the JSON error response with a TCP reset.
                    client.Client.Shutdown(SocketShutdown.Send);
                    using var drain = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
                    drain.CancelAfter(TimeSpan.FromSeconds(1));
                    var buffer = new byte[8192];
                    try
                    {
                        for (var remaining = 2_010_000; remaining > 0;)
                        {
                            var count = await stream.ReadAsync(buffer.AsMemory(0, Math.Min(buffer.Length, remaining)), drain.Token);
                            if (count == 0) break;
                            remaining -= count;
                        }
                    }
                    catch (Exception error) when (error is OperationCanceledException or IOException or SocketException) { }
                    return;
                }
                trace.Stage = "websocket";
                using var socket = WebSocket.CreateFromStream(stream, true, null, TimeSpan.FromSeconds(15));
                if (terminal != null)
                {
                    trace.Stage = "terminal";
                    await lan!.Pairing!.RunTerminalAsync(terminal, socket, lifetime.Token);
                    return;
                }
                if (path.StartsWith("/agent/v1/streams/", StringComparison.Ordinal) && lan?.OpenStream is not null)
                {
                    var id = path["/agent/v1/streams/".Length..];
                    if (!Guid.TryParseExact(id, "D", out _)) throw new InvalidDataException("Invalid stream ID.");
                    trace.Stage = "stream";
                    await lan.OpenStream(id, socket, lifetime.Token); return;
                }
                using var writing = new SemaphoreSlim(1, 1);
                async Task Send(object frame)
                {
                    var bytes = JsonSerializer.SerializeToUtf8Bytes(frame, WorkshopProtocol.Json);
                    if (bytes.Length > 64 * 1024) throw new InvalidDataException("Direct reply is too large.");
                    using var timeout = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
                    timeout.CancelAfter(TimeSpan.FromSeconds(5));
                    await writing.WaitAsync(timeout.Token);
                    try
                    {
                        if (access == null) await socket.SendAsync(bytes, WebSocketMessageType.Text, true, timeout.Token);
                        else await socket.SendAsync(access.Seal(bytes), WebSocketMessageType.Binary, true, timeout.Token);
                    }
                    finally { writing.Release(); }
                }
                trace.Stage = "welcome";
                await Send(new { kind = "welcome", protocol = WorkshopProtocol.Name, computerId = computerId() ?? localId, legacyComputerId });
                trace.Stage = "session";
                trace.Write("ready");
                var workers = new List<Task>();
                var subscriptions = new Dictionary<string, (CancellationTokenSource Lifetime, Task Worker)>();
                var reading = WorkshopSocketMessage.ReadAsync(socket, lifetime.Token, access);
                try
                {
                    if (path.StartsWith("/workshop/v1/events/", StringComparison.Ordinal))
                    {
                        var parts = path.Split('/');
                        if (parts.Length != 6 || !Guid.TryParse(parts[4], out _) || !long.TryParse(parts[5], out var cursor) || cursor < 0)
                            throw new InvalidDataException("Invalid subscription.");
                        var parameters = JsonSerializer.SerializeToElement(new { operationId = parts[4], cursor });
                        var pushing = Task.Run(async () =>
                        {
                            try { await dispatcher.WatchAsync(parameters, page => Send(new { kind = "event", result = page }), lifetime.Token); }
                            catch (OperationCanceledException) when (lifetime.IsCancellationRequested) { }
                            catch (Exception e)
                            {
                                var error = WorkshopProtocol.Failure(e);
                                await Send(new { kind = "failure", error });
                            }
                        });
                        workers.Add(pushing);
                        // The only inbound traffic for subscriptions is WebSocket control
                        // traffic, handled by the runtime; a data frame closes the stream.
                        await Task.WhenAny(reading, pushing);
                        return;
                    }
                    if (path != "/workshop/v1") throw new InvalidDataException("Unknown direct endpoint.");
                    while (!lifetime.IsCancellationRequested)
                    {
                        using var message = await reading;
                        var command = message.RootElement.Clone();
                        reading = WorkshopSocketMessage.ReadAsync(socket, lifetime.Token, access);
                        var id = command.GetProperty("id").GetString()!;
                        if (id.Length is 0 or > 80) throw new InvalidDataException("Invalid request ID.");
                        var kind = CodexJson.Text(command, "kind");
                        if (kind == "unwatch")
                        {
                            if (subscriptions.Remove(id, out var old))
                            { old.Lifetime.Cancel(); try { await old.Worker; } catch { } finally { old.Lifetime.Dispose(); } }
                            await Send(new { kind = "unwatched", id });
                            continue;
                        }
                        if (kind == "watch")
                        {
                            foreach (var key in subscriptions.Keys.ToArray())
                                if (subscriptions[key].Worker.IsCompleted)
                                { subscriptions[key].Lifetime.Dispose(); subscriptions.Remove(key); }
                            if (subscriptions.Count >= 16 || subscriptions.ContainsKey(id))
                            { await Send(new { kind = "failure", id, error = new WorkshopError("workshop_busy", "代码工坊订阅已满。") }); continue; }
                            var watching = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
                            var worker = Task.Run(async () =>
                            {
                                try
                                {
                                    if (command.TryGetProperty("computerId", out var target) && target.GetString() != (computerId() ?? localId))
                                        throw new WorkshopException("computer_changed", "局域网地址对应的电脑已改变，请返回列表重新选择电脑。");
                                    var parameters = JsonSerializer.SerializeToElement(new {
                                        operationId = command.GetProperty("operationId").GetString(), cursor = command.GetProperty("cursor").GetInt64() });
                                    await dispatcher.WatchAsync(parameters, page => Send(new { kind = "event", id, result = page }), watching.Token);
                                }
                                catch (OperationCanceledException) when (watching.IsCancellationRequested) { }
                                catch (Exception e) { await Send(new { kind = "failure", id, error = WorkshopProtocol.Failure(e) }); }
                            });
                            subscriptions[id] = (watching, worker);
                            continue;
                        }
                        // Paired clients reserve this channel for push subscriptions.
                        if (access != null)
                        {
                            await Send(new { kind = "failure", id, error = new WorkshopError("unsupported_method", "请更新至 Hako 0.17.0 或更高版本，通过 HTTP 发送工坊请求。") });
                            continue;
                        }
                        workers.RemoveAll(value => value.IsCompleted);
                        if (workers.Count >= WorkshopProtocol.RequestLimit)
                        {
                            await Send(new { kind = "failure", id, error = new WorkshopError("workshop_busy", "代码工坊请求已满。") });
                            continue;
                        }
                        workers.Add(Task.Run(async () =>
                        {
                            try
                            {
                                if (CodexJson.Text(command, "kind") != "call") throw new WorkshopException("invalid_request", "无效的代码工坊请求。");
                                var method = command.GetProperty("method").GetString()!;
                                var result = await DispatchCallAsync(command, method, null, lifetime.Token);
                                await Send(new { kind = "result", id, result });
                            }
                            catch (OperationCanceledException) when (lifetime.IsCancellationRequested) { }
                            catch (Exception e) { await Send(new { kind = "failure", id, error = WorkshopProtocol.Failure(e) }); }
                        }));
                    }
                }
                finally
                {
                    lifetime.Cancel(); socket.Abort();
                    foreach (var subscription in subscriptions.Values) subscription.Lifetime.Cancel();
                    foreach (var subscription in subscriptions.Values)
                    { try { await subscription.Worker; } catch { } finally { subscription.Lifetime.Dispose(); } }
                    try { using var ignored = await reading; } catch { }
                    try { await Task.WhenAll(workers); } catch { }
                }
            }
            catch (Exception e) when (e is IOException or SocketException or WebSocketException or OperationCanceledException or InvalidDataException or JsonException or KeyNotFoundException or InvalidOperationException or FormatException or ArgumentException or AgentActionException or CryptographicException)
            {
                trace.Reason ??= e switch {
                    OperationCanceledException => stopping.IsCancellationRequested ? "listener_stopping" : trace.Stage == "headers" || trace.Stage == "http" ? "handshake_timeout" : "operation_cancelled",
                    EndOfStreamException => "peer_closed",
                    SocketException or IOException or WebSocketException => "transport_error",
                    _ => "invalid_protocol_data"
                };
                trace.Write(stopping.IsCancellationRequested ? "stopped" : trace.Status is null ? "rejected" : "failed", e);
            }
            finally { trace.Write("closed"); }
        }
    }

    private async Task<object?> DispatchCallAsync(JsonElement command, string method, WorkshopPairing.Access? access, CancellationToken token)
    {
        var computer = computerId() ?? localId;
        if (command.TryGetProperty("computerId", out var target) && target.GetString() is { Length: > 0 } requested && requested != computer)
            throw new WorkshopException("computer_changed", "工坊地址对应的电脑已改变，请重新选择电脑。");
        if (method == "connection.open" && access != null)
            return new { computerId = computer, legacyComputerId, protocol = WorkshopProtocol.Name };
        if (method == "computers.list")
            return new { computers = new[] {
                new { id = computer, name = Environment.MachineName, online = true, protocolVersion = 1,
                    lan = new { addresses = WorkshopRegistration.Snapshot(Port).Addresses, port = Port } }
            } };
        var parameters = command.GetProperty("params");
        return method.StartsWith("pairing.browser.", StringComparison.Ordinal) && pairing != null && access != null
            ? pairing.Manage(access, method, parameters)
            : await dispatcher.CallAsync(method, parameters, token);
    }

    private async Task ServeCallAsync(NetworkStream stream, string method, Dictionary<string, string> headers,
        WorkshopPairing.Access access, CancellationToken token, WorkshopLocalConnectionLog.Connection trace)
    {
        async Task Reply(int status, byte[] data)
        {
            var head = $"HTTP/1.1 {status} {(status == 200 ? "OK" : "Bad Request")}\r\nContent-Type: application/octet-stream\r\nContent-Length: {data.Length}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n";
            await stream.WriteAsync(Encoding.ASCII.GetBytes(head), token);
            await stream.WriteAsync(data, token);
            trace.Status = status;
            trace.Write(status == 200 ? "http_completed" : "rejected");
        }
        if (method != "POST" || headers.ContainsKey("Transfer-Encoding") || headers.ContainsKey("Upgrade")
            || headers.GetValueOrDefault("Content-Type") != "application/octet-stream"
            || !int.TryParse(headers.GetValueOrDefault("Content-Length"), System.Globalization.NumberStyles.None,
                System.Globalization.CultureInfo.InvariantCulture, out var length) || length is < 30 or > 17 * 1024 + 28)
        { await Reply(400, []); return; }

        // The signed nonce is unique per HTTP exchange. Never share a counter
        // with any other request or with the WebSocket push stream.
        var context = "workshop-call:" + access.Nonce + ":" + headers["X-Workshop-Computer-Id"] + ":";
        var body = new byte[length];
        await stream.ReadExactlyAsync(body, token);
        string id, name;
        JsonElement call;
        try
        {
            using var document = JsonDocument.Parse(AgentLanEndpoint.Open(access.Key, body, context + "client"));
            call = document.RootElement.Clone();
            id = CodexJson.Text(call, "id");
            name = CodexJson.Text(call, "method");
            if (id.Length is 0 or > 80 || name.Length == 0 || call.GetProperty("params").ValueKind != JsonValueKind.Object)
                throw new InvalidDataException();
        }
        catch (Exception e) when (e is CryptographicException or JsonException or InvalidDataException or InvalidOperationException or KeyNotFoundException)
        { await Reply(400, []); return; }
        byte[] response;
        try
        {
            token.ThrowIfCancellationRequested();
            var result = await DispatchCallAsync(call, name, access, token);
            response = JsonSerializer.SerializeToUtf8Bytes(new { kind = "result", id, result }, WorkshopProtocol.Json);
            if (response.Length > 64 * 1024) throw new WorkshopException("response_too_large", "工坊响应过大。");
        }
        catch (Exception e) when (e is not OperationCanceledException and not OutOfMemoryException)
        {
            response = JsonSerializer.SerializeToUtf8Bytes(new { kind = "failure", id, error = WorkshopProtocol.Failure(e) }, WorkshopProtocol.Json);
        }
        await Reply(200, AgentLanEndpoint.Seal(access.Key, response, context + "server"));
    }

    private async Task<string?> AcceptRequestAsync(NetworkStream stream, CancellationTokenSource timeout, string? accessToken, WorkshopLocalConnectionLog.Connection trace, Action<DevicePairing.TerminalTicket> authorizeTerminal, Action<WorkshopPairing.Access> setAccess)
    {
        var token = timeout.Token;
        var bytes = new List<byte>();
        var one = new byte[1];
        while (bytes.Count < 8192)
        {
            if (await stream.ReadAsync(one, token) == 0) throw new EndOfStreamException();
            bytes.Add(one[0]);
            if (bytes.Count >= 4 && bytes[^4] == 13 && bytes[^3] == 10 && bytes[^2] == 13 && bytes[^1] == 10) break;
        }
        var lines = Encoding.ASCII.GetString(bytes.ToArray()).Split("\r\n", StringSplitOptions.None);
        if (bytes.Count < 4 || bytes[^4] != 13 || bytes[^3] != 10 || bytes[^2] != 13 || bytes[^1] != 10)
            throw trace.Reject("headers_too_large");
        var request = lines[0].Split(' ');
        trace.Method = request[0] is "GET" or "POST" or "HEAD" or "OPTIONS" or "PUT" or "PATCH" or "DELETE" ? request[0] : "other";
        trace.Version = request.Length == 3 && request[2] is "HTTP/1.0" or "HTTP/1.1" or "HTTP/2.0" ? request[2] : "other";
        trace.Endpoint = request.Length < 2 ? "other" : request[1] switch {
            "/health" => "health", "/workshop/v1/call" => "workshop_call", "/workshop/v1" => "workshop", "/agent/v1/query" => "agent_query", AgentLanEndpoint.SecretPath => "agent_secrets", DevicePairing.PathName => "agent_paired",
            var path when path.StartsWith("/workshop/v1/images/", StringComparison.Ordinal) => "image_upload",
            var path when path.StartsWith("/workshop/v1/artifacts/", StringComparison.Ordinal) => "artifact",
            var path when path.StartsWith("/workshop/v1/events/", StringComparison.Ordinal) => "events",
            var path when path.StartsWith(DevicePairing.TerminalPrefix, StringComparison.Ordinal) => "agent_terminal",
            var path when path.StartsWith("/agent/v1/streams/", StringComparison.Ordinal) => "agent_stream",
            _ => "other"
        };
        trace.Stage = "http";
        trace.CaptureHeaders(lines.Skip(1));
        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var line in lines.Skip(1).Where(value => value.Length > 0))
        {
            var colon = line.IndexOf(':');
            if (colon < 1) throw trace.Reject("malformed_header");
            var name = line[..colon].Trim();
            var value = line[(colon + 1)..].Trim();
            if (!headers.TryAdd(name, value))
            {
                // Via is a list field: each proxy can append a separate line.
                // Preserve order without relaxing singleton/authentication fields.
                if (name.Equals("Via", StringComparison.OrdinalIgnoreCase))
                {
                    headers[name] += ", " + value;
                    continue;
                }
                trace.Header = WorkshopLocalConnectionLog.HeaderName(name);
                throw trace.Reject("duplicate_header");
            }
        }
        trace.HasOrigin = headers.ContainsKey("Origin");
        if (request.Length != 3) throw trace.Reject("malformed_request_line");
        if (request[2] != "HTTP/1.1") throw trace.Reject("unsupported_http_version");
        if (headers.TryGetValue("Origin", out var origin))
        {
            if (deviceOnly || accessToken is not null || !WorkshopOriginRules.Allows(origin, browserOrigin?.Invoke()) ||
                headers.ContainsKey("Upgrade") || !(request[0] == "POST" && (request[1] == "/workshop/v1/browser" || request[1] == "/workshop/v1/browser/events" || request[1] == WorkshopPairing.PairPath) ||
                request[0] == "PUT" && request[1].StartsWith("/workshop/v1/images/", StringComparison.Ordinal) ||
                request[0] == "GET" && request[1].StartsWith("/workshop/v1/artifacts/", StringComparison.Ordinal))) throw trace.Reject("origin_not_allowed");
        }
        if (!headers.ContainsKey("Host")) throw trace.Reject("host_missing");
        if (deviceOnly && request[1].StartsWith("/workshop/", StringComparison.Ordinal) ||
            !deviceOnly && request[1].StartsWith("/agent/", StringComparison.Ordinal))
        {
            await stream.WriteAsync(Encoding.ASCII.GetBytes("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"), token);
            trace.Status = 404; trace.Reason = "endpoint_mismatch"; trace.Write("rejected");
            return null;
        }
        if (request[0] == "POST" && request[1] is "/agent/v1/query" or AgentLanEndpoint.SecretPath or DevicePairing.PathName && deviceOnly && lan is not null && accessToken is null)
        {
            if (headers.ContainsKey("Transfer-Encoding") || !headers.TryGetValue("Content-Length", out var lengthText)
                || !int.TryParse(lengthText, out var length) || length is < 1 or > 96 * 1024)
                throw trace.Reject("invalid_lan_body_size");
            var body = new byte[length];
            await stream.ReadExactlyAsync(body, token);
            byte[] result;
            try
            {
                if (request[1] == DevicePairing.PathName)
                {
                    if (lan.Pairing == null) throw new InvalidDataException();
                    result = await lan.Pairing.HandleAsync(body, headers.GetValueOrDefault("Authorization"), token);
                }
                else result = await lan.HandleAsync(body, token, secretChannel: request[1] == AgentLanEndpoint.SecretPath);
            }
            catch (Exception error) when (error is CryptographicException or JsonException or InvalidDataException or FormatException or KeyNotFoundException or InvalidOperationException)
            { throw trace.Reject("invalid_lan_request"); }
            await stream.WriteAsync(Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " + result.Length
                + "\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"), token);
            await stream.WriteAsync(result, token);
            trace.Status = 200; trace.Write("http_completed");
            return null;
        }
        WorkshopPairing.Access? authorized = null;
        if (pairing != null && request[1].StartsWith("/workshop/", StringComparison.Ordinal))
        {
            var grant = pairing.Authorize(request[0], request[1], headers, computerId() ?? localId);
            if (grant == null || grant.Receipt != null)
            {
                var data = grant?.Receipt ?? [];
                var status = grant == null ? "401 Unauthorized" : "200 OK";
                var head = $"HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {data.Length}\r\nCache-Control: no-store\r\nConnection: close\r\n" + BrowserCors(headers) + "\r\n";
                await stream.WriteAsync(Encoding.ASCII.GetBytes(head), token);
                await stream.WriteAsync(data, token);
                trace.Status = grant == null ? 401 : 200;
                trace.Write(grant == null ? "rejected" : "http_completed");
                return null;
            }
            setAccess(grant);
            authorized = grant;
        }
        using var revoked = authorized?.Revoked.Register(timeout.Cancel);
        if (request[1] == "/workshop/v1/call" && authorized is not null && !headers.ContainsKey("Origin"))
        {
            timeout.CancelAfter(TimeSpan.FromSeconds(60));
            await ServeCallAsync(stream, request[0], headers, authorized, token, trace);
            return null;
        }
        if (!deviceOnly && accessToken is null && (request[1] == "/workshop/v1/browser" || request[1] == "/workshop/v1/browser/events"))
        {
            timeout.CancelAfter(request[1].EndsWith("/events", StringComparison.Ordinal) ? Timeout.InfiniteTimeSpan : TimeSpan.FromSeconds(60));
            await ServeBrowserAsync(stream, request[0], request[1], headers, authorized, token, trace);
            return null;
        }
        if (!deviceOnly && accessToken is null && request[1].StartsWith("/workshop/v1/", StringComparison.Ordinal)
            && !request[1].StartsWith("/workshop/v1/events/", StringComparison.Ordinal))
        {
            timeout.CancelAfter(TimeSpan.FromSeconds(60));
            await ServeFileAsync(stream, request[0], request[1], headers, token, trace);
            return null;
        }
        if (request[0] != "GET") throw trace.Reject("unsupported_http_method");
        if (accessToken is not null && (!headers.TryGetValue("X-Hako-Command", out var supplied)
            || !CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(accessToken), Encoding.UTF8.GetBytes(supplied))))
            throw trace.Reject("command_credential_invalid");
        if (request[1] == "/health")
        {
            // Liveness of this LAN listener; no cloud, task or device information is exposed.
            const string body = "{\"status\":\"ok\"}";
            var health = Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " + body.Length +
                "\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n" + body);
            await stream.WriteAsync(health, token);
            trace.Status = 200; trace.Write("http_completed");
            return null;
        }
        if (!headers.TryGetValue("Upgrade", out var upgrade) || !upgrade.Equals("websocket", StringComparison.OrdinalIgnoreCase))
            throw trace.Reject("websocket_upgrade_missing");
        if (!headers.TryGetValue("Connection", out var connection) || !connection.Split(',').Any(value => value.Trim().Equals("Upgrade", StringComparison.OrdinalIgnoreCase)))
            throw trace.Reject("connection_upgrade_missing");
        if (!headers.TryGetValue("Sec-WebSocket-Version", out var version) || version != "13")
            throw trace.Reject("websocket_version_invalid");
        if (!headers.TryGetValue("Sec-WebSocket-Key", out var key)) throw trace.Reject("websocket_key_missing");
        try { if (Convert.FromBase64String(key).Length != 16) throw trace.Reject("websocket_key_invalid"); }
        catch (FormatException) { throw trace.Reject("websocket_key_invalid"); }
        if (deviceOnly && accessToken == null && lan?.Pairing is { } devicePairing &&
            request[1].StartsWith(DevicePairing.TerminalPrefix, StringComparison.Ordinal))
            authorizeTerminal(devicePairing.TakeTerminal(request[1], headers.GetValueOrDefault("Authorization")));
        else if (deviceOnly
                ? !(lan?.OpenStream is not null && request[1].StartsWith("/agent/v1/streams/", StringComparison.Ordinal))
                : request[1] != "/workshop/v1" && !request[1].StartsWith("/workshop/v1/events/", StringComparison.Ordinal))
            throw trace.Reject("websocket_endpoint_invalid");
        var accept = Convert.ToBase64String(SHA1.HashData(Encoding.ASCII.GetBytes(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));
        var response = Encoding.ASCII.GetBytes("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept + "\r\n\r\n");
        await stream.WriteAsync(response, token);
        trace.Status = 101; trace.Write("upgraded");
        return request[1];
    }

    public async ValueTask DisposeAsync()
    {
        stopping.Cancel();
        await accepting;
        Task[] pending; lock (gate) pending = clients.ToArray();
        try { await Task.WhenAll(pending); } catch { }
        stopping.Dispose(); capacity.Dispose();
    }
}
