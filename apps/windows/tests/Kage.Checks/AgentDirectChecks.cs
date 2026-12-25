using System;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Kage.Core;
using Kage.Platform;

internal static class AgentDirectChecks
{
    private static void Check(bool value, string message) { if (!value) throw new Exception(message); }
    private static async Task<JsonElement> Receive(WebSocket socket)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(3));
        using var bytes = new MemoryStream();
        var buffer = new byte[8192];
        while (true)
        {
            var frame = await socket.ReceiveAsync(buffer, timeout.Token);
            if (frame.MessageType != WebSocketMessageType.Text) throw new Exception("Expected a JSON frame");
            bytes.Write(buffer, 0, frame.Count);
            if (frame.EndOfMessage) return JsonDocument.Parse(bytes.ToArray()).RootElement.Clone();
        }
    }
    private static async Task Send(WebSocket socket, object value)
    {
        var bytes = JsonSerializer.SerializeToUtf8Bytes(value, WorkshopProtocol.Json);
        await socket.SendAsync(bytes, WebSocketMessageType.Text, true, CancellationToken.None);
    }
    private static async Task<ClientWebSocket> Open(int port, string path)
    {
        var socket = new ClientWebSocket();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(3));
        try { await socket.ConnectAsync(new Uri($"ws://127.0.0.1:{port}{path}"), timeout.Token); }
        catch { socket.Dispose(); throw; }
        Check((await Receive(socket)).GetProperty("kind").GetString() == "welcome", "Direct handshake did not become ready");
        return socket;
    }
    private static async Task CheckHealth(HttpClient http, string address, string? credential = null)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, address + "/health");
        if (credential is not null) request.Headers.Add("X-Hako-Command", credential);
        using var response = await http.SendAsync(request);
        Check(response.StatusCode == HttpStatusCode.OK && response.Content.Headers.ContentType?.MediaType == "application/json"
            && response.Headers.CacheControl?.NoStore == true, "Health endpoint did not return non-cacheable JSON with HTTP 200");
        Check(await response.Content.ReadAsStringAsync() == "{\"status\":\"ok\"}", "Health endpoint exposed unexpected data");
    }
    private static async Task CheckListenerRecovery(WorkshopDispatcher dispatcher, string directory, HttpClient http)
    {
        var logs = Path.Combine(directory, "recovery");
        var attempts = 0;
        TcpListener? original = null;
        var rebound = new TaskCompletionSource<TcpListener>(TaskCreationOptions.RunContinuationsAsynchronously);
        ValueTask<TcpClient> Accept(TcpListener listener, CancellationToken token)
        {
            original ??= listener;
            if (++attempts <= 3)
                return ValueTask.FromException<TcpClient>(new SocketException((int)SocketError.ConnectionReset));
            rebound.TrySetResult(listener);
            return listener.AcceptTcpClientAsync(token);
        }
        await using (var server = new WorkshopLocalServer(dispatcher, 0, () => "PC", directory, isolatedFixture: true,
            bindAddress: IPAddress.IPv6Any, profileDirectory: logs, acceptClient: Accept))
        {
            var port = server.Port;
            Check(!server.IsListening, "Failed accept was reported as listening");
            var replacement = await rebound.Task.WaitAsync(TimeSpan.FromSeconds(5));
            Check(replacement != original && ((IPEndPoint)replacement.LocalEndpoint).Port == port,
                "Persistent accept failures did not rebind the original port");
            await CheckHealth(http, $"http://127.0.0.1:{port}");
            await CheckHealth(http, $"http://[::1]:{port}");
            Check(server.IsListening, "Recovered listener was reported as offline");
            using var socket = await Open(port, "/workshop/v1");
            await Send(socket, new { id = "list", kind = "call", method = "computers.list", @params = new { } });
            Check((await Receive(socket)).TryGetProperty("result", out _), "Workshop call failed after rebind");
        }
        var text = File.ReadAllText(Path.Combine(logs, "logs", "workshop-local-connection.jsonl"));
        Check(text.Contains("listener_failed") && text.Contains("ConnectionReset") && text.Contains("listener_recovered"),
            "Listener diagnostics omitted failure type or recovery");

        // Lose a peer before its address is read, then fail one accept while
        // another client is connected. Neither case should replace the listener.
        var calls = 0;
        TcpListener? initial = null;
        var retried = new TaskCompletionSource<TcpListener>(TaskCreationOptions.RunContinuationsAsynchronously);
        ValueTask<TcpClient> Reset(TcpListener listener, CancellationToken token)
        {
            initial ??= listener;
            switch (++calls)
            {
                case 1:
                    var broken = new TcpClient();
                    broken.Client.Dispose();
                    return ValueTask.FromResult(broken);
                case 3: throw new SocketException((int)SocketError.ConnectionAborted);
                case 4: retried.TrySetResult(listener); break;
            }
            return listener.AcceptTcpClientAsync(token);
        }
        await using (var server = new WorkshopLocalServer(dispatcher, 0, () => "PC", directory, isolatedFixture: true,
            bindAddress: IPAddress.Loopback, profileDirectory: logs, acceptClient: Reset))
        {
            using var live = await Open(server.Port, "/workshop/v1");
            Check(await retried.Task.WaitAsync(TimeSpan.FromSeconds(3)) == initial, "Transient error replaced the listener");
            await CheckHealth(http, $"http://127.0.0.1:{server.Port}");
            await Send(live, new { id = "live", kind = "call", method = "computers.list", @params = new { } });
            Check((await Receive(live)).TryGetProperty("result", out _), "Accept error interrupted a live WebSocket");
        }
        Check(File.ReadAllText(Path.Combine(logs, "logs", "workshop-local-connection.jsonl")).Contains("client_failed"),
            "Peer lost before handshake did not produce a diagnostic");

        var accepts = 0;
        var stopped = new WorkshopLocalServer(dispatcher, 0, () => "PC", directory, isolatedFixture: true,
            bindAddress: IPAddress.Loopback, acceptClient: (_, _) => {
                Interlocked.Increment(ref accepts);
                throw new InvalidOperationException("Listener stopped");
            });
        await stopped.DisposeAsync().AsTask().WaitAsync(TimeSpan.FromSeconds(2));
        var before = accepts;
        await Task.Delay(200);
        Check(!stopped.IsListening && accepts == before, "Shutdown restarted a listener during retry");
    }

    private static async Task CheckRejected(HttpClient http, HttpRequestMessage request)
    {
        using (request)
        {
            try { using var response = await http.SendAsync(request); throw new Exception("Invalid HTTP request was accepted"); }
            catch (HttpRequestException) { }
        }
    }
    private static async Task CheckHandshakeLogs(int port, string directory)
    {
        const string secret = "direct-log-sensitive-value";
        var cases = new (string Reason, string Request)[] {
            ("origin_not_allowed", $"GET /health HTTP/1.1\r\nHost: localhost\r\nOrigin: https://example.org\r\nAuthorization: Bearer {secret}\r\nX-App-Token: {secret}\r\nCookie: session={secret}\r\nX-Api-Key: {secret}\r\nX-Hako-Command: {secret}\r\n\r\n"),
            ("duplicate_header", $"GET /health HTTP/1.1\r\nHost: localhost\r\nX-Custom-Diagnostic: {secret}\r\nX-Custom-Diagnostic: {secret}\r\n\r\n"),
            ("duplicate_header", $"GET /health HTTP/1.1\r\nHost: localhost\r\nX-Forwarded-For: {secret}\r\nx-forwarded-for: {secret}\r\n\r\n"),
            ("duplicate_header", "GET /health HTTP/1.1\r\nHost: localhost\r\nhost: localhost\r\n\r\n"),
            ("duplicate_header", "GET /health HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\ncontent-length: 0\r\n\r\n"),
            ("duplicate_header", $"GET /health HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer {secret}\r\nauthorization: Bearer {secret}\r\n\r\n"),
            ("duplicate_header", $"GET /health HTTP/1.1\r\nHost: localhost\r\nX-Hako-Command: {secret}\r\nx-hako-command: {secret}\r\n\r\n"),
            ("duplicate_header", $"GET /workshop/v1 HTTP/1.1\r\nHost: localhost\r\nSec-WebSocket-Key: {secret}\r\nsec-websocket-key: {secret}\r\n\r\n"),
            ("unsupported_http_version", $"GET /health {secret}\r\nHost: localhost\r\n\r\n"),
            ("unsupported_http_method", $"{secret} /health HTTP/1.1\r\nHost: localhost\r\n\r\n"),
            ("host_missing", "GET /health HTTP/1.1\r\nAccept: */*\r\n\r\n"),
            ("malformed_header", $"GET /health HTTP/1.1\r\nHost: localhost\r\n{secret}\r\n\r\n"),
            ("websocket_upgrade_missing", $"GET /{secret}?token={secret} HTTP/1.1\r\nHost: localhost\r\n\r\n"),
            ("connection_upgrade_missing", "GET /workshop/v1 HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\n\r\n"),
            ("websocket_version_invalid", "GET /workshop/v1 HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 12\r\n\r\n"),
            ("websocket_key_invalid", $"GET /workshop/v1 HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: {secret}\r\n\r\n")
        };
        foreach (var test in cases)
        {
            using var client = new TcpClient();
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(3));
            await client.ConnectAsync(IPAddress.Loopback, port, timeout.Token);
            var stream = client.GetStream();
            await stream.WriteAsync(Encoding.ASCII.GetBytes(test.Request), timeout.Token);
            try { Check(await stream.ReadAsync(new byte[1], timeout.Token) == 0, "Rejected handshake returned application data"); }
            catch (IOException) { }
        }
        var path = Path.Combine(directory, "logs", "workshop-local-connection.jsonl");
        // The connection's final log write can follow the socket close.
        string text = "";
        for (var attempt = 0; attempt < 100; attempt++)
        {
            text = File.ReadAllText(path);
            if (text.Contains("\"reason\":\"websocket_key_invalid\"")) break;
            await Task.Delay(10);
        }
        Check(!text.Contains(secret), "Local connection logs leaked a credential, arbitrary header name, URL, method or version");
        var reasons = new System.Collections.Generic.HashSet<string>();
        var duplicateHeaders = new System.Collections.Generic.HashSet<string>();
        foreach (var line in text.Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            using var document = JsonDocument.Parse(line);
            var row = document.RootElement;
            if (row.GetProperty("event").GetString() != "rejected") continue;
            if (row.GetProperty("reason").GetString() is not { } reason) continue;
            reasons.Add(reason);
            Check(row.GetProperty("peerAddress").GetString() == "127.0.0.1" && row.GetProperty("localPort").GetInt32() == port
                && row.GetProperty("connectionId").GetString()?.Length == 32 && row.GetProperty("stage").GetString() == "http",
                "Handshake rejection lost connection identity, peer or failure stage");
            if (reason == "duplicate_header")
            {
                var header = row.GetProperty("header").GetString()!;
                Check(header is "x-custom-diagnostic" or "x-forwarded-for" or "host" or "content-length"
                    or "authorization" or "x-hako-command" or "sec-websocket-key", "Duplicate header name was not retained");
                duplicateHeaders.Add(header);
                var entries = row.GetProperty("requestHeaders");
                var count = 0;
                foreach (var entry in entries.EnumerateArray())
                    if (entry.GetProperty("Name").GetString() == header) count++;
                Check(count == 2, "Duplicate header snapshot was collapsed");
            }
            if (reason == "origin_not_allowed")
            {
                var credentials = 0;
                foreach (var entry in row.GetProperty("requestHeaders").EnumerateArray())
                {
                    var name = entry.GetProperty("Name").GetString();
                    if (name is "authorization" or "x-app-token" or "cookie" or "x-api-key" or "x-hako-command")
                    {
                        credentials++;
                        Check(entry.GetProperty("Value").GetString() == "[REDACTED]", "Credential header value was logged");
                    }
                }
                Check(credentials == 5, "Header snapshot lost credential field names");
            }
        }
        foreach (var test in cases) Check(reasons.Contains(test.Reason), "Missing handshake rejection reason: " + test.Reason);
        Check(duplicateHeaders.SetEquals(["x-custom-diagnostic", "x-forwarded-for", "host", "content-length",
            "authorization", "x-hako-command", "sec-websocket-key"]), "Duplicate singleton/credential headers were accepted or lost their diagnostic identity");
    }
    private static async Task CheckRepeatedVia(int port, string directory)
    {
        const string headers = "Host: localhost\r\nVia: 1.1 Caddy\r\nvia: 1.1 Caddy\r\n";
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        using (var client = new TcpClient())
        {
            await client.ConnectAsync(IPAddress.Loopback, port, timeout.Token);
            var stream = client.GetStream();
            await stream.WriteAsync(Encoding.ASCII.GetBytes("GET /health HTTP/1.1\r\n" + headers + "\r\n"), timeout.Token);
            using var response = new MemoryStream();
            await stream.CopyToAsync(response, timeout.Token);
            var text = Encoding.ASCII.GetString(response.ToArray());
            Check(text.StartsWith("HTTP/1.1 200 OK\r\n", StringComparison.Ordinal) && text.EndsWith("{\"status\":\"ok\"}", StringComparison.Ordinal),
                "Proxy chain with repeated Via headers broke HTTP health");
        }
        using (var client = new TcpClient())
        {
            await client.ConnectAsync(IPAddress.Loopback, port, timeout.Token);
            var stream = client.GetStream();
            await stream.WriteAsync(Encoding.ASCII.GetBytes("GET /workshop/v1 HTTP/1.1\r\n" + headers
                + "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"), timeout.Token);
            using var response = new MemoryStream();
            var one = new byte[1];
            while (response.Length < 8192)
            {
                Check(await stream.ReadAsync(one, timeout.Token) == 1, "Proxy-chain WebSocket handshake closed without upgrading");
                response.WriteByte(one[0]);
                var bytes = response.GetBuffer(); var length = (int)response.Length;
                if (length >= 4 && bytes[length - 4] == 13 && bytes[length - 3] == 10 && bytes[length - 2] == 13 && bytes[length - 1] == 10) break;
            }
            Check(Encoding.ASCII.GetString(response.ToArray()).StartsWith("HTTP/1.1 101 Switching Protocols\r\n", StringComparison.Ordinal),
                "Repeated Via headers broke WebSocket upgrade");
            using var socket = WebSocket.CreateFromStream(stream, false, null, TimeSpan.FromSeconds(15));
            Check((await Receive(socket)).GetProperty("kind").GetString() == "welcome", "Proxy-chain socket did not receive welcome");
            await Send(socket, new { kind = "call", id = "proxy-chain", method = "computers.list", @params = new { } });
            var result = await Receive(socket);
            Check(result.GetProperty("id").GetString() == "proxy-chain" && result.GetProperty("kind").GetString() == "result",
                "Proxy-chain WebSocket did not exchange requests and results");
        }
        var log = File.ReadAllText(Path.Combine(directory, "logs", "workshop-local-connection.jsonl"));
        var snapshots = 0;
        foreach (var line in log.Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            using var document = JsonDocument.Parse(line);
            var row = document.RootElement;
            if (row.GetProperty("event").GetString() is not ("http_completed" or "upgraded")) continue;
            var viaCount = 0;
            foreach (var header in row.GetProperty("requestHeaders").EnumerateArray())
                if (header.GetProperty("Name").GetString() == "via") viaCount++;
            if (viaCount == 2) snapshots++;
        }
        Check(snapshots == 2, "Successful proxy-chain logs lost repeated Via entries");
    }
    public static async Task RunAsync()
    {
        Check(WorkshopRegistration.ParseBindAddress(null).Equals(IPAddress.IPv6Any)
            && WorkshopRegistration.ParseBindAddress(" 127.0.0.1 ").Equals(IPAddress.Loopback)
            && WorkshopRegistration.ParseBindAddress("192.168.0.10").Equals(IPAddress.Parse("192.168.0.10")), "Direct bind addresses were not parsed correctly");
        try { WorkshopRegistration.ParseBindAddress("invalid-host"); throw new Exception("Invalid bind address was accepted"); }
        catch (ArgumentException) { }
        Check(WorkshopRegistration.IsRemoteNdis("Remote NDIS based Internet Sharing Device")
            && WorkshopRegistration.IsRemoteNdis("remote ndis compatible device")
            && WorkshopRegistration.IsRemoteNdis("USB RNDIS Adapter"), "Remote NDIS sharing adapters must be excluded from Workshop discovery");
        Check(!WorkshopRegistration.IsRemoteNdis("Intel(R) Ethernet Controller I226-V #2")
            && !WorkshopRegistration.IsRemoteNdis("Intel(R) Wi-Fi 6 AX201")
            && !WorkshopRegistration.IsRemoteNdis("NDIS Ethernet Adapter"), "Workshop filtering must retain ordinary Ethernet and Wi-Fi adapters");
        var directory = Path.Combine(Path.GetTempPath(), "hako-direct-" + Guid.NewGuid().ToString("N"));
        var storage = Path.Combine(directory, "code-workshop");
        Directory.CreateDirectory(storage);
        var id = Guid.NewGuid().ToString();
        File.WriteAllBytes(Path.Combine(storage, id + ".json"), JsonSerializer.SerializeToUtf8Bytes(new WorkshopJob {
            Id = id, State = "completed", ApplicationId = "fixture", Cwd = directory, ThreadId = Guid.NewGuid().ToString(), TurnId = "done"
        }, WorkshopProtocol.Json));
        File.WriteAllText(Path.Combine(storage, id + ".jsonl"), JsonSerializer.Serialize(new WorkshopEvent("delta", "answer", "Live text", "assistant"), WorkshopProtocol.Json) + "\n", new UTF8Encoding(false));
        try
        {
            await using var dispatcher = new WorkshopDispatcher(directory);
            await WorkshopPairingChecks.RunAsync(dispatcher, directory, id);
            await using var server = new WorkshopLocalServer(dispatcher, 0, () => "PC", directory, isolatedFixture: true, bindAddress: IPAddress.IPv6Any, profileDirectory: directory);
            using var http = new HttpClient(new HttpClientHandler { UseProxy = false, AllowAutoRedirect = false }) { Timeout = TimeSpan.FromSeconds(3) };
            await CheckListenerRecovery(dispatcher, directory, http);
            await using var deviceDispatcher = new AgentDispatcher(new SystemMetrics());
            var endpoint = new AgentLanEndpoint(deviceDispatcher);
            await using (var devices = new WorkshopLocalServer(dispatcher, 0, () => "PC", directory, lan: endpoint, deviceOnly: true, bindAddress: IPAddress.IPv6Any))
            {
                try { using var denied = await Open(devices.Port, "/workshop/v1"); throw new Exception("Device port accepted a Workshop socket"); }
                catch (WebSocketException) { }
                using (var rejected = await http.PostAsync($"http://127.0.0.1:{server.Port}/agent/v1/query", new StringContent("{}")))
                    Check(rejected.StatusCode == HttpStatusCode.NotFound, "Workshop port exposed the device query endpoint");
                await CheckHealth(http, $"http://127.0.0.1:{devices.Port}");
            }
            try { new AgentSettings(DirectPort: 8005, DevicePort: 8005).ValidateDirectPort(); throw new Exception("Shared device/workshop port accepted"); }
            catch (ArgumentException) { }
            await using (var ipv4 = new WorkshopLocalServer(dispatcher, 0, () => "PC", directory, isolatedFixture: true, bindAddress: IPAddress.Loopback))
            {
                await CheckHealth(http, $"http://127.0.0.1:{ipv4.Port}");
                try { using var response = await http.GetAsync($"http://[::1]:{ipv4.Port}/health"); throw new Exception("IPv4-only listener accepted IPv6"); }
                catch (HttpRequestException) { }
            }
            var origin = $"http://127.0.0.1:{server.Port}";
            await CheckHandshakeLogs(server.Port, directory);
            await CheckRepeatedVia(server.Port, directory);
            await CheckHealth(http, origin);
            await CheckHealth(http, $"http://[::1]:{server.Port}");
            await CheckRejected(http, new HttpRequestMessage(HttpMethod.Get, origin + "/"));
            await CheckRejected(http, new HttpRequestMessage(HttpMethod.Post, origin + "/health"));
            var browserHealth = new HttpRequestMessage(HttpMethod.Get, origin + "/health");
            browserHealth.Headers.Add("Origin", "https://example.org");
            await CheckRejected(http, browserHealth);
            var registry = Path.Combine(directory, "server.json");
            await File.WriteAllTextAsync(registry, JsonSerializer.Serialize(new { version = 1, services = new[] {
                new { name = "direct-health", port = server.Port, healthPath = "/health" }
            } }));
            using (var monitor = new RegisteredServices(registry, _ => Task.FromResult(new ListenerSnapshot(DateTimeOffset.UtcNow.ToString("O"),
                [new("TCP", server.Port, [new(Environment.ProcessId, "fixture", null, null, ["0.0.0.0", "::"])])], [])), startupDirectory: Path.Combine(directory, "startups")))
            {
                var status = (await monitor.ReadAsync(default)).Services[0];
                Check(status.Status == "responding" && status.Http?.StatusCode == 200 && status.Http.Url == origin + "/health",
                    "Registered service monitoring did not reach the real LAN health endpoint");
            }
            using var socket = await Open(server.Port, "/workshop/v1");
            await Send(socket, new { id = "list", kind = "call", method = "computers.list", @params = new { } });
            var list = await Receive(socket);
            Check(list.GetProperty("result").GetProperty("computers")[0].GetProperty("id").GetString() == "PC", "LAN discovery required cloud authentication");
            var lanRegistration = list.GetProperty("result").GetProperty("computers")[0].GetProperty("lan");
            Check(lanRegistration.GetProperty("port").GetInt32() == server.Port && lanRegistration.GetProperty("addresses").ValueKind == JsonValueKind.Array,
                "Workshop discovery did not expose the actual listening port and LAN addresses");
            Check(WorkshopRegistration.Snapshot(0).Addresses.Length == 0 && WorkshopRegistration.Snapshot(0).Port == 0,
                "Disabled Workshop LAN must not advertise an address");
            await Send(socket, new { id = "operation", kind = "call", computerId = "PC", method = "operation.read", @params = new { operationId = id } });
            var reply = await Receive(socket);
            var page = reply.GetProperty("result");
            var cursor = page.GetProperty("cursor").GetInt64();
            Check(page.GetProperty("events")[0].GetProperty("text").GetString() == "Live text", "Direct query lost response data");
            await Send(socket, new { id = "shared-watch", kind = "watch", computerId = "PC", operationId = id, cursor = 0 });
            var multiplexed = await Receive(socket);
            Check(multiplexed.GetProperty("kind").GetString() == "event" && multiplexed.GetProperty("id").GetString() == "shared-watch" &&
                multiplexed.GetProperty("result").GetProperty("cursor").GetInt64() == cursor, "LAN shared subscription lost its identity or cursor");
            await Send(socket, new { id = "shared-watch", kind = "unwatch" });
            Check((await Receive(socket)).GetProperty("kind").GetString() == "unwatched", "LAN unsubscribe not acknowledged");
            await Send(socket, new { id = "shared-resume", kind = "watch", computerId = "PC", operationId = id, cursor });
            Check((await Receive(socket)).GetProperty("result").GetProperty("events").GetArrayLength() == 0,
                "LAN subscription on reused socket duplicated consumed events");
            await Send(socket, new { id = "shared-resume", kind = "unwatch" });
            _ = await Receive(socket);
            await WorkshopHttpChecks.CheckUploadsAsync(http, origin, Path.Combine(storage, "images"));
            await Send(socket, new { id = "removed-image-method", kind = "call", method = "image.upload.begin", @params = new { } });
            Check((await Receive(socket)).GetProperty("error").GetProperty("code").GetString() == "unsupported_method", "Removed WebSocket upload was still accepted");
            using var pushed = await Open(server.Port, $"/workshop/v1/events/{id}/0");
            var update = await Receive(pushed);
            Check(update.GetProperty("kind").GetString() == "event" && update.GetProperty("result").GetProperty("cursor").GetInt64() == cursor,
                "Direct subscription did not push missed events");
            using var resumed = await Open(server.Port, $"/workshop/v1/events/{id}/{cursor}");
            Check((await Receive(resumed)).GetProperty("result").GetProperty("events").GetArrayLength() == 0,
                "Direct reconnect duplicated a consumed delta");
            await Send(socket, new { id = "wrong-agent", kind = "call", computerId = "OtherPC", method = "operation.read", @params = new { operationId = id } });
            Check((await Receive(socket)).GetProperty("error").GetProperty("code").GetString() == "computer_changed", "Wrong host was allowed to execute a cached request");
            await Send(socket, new { id = "other-app", kind = "call", computerId = "PC", method = "action.git.commit", @params = new { } });
            Check((await Receive(socket)).GetProperty("error").GetProperty("code").GetString() == "unsupported_method", "LAN endpoint exposed sibling actions");
            using var browser = new ClientWebSocket();
            browser.Options.SetRequestHeader("Origin", "https://example.org");
            try { await browser.ConnectAsync(new Uri($"ws://127.0.0.1:{server.Port}/workshop/v1"), CancellationToken.None); throw new Exception("Browser origin accepted"); }
            catch (WebSocketException) { }
            Check(!WorkshopLocalServer.IsLANPeer(IPAddress.Parse("8.8.8.8")) && !WorkshopLocalServer.IsLANPeer(IPAddress.Parse("2001:4860:4860::8888")), "Non-LAN peers allowed");
            await using var protectedServer = new WorkshopLocalServer(dispatcher, 0, () => "PC", directory, "fixture-credential", bindAddress: IPAddress.IPv6Any);
            var protectedOrigin = $"http://127.0.0.1:{protectedServer.Port}";
            await CheckRejected(http, new HttpRequestMessage(HttpMethod.Get, protectedOrigin + "/health"));
            var incorrect = new HttpRequestMessage(HttpMethod.Get, protectedOrigin + "/health");
            incorrect.Headers.Add("X-Hako-Command", "incorrect");
            await CheckRejected(http, incorrect);
            await CheckHealth(http, protectedOrigin, "fixture-credential");
            using var protectedSocket = new ClientWebSocket();
            protectedSocket.Options.SetRequestHeader("X-Hako-Command", "fixture-credential");
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(3));
            await protectedSocket.ConnectAsync(new Uri($"ws://127.0.0.1:{protectedServer.Port}/workshop/v1"), timeout.Token);
            Check((await Receive(protectedSocket)).GetProperty("kind").GetString() == "welcome", "Credentialed WebSocket upgrade failed after health routing");
            var localLog = File.ReadAllText(Path.Combine(directory, "logs", "workshop-local-connection.jsonl"));
            Check(localLog.Contains("\"event\":\"http_completed\"") && localLog.Contains("\"httpStatus\":200")
                && localLog.Contains("\"event\":\"upgraded\"") && localLog.Contains("\"httpStatus\":101")
                && localLog.Contains("\"event\":\"ready\""), "Successful HTTP and WebSocket handshakes were not logged");
        }
        finally { Directory.Delete(directory, true); }
        foreach (var value in new[] { "-1", "65536", "abc" })
        {
            try { CliParser.Parse(["config", "set", "--direct-port", value]); throw new Exception("Invalid port accepted"); }
            catch (CliUsageException) { }
        }
        Check(CliParser.Parse(["config", "set", "--direct-port", "8005"]).Request!.Options["direct-port"] == "8005", "Missing direct CLI configuration");
        Console.WriteLine("PASS: IPv4/IPv6 HTTP health, real registered service probe, credential protection, LAN discovery/queries/push, cursor resume, host binding, native-client restriction and port validation");
    }
}
