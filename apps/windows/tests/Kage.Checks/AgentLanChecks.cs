using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Kage.Core;
using Kage.Platform;

internal static class AgentLanChecks
{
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
        public System.Collections.Generic.IReadOnlyList<AgentCapability> Capabilities => [new("query.fixture", 1)];
        public Task<object?> InvokeAsync(string method, int version, JsonElement parameters, CancellationToken token)
        { Calls++; return Task.FromResult<object?>(new { value = "局域网数据", method }); }
        public Task RunTelemetryAsync(Func<string, CapabilityData, Task> publish, CancellationToken token) => Task.CompletedTask;
        public ValueTask DisposeAsync() => ValueTask.CompletedTask;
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
        await ExpectError(() => store.UpdateAsync(entry, description, fixture, token), "secret_not_found");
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
        await restartedStore.UpdateAsync(entry, "updated", null, token);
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
        await Call(SecretCommands.Update, new { key, description = "updated", value = "replacement" });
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
