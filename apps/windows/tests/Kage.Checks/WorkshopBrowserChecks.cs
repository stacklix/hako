using System;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Kage.Platform;
using Kage.Core;

internal static class WorkshopBrowserChecks
{
    private sealed class Dispatcher : IWorkshopDispatcher
    {
        internal int Calls;
        internal JsonElement Parameters;
        internal string? AcknowledgedScope;
        public Task<object?> CallAsync(string method, JsonElement parameters, CancellationToken token)
        { Calls++; Parameters=parameters.Clone(); return Task.FromResult<object?>(new { method }); }
        public void SetNotificationScope(string? value) { }
        public async Task WatchTerminalsAsync(string scope, Func<WorkshopTerminal, Task> publish, CancellationToken token) {
            Check(scope=="browser", "Browser subscribed to push scope");
            await publish(new("11111111-1111-4111-8111-111111111111","input_required",DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),"Project","Session","补充信息","question","thread"));
            await Task.Delay(Timeout.Infinite,token);
        }
        public Task AcknowledgeTerminalAsync(string scope, string id, string questionId, CancellationToken token) { AcknowledgedScope=scope;return Task.CompletedTask; }
        public async Task WatchAsync(JsonElement parameters, Func<JsonElement, Task> publish, CancellationToken token)
        {
            await publish(JsonSerializer.SerializeToElement(new { cursor = 5, events = new[] { new { text = "网页实时回复" } } }));
            await Task.Delay(Timeout.Infinite, token);
        }
    }
    private static void Check(bool value, string message) { if (!value) throw new Exception(message); }
    internal static async Task RunAsync()
    {
        var root = string.Join('.', "fixture", "invalid");
        var rules = "https://*." + root;
        WorkshopOriginRules.Validate(rules);
        Check(WorkshopOriginRules.Allows("https://console." + root, rules), "Configured wildcard rejected subdomain");
        Check(!WorkshopOriginRules.Allows("https://" + root, rules), "Wildcard accepted the bare root");
        Check(!WorkshopOriginRules.Allows("https://not" + root, rules), "Wildcard accepted unrelated suffix");
        Check(!WorkshopOriginRules.Allows("http://console." + root, rules), "Wildcard accepted HTTP");
        Check(!WorkshopOriginRules.Allows("https://console." + root + ":444", rules), "Wildcard accepted an unspecified port");
        var dispatcher = new Dispatcher();
        const string allowed = "https://console.example.test";
        await using var server = new WorkshopLocalServer(dispatcher, 0, () => "fixture-computer", "fixture", isolatedFixture: true, browserOrigin: () => allowed);
        using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(5) };
        var endpoint = $"http://127.0.0.1:{server.Port}/workshop/v1/browser";
        HttpRequestMessage Request(string body, string origin = allowed, string path = "")
        {
            var request = new HttpRequestMessage(HttpMethod.Post, endpoint + path) { Content = new StringContent(body, Encoding.UTF8, "application/json") };
            request.Content.Headers.ContentType!.CharSet = null;
            request.Headers.Add("Origin", origin);
            return request;
        }
        using (var response = await http.SendAsync(Request("{\"id\":\"connect\",\"method\":\"connection.open\",\"params\":{}}")))
        {
            Check(response.StatusCode == HttpStatusCode.OK, "Browser handshake failed");
            Check(response.Headers.GetValues("Access-Control-Allow-Origin").Contains(allowed), "Origin was not reflected exactly");
            var frame = JsonDocument.Parse(await response.Content.ReadAsStringAsync()).RootElement;
            Check(frame.GetProperty("result").GetProperty("computerId").GetString() == "fixture-computer", "Missing browser identity");
            Check(dispatcher.Calls == 0, "Handshake entered business dispatcher");
        }
        try
        {
            using var rejected = await http.SendAsync(Request("{}", "https://untrusted.example.test"));
            Check(!rejected.IsSuccessStatusCode, "Untrusted browser origin accepted");
        }
        catch (HttpRequestException) { }
        Check(dispatcher.Calls == 0, "Untrusted browser executed a command");
        using (var response = await http.SendAsync(Request("{\"id\":\"call\",\"method\":\"applications.list\",\"params\":{}}")))
        { Check(response.IsSuccessStatusCode && dispatcher.Calls == 1, "Browser business call failed"); }
        using (var mismatch = Request("{\"id\":\"call\",\"method\":\"turn.start\",\"params\":{}}"))
        {
            mismatch.Headers.Add("X-Workshop-Computer-Id", "another-computer");
            using var response = await http.SendAsync(mismatch);
            Check(response.StatusCode == HttpStatusCode.Conflict && dispatcher.Calls == 1, "Computer change was not fenced");
        }
        using (var response = await http.SendAsync(Request("{\"operationId\":\"11111111-1111-4111-8111-111111111111\",\"cursor\":0}", path:"/events"), HttpCompletionOption.ResponseHeadersRead))
        {
            Check(response.Content.Headers.ContentType?.MediaType == "text/event-stream", "Browser events content type");
            using var reader = new StreamReader(await response.Content.ReadAsStreamAsync());
            string? line;
            do { line = await reader.ReadLineAsync(); } while (line is not null && !line.StartsWith("data: ", StringComparison.Ordinal));
            Check(line?.Contains("网页实时回复", StringComparison.Ordinal) == true || line?.Contains("\\u7F51", StringComparison.OrdinalIgnoreCase) == true, "Browser event was not flushed");
        }
        foreach(var method in new[] {"turn.start","message.queue","thread.compact"}) {
            using var response=await http.SendAsync(Request(JsonSerializer.Serialize(new {id="channel",method,@params=new {requestId="stable"}})));
            Check(response.IsSuccessStatusCode && dispatcher.Parameters.GetProperty("notificationChannel").GetString()=="browser", "Browser source was not stamped on "+method);
        }
        using(var response=await http.SendAsync(Request("{\"notifications\":true}",path:"/events"),HttpCompletionOption.ResponseHeadersRead)) {
            using var reader=new StreamReader(await response.Content.ReadAsStreamAsync());
            string? line;
            do { line=await reader.ReadLineAsync(); } while(line is not null && !line.StartsWith("data: ",StringComparison.Ordinal));
            var result=JsonDocument.Parse(line![6..]).RootElement.GetProperty("result");
            Check(result.GetProperty("operationId").GetString()=="11111111-1111-4111-8111-111111111111" && result.GetProperty("notice").GetProperty("questionId").GetString()=="question", "Browser notification lost its routing identity");
        }
        using(var response=await http.SendAsync(Request("{\"id\":\"ack\",\"method\":\"notifications.acknowledge\",\"params\":{\"operationId\":\"11111111-1111-4111-8111-111111111111\",\"questionId\":\"question\"}}")))
            Check(response.IsSuccessStatusCode && dispatcher.AcknowledgedScope=="browser", "Browser notification ACK used push scope");
        Console.WriteLine("PASS: Browser origin isolation, handshake, direct calls, computer identity, source routing and notification events");
    }
}
