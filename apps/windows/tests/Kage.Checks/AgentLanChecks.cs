using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Kage.Core;
using Kage.Platform;

internal static class AgentLanChecks
{
    private sealed class PairingClock : TimeProvider
    {
        private long timestamp;
        public override long TimestampFrequency => 1000;
        public override long GetTimestamp() => timestamp;
        internal void Advance(TimeSpan elapsed) => timestamp += (long)elapsed.TotalMilliseconds;
    }
    internal static async Task RunInstalledAsync(string profile)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        var state = await LocalRpc.CallAsync(LocalRpc.MainPipe(profile),
            new("agent", AgentLanEndpoint.Command, 1, JsonSerializer.SerializeToElement(new { })), timeout.Token);
        if (!state.GetProperty("enabled").GetBoolean()) throw new Exception("Installed LAN listener is disabled.");
        var key = Convert.FromBase64String(state.GetProperty("token").GetString()!);
        var port = state.GetProperty("port").GetInt32();
        var address = state.GetProperty("addresses").EnumerateArray().Select(item => item.GetString())
            .FirstOrDefault(value => System.Net.IPAddress.TryParse(value, out var parsed) && AgentLanEndpoint.IsPrivateIPv4(parsed))
            ?? throw new Exception("Installed Kage did not advertise a private IPv4 address.");
        var id = Guid.NewGuid().ToString();
        var plain = JsonSerializer.SerializeToUtf8Bytes(new { id, timestamp = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
            method = "query.all", version = 1, @params = new { } });
        using var http = new HttpClient(new SocketsHttpHandler { UseProxy = false, AllowAutoRedirect = false });
        using var content = new StringContent(JsonSerializer.Serialize(new { version = 1,
            payload = Convert.ToBase64String(AgentLanEndpoint.Seal(key, plain, "request")) }), Encoding.UTF8, "application/json");
        using var response = await http.PostAsync($"http://{address}:{port}/agent/v1/query", content, timeout.Token);
        response.EnsureSuccessStatusCode();
        using var wire = JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync(timeout.Token));
        using var result = JsonDocument.Parse(AgentLanEndpoint.Open(key,
            Convert.FromBase64String(wire.RootElement.GetProperty("payload").GetString()!), "response"));
        var entries = result.RootElement.GetProperty("result").GetProperty("data");
        if (result.RootElement.GetProperty("id").GetString() != id || !entries.TryGetProperty("query.system.metrics", out _)
            || entries.TryGetProperty("query.codex.usage", out _)) throw new Exception("Installed LAN aggregate returned invalid state/history.");
        Console.WriteLine($"Installed Kage LAN encrypted aggregate passed on port {port}; private IPv4 interfaces={state.GetProperty("addresses").GetArrayLength()}; credentials omitted.");
    }
    private sealed class Dispatcher : IAgentDispatcher
    {
        public int Calls;
        public System.Collections.Generic.IReadOnlyList<AgentCapability> Capabilities => [new("query.fixture", 1), new("action.fixture", 1)];
        public Task<object?> InvokeAsync(string method, int version, JsonElement parameters, CancellationToken token)
        { Calls++; return Task.FromResult<object?>(new { value = "局域网数据", method }); }
        public Task RunTelemetryAsync(Func<string, CapabilityData, Task> publish, CancellationToken token) => Task.CompletedTask;
        public ValueTask DisposeAsync() => ValueTask.CompletedTask;
    }
    internal static async Task CheckTerminalFixtureAsync(AgentSshLogin login)
    {
        var directory = Directory.CreateTempSubdirectory("paired-terminal-");
        try
        {
            await using var workshop = new WorkshopDispatcher(directory.FullName);
            using var http = new HttpClient(new SocketsHttpHandler { UseProxy = false, AllowAutoRedirect = false });
            await CheckPairingAsync(directory.FullName, workshop, http, login);
        }
        finally { directory.Delete(true); }
    }

    private static async Task CheckPairingAsync(string directory, WorkshopDispatcher workshop, HttpClient http, AgentSshLogin? login = null, bool powerShell = false)
    {
        var dispatcher = new Dispatcher();
        var clock = new PairingClock();
        var pairing = new DevicePairing(directory, dispatcher, clock);
        var lan = new AgentLanEndpoint(dispatcher) { Pairing = pairing };
        await using var listener = new WorkshopLocalServer(workshop, 0, () => null, directory, lan: lan,
            deviceOnly: true, bindAddress: System.Net.IPAddress.IPv6Any);
        var url = $"http://{System.Net.IPAddress.Loopback}:{listener.Port}{DevicePairing.PathName}";
        byte[] Code()
        {
            var code = pairing.Begin();
            var raw = code.Replace("-", "");
            if (code.Length != 9 || code[4] != '-' || raw.Length != 8 ||
                !raw.All(c => char.IsAsciiLetterUpper(c) || char.IsAsciiDigit(c)) ||
                !raw.Any(char.IsAsciiLetterUpper) || !raw.Any(char.IsAsciiDigit))
                throw new Exception("Device pairing code must use eight uppercase letters/digits in two groups.");
            return SHA512.HashData(Encoding.UTF8.GetBytes(raw));
        }
        var standalone = pairing.DeviceId;
        if (new DevicePairing(directory, dispatcher).DeviceId != standalone) throw new Exception("Offline device ID changed.");
        pairing.Registered("Pc4A8");
        byte[] Request(byte[] grant, string method, Guid session = default, string? target = null) =>
            JsonSerializer.SerializeToUtf8Bytes(new { version = 1, pair = method == "pair", payload = AgentLanEndpoint.Seal(grant[..32],
                JsonSerializer.SerializeToUtf8Bytes(new { id = Guid.NewGuid(), timestamp = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
                    method, version = 1, session, @params = target == null ? (object)new { } : new { deviceId = target } }), method == "pair" ? "pair:request" : "paired:request") });
        string Proof(byte[] grant, byte[] body) => "Bearer " + Convert.ToBase64String(HMACSHA256.HashData(grant[32..], body));
        async Task<JsonElement> Send(byte[] grant, byte[] body, string? header, bool enroll = false, bool reject = false)
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, url) { Content = new ByteArrayContent(body) };
            if (header != null) request.Headers.Add("Authorization", header);
            HttpResponseMessage response;
            try { response = await http.SendAsync(request); }
            catch (HttpRequestException) when (reject) { return default; }
            using (response)
            {
                if (reject && !response.IsSuccessStatusCode) return default;
                if (reject) throw new Exception("Invalid paired request accepted.");
                response.EnsureSuccessStatusCode();
                using var envelope = JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync());
                var bytes = AgentLanEndpoint.Open(grant[..32], envelope.RootElement.GetProperty("payload").GetBytesFromBase64(),
                    enroll ? "pair:response" : "paired:response");
                using var reply = JsonDocument.Parse(bytes);
                return reply.RootElement.GetProperty("result").Clone();
            }
        }
        var code = Code();
        var body = Request(code, "pair");
        pairing.Cancel();
        await Send(code, body, Proof(code, body), reject: true);
        code = Code();
        body = Request(code, "pair");
        clock.Advance(TimeSpan.FromMinutes(3));
        await Send(code, body, Proof(code, body), reject: true);
        code = Code();
        body = Request(code, "pair");
        _ = Code();
        await Send(code, body, Proof(code, body), reject: true);
        code = Code();
        body = Request(code, "pair");
        await Send(code, body, null, reject: true);
        var wrongTarget = Request(code, "pair", target: "other");
        await Send(code, wrongTarget, Proof(code, wrongTarget), reject: true);
        body = Request(code, "pair", target: "Pc4A8");
        clock.Advance(TimeSpan.FromMinutes(3) - TimeSpan.FromMilliseconds(1));
        var hello = await Send(code, body, Proof(code, body), enroll: true);
        if (hello.GetProperty("deviceId").GetString() != "Pc4A8") throw new Exception("Device identity not bound.");
        await Send(code, body, Proof(code, body), reject: true);
        var grant = hello.GetProperty("grant").GetBytesFromBase64();
        var session = hello.GetProperty("session").GetGuid();
        var query = Request(grant, "query.fixture", session);
        await Send(grant, query, null, reject: true);
        await Send(grant, query, Proof(code, query), reject: true);
        await Send(grant, query, Proof(grant, body), reject: true);
        await Send(grant, query, Proof(grant, query));
        await Send(grant, query, Proof(grant, query), reject: true);
        var action = Request(grant, "action.fixture", session);
        await Send(grant, action, Proof(grant, action));
        await Send(grant, action, Proof(grant, action), reject: true);
        var wrongKey = (byte[])grant.Clone();
        wrongKey[0] ^= 1;
        var invalid = Request(wrongKey, "action.fixture", session);
        await Send(grant, invalid, Proof(grant, invalid), reject: true);
        var restarted = new DevicePairing(directory, dispatcher);
        if (restarted.DeviceId != "Pc4A8") throw new Exception("Registered device ID changed.");
        var greeting = Request(grant, "hello", target: "Pc4A8");
        await restarted.HandleAsync(greeting, Proof(grant, greeting), CancellationToken.None);
        try { await restarted.HandleAsync(query, Proof(grant, query), CancellationToken.None); throw new Exception("Prior session accepted."); }
        catch (InvalidDataException) { }
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(25));
        var token = timeout.Token;
        var open = Request(grant, DevicePairing.TerminalCommand, session);
        var ticket = await Send(grant, open, Proof(grant, open));
        var id = ticket.GetProperty("id").GetString();
        var streamKey = ticket.GetProperty("key").GetBytesFromBase64();
        var path = DevicePairing.TerminalPrefix + id;
        var endpoint = new Uri($"ws://{System.Net.IPAddress.Loopback}:{listener.Port}{path}");
        var proof = Proof(grant, Encoding.UTF8.GetBytes("GET " + path));
        async Task Reject(string? authorization)
        {
            using var invalidSocket = new ClientWebSocket();
            invalidSocket.Options.Proxy = null;
            if (authorization != null) invalidSocket.Options.SetRequestHeader("Authorization", authorization);
            try { await invalidSocket.ConnectAsync(endpoint, token); throw new Exception("Invalid terminal upgrade accepted"); }
            catch (WebSocketException) { }
        }
        await Reject(null);
        await Reject(Proof(grant, open));
        using var socket = new ClientWebSocket();
        socket.Options.Proxy = null;
        socket.Options.SetRequestHeader("Authorization", proof);
        await socket.ConnectAsync(endpoint, token);
        await Reject(proof);
        var sent = 0;
        var received = 0;
        async Task Write(byte kind, byte[] value)
        {
            var bytes = AgentLanEndpoint.Seal(streamKey, [kind, .. value], $"terminal:{id}:client:{sent++}");
            await socket.SendAsync(bytes.AsMemory(), WebSocketMessageType.Binary, true, token);
        }
        async Task<string> Read(byte kind)
        {
            var data = new byte[65564];
            var count = 0;
            while (true)
            {
                var message = await socket.ReceiveAsync(data.AsMemory(count), token);
                if (message.MessageType != WebSocketMessageType.Binary) throw new Exception("Unencrypted terminal data");
                count += message.Count;
                if (message.EndOfMessage) break;
            }
            var plain = AgentLanEndpoint.Open(streamKey, data[..count], $"terminal:{id}:server:{received++}");
            if (plain[0] != kind) throw new Exception("Unexpected terminal kind");
            return Encoding.UTF8.GetString(plain, 1, plain.Length - 1);
        }
        if (await Read(1) != "terminal_transport_ready") throw new Exception("Terminal handshake failed");
        if (login == null && !powerShell)
        {
            await Write(1, "{}"u8.ToArray());
            if (await Read(1) != "ssh_invalid_login") throw new Exception("Invalid terminal login accepted");
        }
        else
        {
            await Write(1, powerShell ? JsonSerializer.SerializeToUtf8Bytes(new { shell = "powershell", columns = 80, rows = 24 }) :
                JsonSerializer.SerializeToUtf8Bytes(login, AgentConnection.Json));
            if (await Read(1) != (powerShell ? "powershell_ready" : "ssh_ready")) throw new Exception("Paired terminal login failed");
            await Write(1, JsonSerializer.SerializeToUtf8Bytes(new { columns = 95, rows = 30 }));
            await Write(2, powerShell ? "Write-Output ('paired-' + 'session')\r"u8.ToArray() : "paired-session\r"u8.ToArray());
            var output = "";
            while (!output.Contains("paired-session", StringComparison.Ordinal)) output += await Read(2);
        }
        pairing.Revoke();
        if (login != null || powerShell)
        {
            try
            {
                while ((await socket.ReceiveAsync(new byte[4096].AsMemory(), token)).MessageType != WebSocketMessageType.Close) { }
            }
            catch (WebSocketException) { }
            Console.WriteLine("PASS: paired encrypted terminal login, resize, input/output and live revocation");
        }
        await Send(grant, greeting, Proof(grant, greeting), reject: true);
        if (dispatcher.Calls != 2) throw new Exception("Pairing did not isolate requests.");
        Console.WriteLine("Offline pairing, header authentication, restart, replay and revocation checks passed.");
    }

    internal static async Task RunAsync()
    {
        var vector = Convert.FromBase64String("AAECAwQFBgcICQoLC0OYO6aXrWj+bOfn0J0eAvG7p0CVCCsC7CiLRe9PkYVIZxJY51fa");
        var vectorKey = System.Linq.Enumerable.Range(0, 32).Select(value => (byte)value).ToArray();
        if (Encoding.UTF8.GetString(AgentLanEndpoint.Open(vectorKey, vector, "request")) != "LAN cross-platform test")
            throw new Exception("LAN cross-platform vector failed.");
        var dispatcher = new Dispatcher();
        var directory = Path.Combine(Path.GetTempPath(), "hako-lan-" + Guid.NewGuid().ToString("N"));
        var store = new SecretStore(directory);
        var lan = new AgentLanEndpoint(dispatcher, new SecretCommands(store));
        try
        {
            await using var workshop = new WorkshopDispatcher(directory);
            await using var server = new WorkshopLocalServer(workshop, 0, () => "fixture", directory, lan: lan, deviceOnly: true, bindAddress: System.Net.IPAddress.IPv6Any);
            lan.Port = server.Port;
            var key = Convert.FromBase64String(JsonSerializer.SerializeToElement(lan.Snapshot()).GetProperty("token").GetString()!);
            using var http = new HttpClient(new SocketsHttpHandler { UseProxy = false, AllowAutoRedirect = false }) { Timeout = TimeSpan.FromSeconds(4) };
            var id = Guid.NewGuid().ToString();
            byte[] Body(string method, long? timestamp = null, byte[]? secret = null) => JsonSerializer.SerializeToUtf8Bytes(new {
                version = 1, payload = Convert.ToBase64String(AgentLanEndpoint.Seal(secret ?? key,
                    JsonSerializer.SerializeToUtf8Bytes(new { id, timestamp = timestamp ?? DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), method, version = 1, @params = new { } }), "request")) });
            async Task<JsonElement> Send(byte[] body)
            {
                using var content = new ByteArrayContent(body);
                using var response = await http.PostAsync($"http://127.0.0.1:{server.Port}/agent/v1/query", content);
                response.EnsureSuccessStatusCode();
                using var wire = JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync());
                var encrypted = Convert.FromBase64String(wire.RootElement.GetProperty("payload").GetString()!);
                return JsonDocument.Parse(AgentLanEndpoint.Open(key, encrypted, "response")).RootElement.Clone();
            }
            var result = await Send(Body("query.fixture"));
            if (result.GetProperty("id").GetString() != id || result.GetProperty("result").GetProperty("value").GetString() != "局域网数据")
                throw new Exception("LAN encryption or correlation failed.");
            foreach (var method in new[] { "action.sms.send", "admin.services.start", "admin.services.stop" })
                if ((await Send(Body(method))).GetProperty("error").GetProperty("code").GetString() != "query_only")
                    throw new Exception("LAN executed a non-query command.");
            foreach (var method in new[] { SecretCommands.Connection, SecretCommands.Get, SecretCommands.List, SecretCommands.Add })
                if ((await Send(Body(method))).GetProperty("error").GetProperty("code").GetString() != "secret_direct_required")
                    throw new Exception("Ordinary LAN credentials reached the secret channel.");
            if (dispatcher.Calls != 1) throw new Exception("Rejected LAN action reached the dispatcher.");
            foreach (var body in new[] { Body("query.fixture", 1), Body("query.fixture", secret: new byte[32]), Encoding.UTF8.GetBytes("{}") })
            {
                try { await Send(body); throw new Exception("Unauthenticated/expired LAN request accepted."); }
                catch (HttpRequestException) { }
            }
            var sealedBytes = AgentLanEndpoint.Seal(key, "hello"u8.ToArray(), "request");
            try { AgentLanEndpoint.Open(key, sealedBytes, "response"); throw new Exception("Reflected LAN response accepted."); }
            catch (CryptographicException) { }
            sealedBytes[^1] ^= 1;
            try { AgentLanEndpoint.Open(key, sealedBytes, "request"); throw new Exception("Modified ciphertext accepted."); }
            catch (CryptographicException) { }
            Console.WriteLine("LAN query roundtrip, authentication, action boundary, expiry and tamper checks passed.");
            await CheckSecretsAsync(directory, lan, store, http);
            await CheckPairingAsync(directory, workshop, http);
            var powerShellDirectory = Path.Combine(directory, "powershell");
            Directory.CreateDirectory(powerShellDirectory);
            await CheckPairingAsync(powerShellDirectory, workshop, http, powerShell: true);
        }
        finally
        {
            if (Directory.Exists(directory) && Path.GetFileName(directory).StartsWith("hako-lan-", StringComparison.Ordinal)) Directory.Delete(directory, true);
        }
    }

    private static async Task CheckSecretsAsync(string directory, AgentLanEndpoint lan, SecretStore store, HttpClient http)
    {
        var token = CancellationToken.None;
        const string fixture = "secret test fixture\r\n第二行 ";
        const string entry = "fixture.release";
        const string description = "secret-store description";
        var file = Path.Combine(directory, "secrets.dat");
        if ((await store.ListAsync(token)).Length != 0) throw new Exception("A new vault should return an empty list.");
        await ExpectError(() => store.GetAsync(entry, token), "secret_not_found");
        await ExpectError(() => store.UpdateAsync(entry, entry, description, fixture, token), "secret_not_found");
        await ExpectError(() => store.DeleteAsync(entry, token), "secret_not_found");
        if (File.Exists(file)) throw new Exception("A read or edit initialized a new vault.");

        var ticket = JsonSerializer.SerializeToElement(lan.IssueSecretTicket());
        var id = Guid.NewGuid().ToString();
        var key = Convert.FromBase64String(ticket.GetProperty("token").GetString()!);
        var request = JsonSerializer.SerializeToUtf8Bytes(new { id, timestamp = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
            method = SecretCommands.Add, version = 1, @params = new { key = entry, description, value = fixture } });
        byte[] Wire(byte[] encrypted) => JsonSerializer.SerializeToUtf8Bytes(new { version = 1, ticketId = ticket.GetProperty("id"),
            payload = Convert.ToBase64String(encrypted) });
        var cipher = AgentLanEndpoint.Seal(key, request, "secrets:request");
        var tampered = (byte[])cipher.Clone();
        tampered[^1] ^= 1;
        async Task<HttpResponseMessage> Send(byte[] encrypted)
        {
            using var body = new ByteArrayContent(Wire(encrypted));
            return await http.PostAsync($"http://127.0.0.1:{lan.Port}{AgentLanEndpoint.SecretPath}", body);
        }
        async Task ExpectRejected(byte[] encrypted)
        {
            try
            {
                using var rejected = await Send(encrypted);
                if (rejected.IsSuccessStatusCode) throw new Exception("Invalid secret request accepted.");
            }
            catch (HttpRequestException) { }
        }
        await ExpectRejected(tampered);
        if (File.Exists(file)) throw new Exception("A rejected registration initialized the vault.");
        using (var good = await Send(cipher))
        {
            good.EnsureSuccessStatusCode();
            using var wire = JsonDocument.Parse(await good.Content.ReadAsByteArrayAsync());
            using var response = JsonDocument.Parse(AgentLanEndpoint.Open(key,
                Convert.FromBase64String(wire.RootElement.GetProperty("payload").GetString()!), "secrets:response"));
            if (response.RootElement.GetProperty("id").GetString() != id ||
                response.RootElement.GetProperty("result").GetProperty("description").GetString() != description ||
                response.RootElement.GetProperty("result").TryGetProperty("value", out _))
                throw new Exception("The first on-device registration failed or disclosed the value.");
        }
        await ExpectRejected(cipher);
        await CheckRelayedSecretsAsync(Path.Combine(directory, "relay"));

        await ExpectError(() => store.AddAsync(entry, description, fixture, token), "secret_exists");
        await ExpectError(() => new SecretCommands(store).InvokeAsync("action.secrets.configure", 1,
            JsonSerializer.SerializeToElement(new { }), token), "unsupported_method");
        var restartedStore = new SecretStore(directory);
        if ((await restartedStore.GetAsync(entry, token)).Value != fixture) throw new Exception("The saved value did not survive a new store instance.");
        var before = await File.ReadAllTextAsync(file, token);
        if (before.Contains(entry) || before.Contains(description) || before.Contains("secret test fixture"))
            throw new Exception("The vault exposed plaintext.");
        await restartedStore.UpdateAsync(entry, entry, "updated", null, token);
        var after = await File.ReadAllTextAsync(file, token);
        using var beforeEnvelope = JsonDocument.Parse(before);
        using var afterEnvelope = JsonDocument.Parse(after);
        foreach (var property in new[] { "nonce", "ciphertext" })
            if (beforeEnvelope.RootElement.GetProperty(property).GetString() == afterEnvelope.RootElement.GetProperty(property).GetString())
                throw new Exception("Editing did not refresh the encrypted envelope.");
        var beforeKey = DataProtection.Unprotect(beforeEnvelope.RootElement.GetProperty("protectedKey").GetBytesFromBase64());
        var afterKey = DataProtection.Unprotect(afterEnvelope.RootElement.GetProperty("protectedKey").GetBytesFromBase64());
        try
        {
            if (beforeKey.Length != 32 || !CryptographicOperations.FixedTimeEquals(beforeKey, afterKey))
                throw new Exception("Editing replaced the original AES key.");
        }
        finally { CryptographicOperations.ZeroMemory(beforeKey); CryptographicOperations.ZeroMemory(afterKey); }
        if ((await restartedStore.GetAsync(entry, token)).Value != fixture) throw new Exception("Editing lost the original value.");
        var list = CliParser.Parse(["secret", "list"]).Request!;
        var listed = await SecretCli.ExecuteAsync(store, list, token);
        if (listed.Data is not { } listData || listData[0].GetProperty("description").GetString() != "updated" ||
            listData[0].TryGetProperty("value", out _)) throw new Exception("CLI list leaked values or returned stale metadata.");
        var executable = Environment.GetEnvironmentVariable("KAGE_SECRET_CHECK_EXECUTABLE");
        if (!string.IsNullOrWhiteSpace(executable))
            await CheckExecutableAsync(executable, Path.Combine(directory, "cli"), fixture);
        var concurrent = new SecretStore(Path.Combine(directory, "concurrent"));
        await Task.WhenAll(Enumerable.Range(0, 10).Select(i =>
            Task.Run(() => concurrent.AddAsync($"parallel.{i}", "", fixture, token))));
        if ((await concurrent.ListAsync(token)).Length != 10) throw new Exception("Concurrent first registrations lost entries.");
        await store.DeleteAsync(entry, token);
        await ExpectError(() => store.GetAsync(entry, token), "secret_not_found");
        using var latest = JsonDocument.Parse(await File.ReadAllTextAsync(file, token));
        var tag = Convert.FromBase64String(latest.RootElement.GetProperty("tag").GetString()!);
        tag[0] ^= 1;
        await File.WriteAllTextAsync(file, JsonSerializer.Serialize(new
        {
            version = 1, protectedKey = latest.RootElement.GetProperty("protectedKey"), nonce = latest.RootElement.GetProperty("nonce"),
            tag = Convert.ToBase64String(tag), ciphertext = latest.RootElement.GetProperty("ciphertext")
        }), token);
        await ExpectError(() => store.ListAsync(token), "secret_store_error");
        var damaged = await File.ReadAllTextAsync(file, token);
        await ExpectError(() => store.AddAsync(entry, description, fixture, token), "secret_store_error");
        if (damaged != await File.ReadAllTextAsync(file, token)) throw new Exception("Registration replaced an unreadable vault.");
        Console.WriteLine("Secret vault, CLI data flow, encrypted device requests, first registration, concurrent writes and tamper checks passed.");
    }

    private static async Task ExpectError(Func<Task> call, string code)
    {
        try { await call(); }
        catch (AgentActionException error) when (error.Code == code) { return; }
        throw new Exception("Expected error: " + code);
    }

    private static async Task CheckRelayedSecretsAsync(string directory)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        var token = timeout.Token;
        await using var main = new AgentDispatcher(new SystemMetrics(), dataDirectory: directory);
        await using var rpc = new LocalRpcServer(LocalRpc.MainPipe(directory), async (request, publish, cancellation) =>
        {
            if (request.Kind != "agent") throw new Exception("Unexpected local request kind.");
            await publish(await main.InvokeAsync(request.Method!, request.Version, request.Parameters, cancellation));
        });
        await using var guardian = new GuardianDispatcher(directory);
        foreach (var capability in SecretCommands.Capabilities)
            if (guardian.Capabilities.Count(item => item == capability) != 1 || !main.Capabilities.Contains(capability))
                throw new Exception("Secret commands must be advertised once by both processes.");
        async Task<JsonElement> Call(string method, object parameters, int version = 1) =>
            JsonSerializer.SerializeToElement(await guardian.InvokeAsync(method, version,
                JsonSerializer.SerializeToElement(parameters), token), AgentConnection.Json);
        var lan = await Call(AgentLanEndpoint.Command, new { });
        if (lan.GetProperty("enabled").GetBoolean()) throw new Exception("Relay fixture unexpectedly enabled direct access.");
        if ((await Call(SecretCommands.List, new { })).GetArrayLength() != 0)
            throw new Exception("Empty remote list failed without a direct listener.");
        const string key = "relay.fixture";
        const string value = "relay secret fixture";
        var added = await Call(SecretCommands.Add, new { key, description = "fixture", value });
        if (added.TryGetProperty("value", out _)) throw new Exception("Remote add disclosed the value.");
        var listed = await Call(SecretCommands.List, new { });
        if (listed.GetArrayLength() != 1 || listed[0].GetProperty("key").GetString() != key || listed[0].TryGetProperty("value", out _))
            throw new Exception("Remote listing leaked values or lost metadata.");
        if ((await Call(SecretCommands.Get, new { key })).GetProperty("value").GetString() != value)
            throw new Exception("Remote reveal failed.");
        await Call(SecretCommands.Update, new { key, description = "updated" });
        if ((await Call(SecretCommands.Get, new { key })).GetProperty("value").GetString() != value)
            throw new Exception("Remote metadata update changed the value.");
        const string newKey = "relay.Renamed-1";
        await ExpectError(() => Call(SecretCommands.Update, new { key, newKey = ".bad", description = "" }), "invalid_secret_key");
        await ExpectError(() => Call(SecretCommands.Add, new { key, newKey, description = "", value }), "invalid_params");
        var renamed = await Call(SecretCommands.Update, new { key, newKey, description = "updated" });
        if (renamed.GetProperty("key").GetString() != newKey || renamed.TryGetProperty("value", out _) ||
            (await Call(SecretCommands.Get, new { key = newKey })).GetProperty("value").GetString() != value)
            throw new Exception("Remote rename did not preserve the secret or exposed its value.");
        await ExpectError(() => Call(SecretCommands.Get, new { key }), "secret_not_found");
        await Call(SecretCommands.Add, new { key, description = "other", value = "other fixture" });
        await ExpectError(() => Call(SecretCommands.Update, new { key = newKey, newKey = key, description = "changed", value = "replacement" }), "secret_exists");
        if ((await Call(SecretCommands.Get, new { key })).GetProperty("value").GetString() != "other fixture" ||
            (await Call(SecretCommands.Get, new { key = newKey })).GetProperty("value").GetString() != value)
            throw new Exception("A conflicting rename changed a secret.");
        await Call(SecretCommands.Delete, new { key });
        await Call(SecretCommands.Update, new { key = newKey, newKey = key, description = "changed", value = "replacement" });
        await ExpectError(() => Call(SecretCommands.Get, new { key = newKey }), "secret_not_found");
        if ((await Call(SecretCommands.Get, new { key })).GetProperty("value").GetString() != "replacement")
            throw new Exception("Remote value update failed.");
        await ExpectError(() => Call(SecretCommands.Get, new { key }, 2), "unsupported_method");
        await ExpectError(() => Call(SecretCommands.Add, new { key, description = "", value }), "secret_exists");
        await ExpectError(() => Call(SecretCommands.List, new { value }), "invalid_params");
        var aggregate = (await Call("query.all", new { })).GetProperty("data");
        if (aggregate.EnumerateObject().Any(item => SecretCommands.IsSecret(item.Name)))
            throw new Exception("Secret commands entered the aggregate query.");
        if (!(await Call(SecretCommands.Delete, new { key })).GetProperty("deleted").GetBoolean())
            throw new Exception("Remote delete failed.");
        await ExpectError(() => Call(SecretCommands.Get, new { key }), "secret_not_found");
        if ((await Call(SecretCommands.List, new { })).GetArrayLength() != 0)
            throw new Exception("Remote delete left an entry behind.");
        Console.WriteLine("Relayed secret CRUD, validation and aggregate isolation passed with direct access disabled.");
    }

    private static async Task CheckExecutableAsync(string executable, string directory, string fixture)
    {
        async Task<JsonElement> RunAsync(string? stdin, params string[] args)
        {
            var start = new ProcessStartInfo(executable) { UseShellExecute = false, CreateNoWindow = true,
                RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
                StandardInputEncoding = new UTF8Encoding(false), StandardOutputEncoding = Encoding.UTF8 };
            foreach (var arg in args.Concat(["--data-dir", directory, "--json"])) start.ArgumentList.Add(arg);
            using var process = Process.Start(start) ?? throw new Exception("Cannot start the candidate CLI.");
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(20));
            var output = process.StandardOutput.ReadToEndAsync(timeout.Token);
            if (stdin is not null) await process.StandardInput.WriteAsync(stdin.AsMemory(), timeout.Token);
            process.StandardInput.Close();
            try { await process.WaitForExitAsync(timeout.Token); }
            catch (OperationCanceledException) { process.Kill(); throw; }
            using var json = JsonDocument.Parse(await output);
            if (process.ExitCode != 0 || !json.RootElement.GetProperty("ok").GetBoolean())
                throw new Exception("Candidate CLI command failed: " + string.Join(' ', args.Take(2)));
            return json.RootElement.GetProperty("data").Clone();
        }
        var fresh = await RunAsync(null, "secret", "list");
        if (fresh.GetArrayLength() != 0 || File.Exists(Path.Combine(directory, "secrets.dat")))
            throw new Exception("The candidate CLI did not return an empty list for a fresh profile.");
        var add = await RunAsync(fixture, "secret", "add", "--key", "cli.subprocess", "--stdin");
        var get = await RunAsync(null, "secret", "get", "--key", "cli.subprocess");
        var list = await RunAsync(null, "secret", "list");
        if (add.TryGetProperty("value", out _) || get.GetProperty("value").GetString() != fixture ||
            !list.EnumerateArray().Any(item => item.GetProperty("key").GetString() == "cli.subprocess") ||
            list.EnumerateArray().Any(item => item.TryGetProperty("value", out _)))
            throw new Exception("Candidate CLI stdout returned incorrect content.");
        Console.WriteLine("Verified all three commands using the published Kage executable and an isolated profile.");
    }
}
