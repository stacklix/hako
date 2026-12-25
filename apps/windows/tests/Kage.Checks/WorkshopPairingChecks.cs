using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Http;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Kage.Core;
using Kage.Platform;

internal static class WorkshopPairingChecks
{
    private sealed class PairingClock : TimeProvider
    {
        private long timestamp;
        public override long TimestampFrequency => 1000;
        public override long GetTimestamp() => timestamp;
        public override DateTimeOffset GetUtcNow() => DateTimeOffset.UnixEpoch.AddMilliseconds(timestamp);
        internal void Advance(TimeSpan elapsed) => timestamp += (long)elapsed.TotalMilliseconds;
    }
    private static void CheckCode(string code)
    {
        Require(code.Length == 9 && code[4] == '-');
        var letters = false; var numbers = false;
        for (var i = 0; i < code.Length; i++)
        {
            if (i == 4) continue;
            Require(char.IsAsciiLetterUpper(code[i]) || char.IsAsciiDigit(code[i]));
            letters |= char.IsAsciiLetterUpper(code[i]); numbers |= char.IsAsciiDigit(code[i]);
        }
        Require(letters && numbers);
    }
    private static void Require(bool ok) { if (!ok) throw new Exception("Workshop pairing check failed"); }
    private static byte[] Key(string code) => SHA256.HashData(Encoding.UTF8.GetBytes("hako-workshop-v1:" + code.Replace("-", "")));
    private static string Sign(byte[] key, string nonce, string method, string path, string target, string origin = "", string digest = "") =>
        nonce + "." + Convert.ToHexString(HMACSHA256.HashData(key, Encoding.UTF8.GetBytes(
            string.Join("\n", "workshop-v1", nonce, method, path, target, digest, origin))));
    private static byte[] ReadGrant(byte[] codeKey, string nonce, byte[] data, string computer = "PC")
    {
        using var receipt = JsonDocument.Parse(data);
        var wrapped = receipt.RootElement.GetProperty("grant").GetString()!;
        Require(receipt.RootElement.GetProperty("computerId").GetString() == computer);
        var proof = Convert.ToHexString(HMACSHA256.HashData(codeKey, Encoding.UTF8.GetBytes("paired\n" + nonce + "\n" + computer + "\n" + wrapped)));
        Require(receipt.RootElement.GetProperty("proof").GetString() == proof);
        var grant = AgentLanEndpoint.Open(codeKey, Convert.FromHexString(wrapped), "workshop-pair:" + nonce + ":" + computer);
        Require(grant.Length == 32 && !CryptographicOperations.FixedTimeEquals(grant, codeKey));
        return grant;
    }
    private static string Nonce() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() + "." + Guid.NewGuid();

    // Issue a real phone grant in the isolated test profile. The packaged agent
    // and its replacement both authenticate this client from the same profile.
    internal static byte[] PairTestPhone(string directory, string computer)
    {
        var pairing = new WorkshopPairing(directory);
        var seed = Key(pairing.Begin(false));
        var nonce = Nonce();
        var headers = new Dictionary<string, string>
        {
            [WorkshopPairing.Header] = Sign(seed, nonce, "POST", WorkshopPairing.PairPath, "")
        };
        var receipt = pairing.Authorize("POST", WorkshopPairing.PairPath, headers, computer)?.Receipt;
        return ReadGrant(seed, nonce, receipt ?? throw new Exception("Test phone pairing failed"), computer);
    }

    private const string CallPath = "/workshop/v1/call";
    private static async Task<HttpResponseMessage> PostCall(HttpClient http, string computer, byte[] phone,
        string nonce, byte[] bytes, CancellationToken token)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, CallPath);
        request.Headers.Add(WorkshopPairing.Header, Sign(phone, nonce, "POST", CallPath, computer));
        request.Headers.Add("X-Workshop-Computer-Id", computer);
        request.Content = new ByteArrayContent(bytes);
        request.Content.Headers.ContentType = new("application/octet-stream");
        return await http.SendAsync(request, token);
    }

    internal static async Task<JsonElement> CallAsync(HttpClient http, string computer, byte[] phone,
        string method, object args, CancellationToken token, bool checkReplay = false)
    {
        var nonce = Nonce();
        var id = Guid.NewGuid().ToString();
        var prefix = "workshop-call:" + nonce + ":" + computer + ":";
        var bytes = JsonSerializer.SerializeToUtf8Bytes(new { id, method, @params = args });
        var sealedBody = AgentLanEndpoint.Seal(phone, bytes, prefix + "client");
        using var response = await PostCall(http, computer, phone, nonce, sealedBody, token);
        response.EnsureSuccessStatusCode();
        var encrypted = await response.Content.ReadAsByteArrayAsync(token);
        using var data = JsonDocument.Parse(AgentLanEndpoint.Open(phone, encrypted, prefix + "server"));
        Require(data.RootElement.GetProperty("id").GetString() == id);
        if (checkReplay)
        {
            using var replay = await PostCall(http, computer, phone, nonce, sealedBody, token);
            Require(replay.StatusCode == HttpStatusCode.Unauthorized);
            using var substituted = await PostCall(http, computer, phone, Nonce(), sealedBody, token);
            Require(substituted.StatusCode == HttpStatusCode.BadRequest);
            using var plain = await PostCall(http, computer, phone, Nonce(), bytes, token);
            Require(plain.StatusCode == HttpStatusCode.BadRequest);
            try { AgentLanEndpoint.Open(phone, encrypted, prefix + "client"); Require(false); }
            catch (AuthenticationTagMismatchException) { }
        }
        return data.RootElement.GetProperty("result").Clone();
    }

    internal static async Task RunAsync(WorkshopDispatcher dispatcher, string directory, string operationId)
    {
        var clock = new PairingClock();
        var pairing = new WorkshopPairing(directory, clock);
        const string origin = "https://fixture.invalid";
        await using var server = new WorkshopLocalServer(dispatcher, 0, () => "PC", directory,
            bindAddress: IPAddress.Loopback, pairing: pairing, browserOrigin: () => origin);
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        using var http = new HttpClient(new HttpClientHandler { UseProxy = false }) { BaseAddress = new Uri($"http://127.0.0.1:{server.Port}") };
        foreach (var route in new[] { "/workshop/v1", "/workshop/v1/call", "/workshop/v1/browser", "/workshop/v1/browser/events", "/workshop/v1/artifacts/a/b", "/workshop/v1/images/a" })
        {
            using var denied = await http.GetAsync(route, timeout.Token);
            Require(denied.StatusCode == HttpStatusCode.Unauthorized);
        }
        const string pair = WorkshopPairing.PairPath, ws = "/workshop/v1";
        byte[]? issued = null;
        async Task<HttpStatusCode> Pair(byte[] key)
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, pair);
            var nonce = Nonce();
            request.Headers.Add(WorkshopPairing.Header, Sign(key, nonce, "POST", pair, ""));
            using var result = await http.SendAsync(request, timeout.Token);
            if (result.IsSuccessStatusCode)
            {
                issued = ReadGrant(key, nonce, await result.Content.ReadAsByteArrayAsync());
            }
            return result.StatusCode;
        }
        var expiredCode = pairing.Begin(false); CheckCode(expiredCode);
        clock.Advance(TimeSpan.FromMinutes(3));
        Require(await Pair(Key(expiredCode)) == HttpStatusCode.Unauthorized);
        var replacedCode = pairing.Begin(false); CheckCode(replacedCode);
        var phoneCode = pairing.Begin(false); CheckCode(phoneCode);
        Require(phoneCode != replacedCode);
        pairing.Cancel(false, replacedCode);
        Require(await Pair(Key(replacedCode)) == HttpStatusCode.Unauthorized);
        clock.Advance(TimeSpan.FromMinutes(3) - TimeSpan.FromMilliseconds(1));
        var phoneSeed = Key(phoneCode);
        Require(await Pair(new byte[32]) == HttpStatusCode.Unauthorized);
        Require(await Pair(phoneSeed) == HttpStatusCode.OK);
        var phone = issued!;
        Require(await Pair(phoneSeed) == HttpStatusCode.Unauthorized);
        var consumed = new Dictionary<string,string> { [WorkshopPairing.Header] = Sign(phoneSeed, Nonce(), "GET", ws, "PC"), ["X-Workshop-Computer-Id"] = "PC" };
        Require(pairing.Authorize("GET", ws, consumed, "PC") == null);
        using var socket = new ClientWebSocket();
        socket.Options.Proxy = null;
        var challenge = Nonce();
        var signature = Sign(phone, challenge, "GET", ws, "PC");
        socket.Options.SetRequestHeader(WorkshopPairing.Header, signature);
        socket.Options.SetRequestHeader("X-Workshop-Computer-Id", "PC");
        await socket.ConnectAsync(new Uri($"ws://127.0.0.1:{server.Port}{ws}"), timeout.Token);
        var buffer = new byte[8192];
        var frame = await socket.ReceiveAsync(buffer, timeout.Token);
        var context = "workshop:" + challenge + ":" + Convert.ToHexString(buffer[..16]) + ":";
        Require(frame.MessageType == WebSocketMessageType.Binary &&
            Encoding.UTF8.GetString(AgentLanEndpoint.Open(phone, buffer[16..frame.Count], context + "server:0")).Contains("welcome"));
        var call = JsonSerializer.SerializeToUtf8Bytes(new { id = "list", kind = "call", method = "computers.list", @params = new { } });
        await socket.SendAsync(AgentLanEndpoint.Seal(phone, call, context + "client:0"), WebSocketMessageType.Binary, true, timeout.Token);
        frame = await socket.ReceiveAsync(buffer, timeout.Token);
        Require(Encoding.UTF8.GetString(AgentLanEndpoint.Open(phone, buffer[..frame.Count], context + "server:1")).Contains("unsupported_method"));
        var headers = new Dictionary<string,string> { [WorkshopPairing.Header] = signature, ["X-Workshop-Computer-Id"] = "PC" };
        Require(pairing.Authorize("GET", ws, headers, "PC") == null);
        Task<JsonElement> Manage(string method, object args, int index) =>
            CallAsync(http, "PC", phone, method, args, timeout.Token, checkReplay: index == 0);
        var watch = JsonSerializer.SerializeToUtf8Bytes(new { kind = "watch", id = "push", operationId, cursor = 0 });
        await socket.SendAsync(AgentLanEndpoint.Seal(phone, watch, context + "client:1"), WebSocketMessageType.Binary, true, timeout.Token);
        var burst = await Task.WhenAll(System.Linq.Enumerable.Select(System.Linq.Enumerable.Range(0, 8),
            n => Manage("computers.list", new {}, n)));
        foreach (var reply in burst)
            Require(reply.GetProperty("computers")[0].GetProperty("id").GetString() == "PC");
        Require((await Manage("connection.open", new {}, 9)).GetProperty("computerId").GetString() == "PC");
        frame = await socket.ReceiveAsync(buffer, timeout.Token);
        using var pushed = JsonDocument.Parse(AgentLanEndpoint.Open(phone, buffer[..frame.Count], context + "server:2"));
        Require(pushed.RootElement.GetProperty("kind").GetString() == "event");
        var page = await Manage("operation.read", new { operationId }, 10);
        Require(page.GetProperty("cursor").GetInt64() == pushed.RootElement.GetProperty("result").GetProperty("cursor").GetInt64());
        var stop = JsonSerializer.SerializeToUtf8Bytes(new { kind = "unwatch", id = "push" });
        await socket.SendAsync(AgentLanEndpoint.Seal(phone, stop, context + "client:2"), WebSocketMessageType.Binary, true, timeout.Token);
        frame = await socket.ReceiveAsync(buffer, timeout.Token);
        using var stopped = JsonDocument.Parse(AgentLanEndpoint.Open(phone, buffer[..frame.Count], context + "server:3"));
        Require(stopped.RootElement.GetProperty("kind").GetString() == "unwatched");
        var browserCode = (await Manage("pairing.browser.begin", new {}, 1)).GetProperty("code").GetString()!;
        CheckCode(browserCode);
        var browserSeed = Key(browserCode);
        static string Slot(byte[] key) => Convert.ToHexString(SHA256.HashData(key)[..16]);
        Require(await Pair(browserSeed) == HttpStatusCode.Unauthorized);
        var web = new Dictionary<string,string> { ["Origin"] = origin, ["X-Workshop-Grant"] = Slot(browserSeed), [WorkshopPairing.Header] = Sign(browserSeed, Nonce(), "POST", pair, "", origin) };
        var first = pairing.Authorize("POST", pair, web, "PC")!;
        Require(first.Receipt != null);
        var browser = ReadGrant(browserSeed, string.Join(".", web[WorkshopPairing.Header].Split('.')[..2]), first.Receipt!);
        Require(CryptographicOperations.FixedTimeEquals(browser, first.Key));
        web["X-Workshop-Grant"] = Slot(browser);
        var otherSeed = Key(pairing.Begin(true));
        var extra = new Dictionary<string,string>(web) { ["X-Workshop-Grant"] = Slot(otherSeed),
            [WorkshopPairing.Header] = Sign(otherSeed, Nonce(), "POST", pair, "", origin) };
        var second = pairing.Authorize("POST", pair, extra, "PC")!;
        var other = ReadGrant(otherSeed, string.Join(".", extra[WorkshopPairing.Header].Split('.')[..2]), second.Receipt!);
        extra["X-Workshop-Grant"] = Slot(other);
        const string path = "/workshop/v1/browser";
        var paired = pairing.Browsers();
        Require(paired.Length == 2 && paired[0].Usage == null && paired[1].Usage == null);
        var created = Array.Find(paired, item => item.Id == Slot(browser))!.Created;
        async Task Visit(byte[] grant, string userAgent, bool? userInitiated)
        {
            clock.Advance(TimeSpan.FromSeconds(1));
            var frame = new Dictionary<string, object> { ["id"] = "test", ["method"] = "connection.open", ["params"] = new {} };
            if (userInitiated.HasValue) frame["userInitiated"] = userInitiated.Value;
            var bytes = JsonSerializer.SerializeToUtf8Bytes(frame);
            var digest = Convert.ToHexString(SHA256.HashData(bytes));
            using var request = new HttpRequestMessage(HttpMethod.Post, path) { Content = new ByteArrayContent(bytes) };
            request.Content.Headers.ContentType = new("application/json");
            request.Headers.Add("Origin", origin);
            request.Headers.Add("X-Workshop-Computer-Id", "PC");
            request.Headers.Add("X-Workshop-Grant", Slot(grant));
            request.Headers.Add("X-Content-SHA256", digest);
            request.Headers.Add(WorkshopPairing.Header, Sign(grant, Nonce(), "POST", path, "PC", origin, digest));
            request.Headers.TryAddWithoutValidation("User-Agent", userAgent);
            using var response = await http.SendAsync(request, timeout.Token);
            Require(response.IsSuccessStatusCode);
        }
        await Visit(browser, "Firefox/130", null);
        Require(pairing.Browsers()[0].Usage == null && pairing.Browsers()[1].Usage == null);
        await Visit(browser, "Mozilla/5.0 (Windows NT 10.0) Chrome/130 Safari/537.36 Edg/130", true);
        Require(pairing.Browsers()[0].Usage is { Browser:"Edge", OperatingSystem:"Windows" });
        await Visit(other, "Mozilla/5.0 (Linux; Android 15) Chrome/130 Mobile Safari/537.36", true);
        Require(pairing.Browsers()[0].Id == Slot(other));
        await Visit(browser, "Mozilla/5.0 (iPhone; CPU iPhone OS 18 like Mac OS X) Version/18 Mobile Safari/604.1", true);
        var last = clock.GetUtcNow().ToUnixTimeMilliseconds();
        clock.Advance(TimeSpan.FromMinutes(1));
        await Visit(other, "Firefox/130", false);
        await Visit(browser, "Firefox/130", null);
        var listed = (await Manage("pairing.browser.list", new {}, 2)).GetProperty("browsers");
        Require(listed.GetArrayLength() == 2 && listed[0].GetProperty("id").GetString() == Slot(browser));
        var usage = listed[0].GetProperty("usage");
        Require(usage.GetProperty("lastUsed").GetInt64() == last && usage.GetProperty("browser").GetString() == "Safari"
            && usage.GetProperty("operatingSystem").GetString() == "iOS");
        var restored = new WorkshopPairing(directory).Browsers();
        Require(restored[0].Created == created && restored[0].Usage?.LastUsed == last);
        Require(restored[1].Usage is { Browser:"Chrome", OperatingSystem:"Android" });
        Require((await Manage("pairing.browser.revoke", new { id = Slot(other) }, 3)).GetProperty("browsers").GetArrayLength() == 1);
        Require(second.Revoked.IsCancellationRequested);
        extra["X-Workshop-Computer-Id"] = "PC";
        extra[WorkshopPairing.Header] = Sign(other, Nonce(), "POST", "/workshop/v1/browser", "PC", origin);
        Require(pairing.Authorize("POST", "/workshop/v1/browser", extra, "PC") == null);
        pairing.RevokePhone();
        try { Require((await socket.ReceiveAsync(buffer, timeout.Token)).MessageType == WebSocketMessageType.Close); }
        catch (WebSocketException) { }
        headers[WorkshopPairing.Header] = Sign(phone, Nonce(), "GET", ws, "PC");
        Require(pairing.Authorize("GET", ws, headers, "PC") == null);
        web["X-Workshop-Computer-Id"] = "PC";
        web[WorkshopPairing.Header] = Sign(browser, Nonce(), "POST", path, "PC", origin);
        Require(pairing.Authorize("POST", path, web, "PC") != null);
        pairing.RevokeBrowser(Slot(browser));
        Require(System.IO.Directory.GetFiles(directory, "workshop-*.usage.json").Length == 0);
    }
}
