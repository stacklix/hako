using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace Hako.Platform;

// Owned by the Workshop service, never by a phone socket or cloud account.
internal sealed class WorkshopPushService : IAsyncDisposable
{
    internal sealed record Credentials(string KeyId, string TeamId, string PrivateKey);
    internal sealed record Device(string InstallationId, string Token, bool Enabled, long CreatedAt);
    internal sealed class Delivery
    {
        public string Id { get; set; } = "";
        public string InstallationId { get; set; } = "";
        public string OperationId { get; set; } = "";
        public WorkshopTerminal Event { get; set; } = new("", "", 0, "", "", "");
        public long CreatedAt { get; set; }
        public long RetryAt { get; set; }
        public int Attempts { get; set; }
        public bool Done { get; set; }
    }
    private sealed class State
    {
        public Dictionary<string, Device> Devices { get; set; } = new();
        public Dictionary<string, Delivery> Deliveries { get; set; } = new();
    }
    private readonly string directory, instanceId, scope;
    private readonly IWorkshopDispatcher dispatcher;
    private readonly object gate = new();
    private readonly CancellationTokenSource stopping = new();
    private readonly HttpClient http;
    private readonly Func<Device, Delivery, CancellationToken, Task<int>>? send;
    private readonly Task collecting, delivering;
    private State state;
    private string? providerToken, credentialHash;
    private long providerIssued;
    private string? failure;
    private string StatePath => Path.Combine(directory, "workshop-push.dat");
    private string CredentialsPath => Path.Combine(directory, "workshop-apns.dat");

    internal WorkshopPushService(string directory, IWorkshopDispatcher dispatcher, string instanceId,
        Func<Device, Delivery, CancellationToken, Task<int>>? send = null)
    {
        this.directory = directory; this.dispatcher = dispatcher; this.instanceId = instanceId; this.send = send;
        scope = "direct:" + instanceId;
        state = File.Exists(StatePath) ? JsonSerializer.Deserialize<State>(DataProtection.Unprotect(File.ReadAllBytes(StatePath)), WorkshopProtocol.Json)
            ?? throw new InvalidDataException("Invalid Workshop notification state.") : new();
        http = new HttpClient(new SocketsHttpHandler { AllowAutoRedirect = false }) { Timeout = TimeSpan.FromSeconds(20) };
        dispatcher.SetNotificationScope(scope);
        collecting = Task.Run(CollectAsync); delivering = Task.Run(DeliverAsync);
    }
    internal static void Import(string directory, string source)
    {
        using var config = JsonDocument.Parse(File.ReadAllBytes(source));
        var root = config.RootElement;
        var path = root.GetProperty("keyFile").GetString() ?? "";
        if (!Path.IsPathRooted(path)) path = Path.Combine(Path.GetDirectoryName(Path.GetFullPath(source))!, path);
        var credentials = new Credentials(root.GetProperty("keyId").GetString() ?? "", root.GetProperty("teamId").GetString() ?? "", File.ReadAllText(path));
        Validate(credentials);
        Directory.CreateDirectory(directory);
        SaveProtected(Path.Combine(directory, "workshop-apns.dat"), credentials);
    }
    private static void Validate(Credentials value)
    {
        if (!Regex.IsMatch(value.KeyId, "\\A[A-Z0-9]{10}\\z") || !Regex.IsMatch(value.TeamId, "\\A[A-Z0-9]{10}\\z"))
            throw new InvalidDataException("Invalid APNs identifiers.");
        using var key = ECDsa.Create(); key.ImportFromPem(value.PrivateKey);
        if (key.KeySize != 256 || key.ExportParameters(false).Curve.Oid.Value != "1.2.840.10045.3.1.7")
            throw new InvalidDataException("APNs requires a P-256 signing key.");
    }
    private static void SaveProtected<T>(string path, T value)
    {
        var temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try { File.WriteAllBytes(temporary, DataProtection.Protect(JsonSerializer.SerializeToUtf8Bytes(value, WorkshopProtocol.Json))); File.Move(temporary, path, true); }
        finally { if (File.Exists(temporary)) File.Delete(temporary); }
    }
    private void Save() => SaveProtected(StatePath, state);
    internal Task<object?> CallAsync(string method, JsonElement parameters, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        lock (gate)
        {
            if (method == "notifications.status")
            {
                CodexJson.Keys(parameters, "installationId");
                return Task.FromResult<object?>(Status(CodexJson.Text(parameters, "installationId")));
            }
            if (method is not ("notifications.register" or "notifications.disable")) throw new WorkshopException("unsupported_method", "不支持的通知操作。");
            CodexJson.Keys(parameters, "installationId", "deviceToken");
            var id = CodexJson.Text(parameters, "installationId");
            if (!Guid.TryParseExact(id, "D", out _)) throw CodexJson.Invalid();
            if (method == "notifications.disable")
            {
                if (state.Devices.TryGetValue(id, out var previous)) state.Devices[id] = previous with { Enabled = false };
                foreach (var entry in state.Deliveries.Values.Where(value => value.InstallationId == id)) entry.Done = true;
            }
            else
            {
                var deviceToken = CodexJson.Text(parameters, "deviceToken").ToLowerInvariant();
                if (!Regex.IsMatch(deviceToken, "\\A[0-9a-f]{32,512}\\z") || deviceToken.Length % 2 != 0) throw CodexJson.Invalid();
                if (!File.Exists(CredentialsPath) && send is null) throw new WorkshopException("push_unconfigured", "电脑尚未配置工坊推送凭据。");
                if (state.Devices.Count >= 64 && !state.Devices.ContainsKey(id)) throw new WorkshopException("push_full", "工坊通知设备已满。");
                state.Devices[id] = new(id, deviceToken, true, state.Devices.TryGetValue(id, out var old) ? old.CreatedAt : DateTimeOffset.UtcNow.ToUnixTimeSeconds());
            }
            Save(); return Task.FromResult<object?>(Status(id));
        }
    }
    private object Status(string id) => new { configured = File.Exists(CredentialsPath) || send is not null,
        registered = state.Devices.ContainsKey(id), enabled = state.Devices.TryGetValue(id, out var value) && value.Enabled,
        environment = "production", topic = "me.stackli.hako", error = failure };

    private async Task CollectAsync()
    {
        while (!stopping.IsCancellationRequested)
        {
            try
            {
                await dispatcher.WatchTerminalsAsync(scope, async notice =>
                {
                    var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                    lock (gate)
                    {
                        foreach (var id in state.Deliveries.Where(value => value.Value.CreatedAt < now - 86400).Select(value => value.Key).ToArray()) state.Deliveries.Remove(id);
                        var eventAt = notice.FinishedAt / 1000;
                        if (eventAt >= now - 900)
                            foreach (var device in state.Devices.Values.Where(value => value.Enabled && value.CreatedAt <= eventAt))
                            {
                                var id = NotificationId(instanceId, notice.OperationId, notice.QuestionId, notice.State, device.InstallationId);
                                if (state.Deliveries.ContainsKey(id)) continue;
                                if (state.Deliveries.Count >= 2048) throw new IOException("Workshop push queue full.");
                                state.Deliveries[id] = new() { Id = id, InstallationId = device.InstallationId, OperationId = notice.OperationId, Event = notice, CreatedAt = now };
                            }
                        Save(); // A crash before this write must leave the task unacknowledged.
                    }
                    await dispatcher.AcknowledgeTerminalAsync(scope, notice.OperationId, notice.QuestionId, stopping.Token);
                }, stopping.Token);
            }
            catch (OperationCanceledException) when (stopping.IsCancellationRequested) { break; }
            catch (Exception error) when (error is not OutOfMemoryException) { lock (gate) failure = "通知入队暂未完成，将自动重试。"; }
            try { await Task.Delay(1000, stopping.Token); } catch (OperationCanceledException) { break; }
        }
    }
    internal static string NotificationId(string instance, string operation, string question, string state, string device)
        => new Guid(SHA256.HashData(Encoding.UTF8.GetBytes(instance + "\n" + operation + "\n" + question + "\n" + state + "\n" + device)).AsSpan(0, 16)).ToString("D");
    private async Task DeliverAsync()
    {
        while (!stopping.IsCancellationRequested)
        {
            try
            {
                (Delivery Delivery, Device Device)[] pending;
                var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                lock (gate) pending = state.Deliveries.Values.Where(value => !value.Done && value.RetryAt <= now &&
                    state.Devices.TryGetValue(value.InstallationId, out var device) && device.Enabled)
                    .Select(value => (value, state.Devices[value.InstallationId])).Take(32).ToArray();
                foreach (var item in pending)
                {
                    lock (gate)
                    {
                        if (item.Delivery.Done || !state.Devices.TryGetValue(item.Device.InstallationId, out var current) || !current.Enabled)
                            continue;
                    }
                    if (item.Delivery.CreatedAt < now - 86400)
                    {
                        lock (gate) { item.Delivery.Done = true; Save(); }
                        continue;
                    }
                    int result;
                    try { result = send is null ? await SendAsync(item.Device, item.Delivery, stopping.Token) : await send(item.Device, item.Delivery, stopping.Token); }
                    catch (OperationCanceledException) when (stopping.IsCancellationRequested) { throw; }
                    catch (Exception error) when (error is not OutOfMemoryException) { result = 0; }
                    lock (gate)
                    {
                        var delivery = item.Delivery;
                        delivery.Attempts++;
                        delivery.Done = result is 200 or 400 or 404 or 410 || delivery.CreatedAt < now - 86400;
                        delivery.RetryAt = now + (result >= 500 || result == 403 ? 900 : Math.Min(900, 10 * (1 << Math.Min(6, delivery.Attempts))));
                        if (result == 410 && state.Devices.TryGetValue(item.Device.InstallationId, out var current) && current.Token == item.Device.Token)
                            state.Devices[item.Device.InstallationId] = current with { Enabled = false };
                        failure = result == 200 ? null : "通知发送暂未成功（" + result + "）。";
                        Save();
                    }
                }
            }
            catch (OperationCanceledException) when (stopping.IsCancellationRequested) { break; }
            catch (Exception error) when (error is not OutOfMemoryException) { lock (gate) failure = "通知状态暂未保存，将自动重试。"; }
            try { await Task.Delay(1000, stopping.Token); } catch (OperationCanceledException) { break; }
        }
    }
    private static string Base64Url(byte[] bytes) => Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
    private async Task<int> SendAsync(Device device, Delivery delivery, CancellationToken token)
    {
        var raw = File.ReadAllBytes(CredentialsPath);
        var hash = Convert.ToHexString(SHA256.HashData(raw));
        var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        if (providerToken is null || now - providerIssued >= 3000 || credentialHash != hash)
        {
            var credentials = JsonSerializer.Deserialize<Credentials>(DataProtection.Unprotect(raw), WorkshopProtocol.Json)
                ?? throw new InvalidDataException("Missing APNs credentials.");
            Validate(credentials);
            var header = Base64Url(JsonSerializer.SerializeToUtf8Bytes(new { alg = "ES256", kid = credentials.KeyId }));
            var claims = Base64Url(JsonSerializer.SerializeToUtf8Bytes(new { iss = credentials.TeamId, iat = now }));
            var input = header + "." + claims;
            using var key = ECDsa.Create(); key.ImportFromPem(credentials.PrivateKey);
            providerToken = input + "." + Base64Url(key.SignData(Encoding.ASCII.GetBytes(input), HashAlgorithmName.SHA256, DSASignatureFormat.IeeeP1363FixedFieldConcatenation));
            credentialHash = hash; providerIssued = now;
        }
        var notice = delivery.Event;
        var body = JsonSerializer.SerializeToUtf8Bytes(new {
            aps = new { alert = new { title = notice.State == "input_required" ? "工坊需要回答" : "工坊任务更新", subtitle = notice.SessionName, body = notice.Summary }, sound = "default" },
            type = notice.State == "input_required" ? "workshop_question" : "workshop_terminal", notificationId = delivery.Id,
            computerId = instanceId, operationId = delivery.OperationId, threadId = notice.ThreadId, questionId = notice.QuestionId,
            state = notice.State, projectName = notice.ProjectName, sessionName = notice.SessionName
        }, WorkshopProtocol.Json);
        if (body.Length > 4096) throw new InvalidDataException("Push payload too large.");
        using var request = new HttpRequestMessage(HttpMethod.Post, "https://api.push.apple.com/3/device/" + device.Token) {
            Version = HttpVersion.Version20, VersionPolicy = HttpVersionPolicy.RequestVersionExact, Content = new ByteArrayContent(body)
        };
        request.Headers.TryAddWithoutValidation("authorization", "bearer " + providerToken);
        request.Headers.Add("apns-topic", "me.stackli.hako"); request.Headers.Add("apns-push-type", "alert");
        request.Headers.Add("apns-id", delivery.Id); request.Headers.Add("apns-collapse-id", delivery.Id);
        request.Headers.Add("apns-expiration", (delivery.CreatedAt + 900).ToString(System.Globalization.CultureInfo.InvariantCulture));
        using var response = await http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, token);
        return (int)response.StatusCode;
    }
    public async ValueTask DisposeAsync()
    {
        await stopping.CancelAsync();
        await Task.WhenAll(collecting, delivering);
        http.Dispose(); stopping.Dispose();
    }
}
