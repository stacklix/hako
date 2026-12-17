using System;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Kage.Platform;

internal static class WorkshopHttpChecks
{
    private static void Check(bool value, string message) { if (!value) throw new Exception(message); }
    private static byte[] Image(int size = 90_000)
    { var data = new byte[size]; Random.Shared.NextBytes(data); data[0] = 255; data[1] = 216; data[^2] = 255; data[^1] = 217; return data; }
    private static HttpRequestMessage Upload(string origin, string id, byte[] bytes, string? digest = null)
    {
        var request = new HttpRequestMessage(HttpMethod.Put, origin + "/workshop/v1/images/" + id) { Content = new ByteArrayContent(bytes) };
        request.Content.Headers.ContentType = new MediaTypeHeaderValue("image/jpeg");
        request.Headers.Add("X-Content-SHA256", digest ?? Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant());
        request.Headers.Add("X-Workshop-Computer-Id", "PC");
        return request;
    }
    internal static async Task CheckUploadsAsync(HttpClient http, string origin, string images)
    {
        var id = Guid.NewGuid().ToString("D");
        var data = Image();
        using (var request = Upload(origin, id, data))
        using (var reply = await http.SendAsync(request))
        {
            Check(reply.StatusCode == HttpStatusCode.OK, "HTTP image upload failed: " + reply.StatusCode);
            using var receipt = JsonDocument.Parse(await reply.Content.ReadAsByteArrayAsync());
            Check(receipt.RootElement.GetProperty("id").GetString() == id && receipt.RootElement.GetProperty("total").GetInt32() == data.Length, "Upload receipt lost its identity");
        }
        Check(File.ReadAllBytes(Path.Combine(images, id + ".jpg")).SequenceEqual(data), "HTTP image bytes changed");
        async Task Put(string identity, byte[] body, HttpStatusCode status, Action<HttpRequestMessage>? change = null)
        {
            using var request = Upload(origin, identity, body); change?.Invoke(request);
            using var reply = await http.SendAsync(request);
            Check(reply.StatusCode == status, $"Expected {status}, got {reply.StatusCode}");
        }
        await Task.WhenAll(Put(id, data, HttpStatusCode.OK), Put(id, data, HttpStatusCode.OK));
        await Put(id, Image(), HttpStatusCode.Conflict);
        await Put(Guid.NewGuid().ToString(), data, HttpStatusCode.BadRequest, r => { r.Headers.Remove("X-Content-SHA256"); r.Headers.Add("X-Content-SHA256", new string('0', 64)); });
        await Put(Guid.NewGuid().ToString(), [0, 1, 2, 3], HttpStatusCode.BadRequest);
        await Put(Guid.NewGuid().ToString(), data, HttpStatusCode.UnsupportedMediaType, r => r.Content!.Headers.ContentType = new("image/png"));
        await Put(Guid.NewGuid().ToString(), data, HttpStatusCode.Conflict, r => { r.Headers.Remove("X-Workshop-Computer-Id"); r.Headers.Add("X-Workshop-Computer-Id", "wrong-PC"); });
        await Put(Guid.NewGuid().ToString(), Image(2_000_001), HttpStatusCode.RequestEntityTooLarge);
        await Put(Guid.NewGuid().ToString(), data, HttpStatusCode.MethodNotAllowed, r => r.Method = HttpMethod.Post);
        await Put(Guid.NewGuid().ToString(), data, HttpStatusCode.BadRequest, r => r.Headers.TransferEncodingChunked = true);
        await Put(Guid.NewGuid().ToString(), data, HttpStatusCode.OK, r => r.Headers.ExpectContinue = true);
        Check(!Directory.EnumerateFiles(images).Any(p => p.EndsWith(".part") || p.EndsWith(".tmp") || p.EndsWith(".json")), "HTTP upload left chunk metadata or temporary files");
    }

    private sealed class Files(string directory) : IWorkshopDispatcher, IWorkshopHttpFiles, IAsyncDisposable
    {
        private readonly CodeWorkshop workshop = new(directory);
        internal readonly string Thread = Guid.NewGuid().ToString("D");
        internal readonly string Artifact = "0123456789abcdef01234567";
        internal byte[] Html = Encoding.UTF8.GetBytes("<!doctype html><h1>原型 👋</h1><script>document.body.dataset.ready='yes'</script>");
        public Task<object?> UploadImageAsync(string id, string sha256, byte[] image, CancellationToken token) => workshop.UploadImageAsync(id, sha256, image, token);
        public Task<byte[]> ReadArtifactAsync(string threadId, string artifactId, CancellationToken token)
        {
            token.ThrowIfCancellationRequested();
            if (threadId != Thread || artifactId != Artifact) throw new WorkshopException("codex_artifact_missing", "原型不存在。");
            return Task.FromResult(Html);
        }
        public Task<object?> CallAsync(string method, JsonElement parameters, CancellationToken token) => throw new NotSupportedException();
        public void SetNotificationScope(string? scope) { }
        public Task WatchTerminalsAsync(string scope, Func<WorkshopTerminal, Task> publish, CancellationToken token) => Task.CompletedTask;
        public Task AcknowledgeTerminalAsync(string scope, string id, string questionId, CancellationToken token) => Task.CompletedTask;
        public Task WatchAsync(JsonElement parameters, Func<JsonElement, Task> publish, CancellationToken token) => Task.CompletedTask;
        public ValueTask DisposeAsync() => workshop.DisposeAsync();
    }

    internal static async Task RunAsync()
    {
        await WorkshopBrowserChecks.RunAsync();
        var directory = Path.Combine(Path.GetTempPath(), "hako-http-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try
        {
            await using var files = new Files(directory);
            await using var server = new WorkshopLocalServer(files, 0, () => "PC", directory, isolatedFixture: true, bindAddress: IPAddress.Loopback);
            using var http = new HttpClient(new HttpClientHandler { UseProxy = false, AllowAutoRedirect = false }) { Timeout = TimeSpan.FromSeconds(5) };
            var origin = $"http://127.0.0.1:{server.Port}";
            await CheckUploadsAsync(http, origin, Path.Combine(directory, "images"));
            var interrupted = Guid.NewGuid().ToString();
            using (var client = new TcpClient())
            {
                await client.ConnectAsync(IPAddress.Loopback, server.Port);
                var headers = $"PUT /workshop/v1/images/{interrupted} HTTP/1.1\r\nHost: localhost\r\nContent-Type: image/jpeg\r\nContent-Length: 40000\r\nX-Content-SHA256: {new string('0', 64)}\r\n\r\n";
                await client.GetStream().WriteAsync(Encoding.ASCII.GetBytes(headers));
                await client.GetStream().WriteAsync(new byte[100]);
            }
            await Task.Delay(50);
            Check(!File.Exists(Path.Combine(directory, "images", interrupted + ".jpg")), "An interrupted upload became a completed image");

            var url = origin + "/workshop/v1/artifacts/" + files.Thread + "/" + files.Artifact;
            string etag;
            using (var reply = await http.GetAsync(url))
            {
                Check(reply.StatusCode == HttpStatusCode.OK && reply.Content.Headers.ContentType?.MediaType == "text/html", "HTTP artifact was not HTML");
                Check((await reply.Content.ReadAsByteArrayAsync()).SequenceEqual(files.Html), "Artifact lost Unicode or executable HTML bytes");
                etag = reply.Headers.ETag!.Tag;
                Check(etag == "\"" + Convert.ToHexString(SHA256.HashData(files.Html)).ToLowerInvariant() + "\"", "Artifact ETag is not the content SHA-256");
            }
            using (var request = new HttpRequestMessage(HttpMethod.Get, url))
            {
                request.Headers.TryAddWithoutValidation("If-None-Match", etag);
                using var reply = await http.SendAsync(request);
                Check(reply.StatusCode == HttpStatusCode.NotModified && (await reply.Content.ReadAsByteArrayAsync()).Length == 0, "Unchanged artifact was retransmitted");
            }
            files.Html = Encoding.UTF8.GetBytes("<h1>第二版</h1>");
            using (var request = new HttpRequestMessage(HttpMethod.Get, url))
            {
                request.Headers.TryAddWithoutValidation("If-None-Match", etag);
                using var reply = await http.SendAsync(request);
                Check(reply.StatusCode == HttpStatusCode.OK && reply.Headers.ETag!.Tag != etag, "Updated artifact reused stale bytes");
            }
            using (var reply = await http.GetAsync(url.Replace(files.Thread, Guid.NewGuid().ToString())))
                Check(reply.StatusCode == HttpStatusCode.NotFound, "Artifact escaped its thread");
            using (var reply = await http.GetAsync(origin + "/workshop/v1/artifacts/not-a-thread/not-an-artifact"))
                Check(reply.StatusCode == HttpStatusCode.NotFound, "An arbitrary file path was accepted");
            using (var reply = await http.PutAsync(url, new ByteArrayContent([])))
                Check(reply.StatusCode == HttpStatusCode.MethodNotAllowed, "Artifact endpoint accepted writes");
        }
        finally { Directory.Delete(directory, true); }
        Console.WriteLine("PASS: HTTP whole-image upload, idempotent replay/concurrency, checksum/conflict/limits, interrupted upload, artifact HTML/ETag/revalidation and thread isolation");
    }
}
