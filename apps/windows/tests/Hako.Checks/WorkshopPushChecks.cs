using System;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading;
using System.Threading.Channels;
using System.Threading.Tasks;
using Hako.Platform;

internal static class WorkshopPushChecks
{
    private sealed class Dispatcher : IWorkshopDispatcher
    {
        internal readonly Channel<WorkshopTerminal> Events = Channel.CreateUnbounded<WorkshopTerminal>();
        internal int Acknowledged;
        public void SetNotificationScope(string? scope) { if (scope?.StartsWith("direct:") != true) throw new Exception("Push depended on a cloud account"); }
        public async Task WatchTerminalsAsync(string scope, Func<WorkshopTerminal, Task> publish, CancellationToken token)
        { await foreach (var item in Events.Reader.ReadAllAsync(token)) await publish(item); }
        public Task AcknowledgeTerminalAsync(string scope, string id, string questionId, CancellationToken token)
        { Interlocked.Increment(ref Acknowledged); return Task.CompletedTask; }
        public Task<object?> CallAsync(string method, JsonElement parameters, CancellationToken token) => throw new NotSupportedException();
        public Task WatchAsync(JsonElement parameters, Func<JsonElement, Task> publish, CancellationToken token) => throw new NotSupportedException();
    }
    private static async Task Until(Func<bool> condition)
    {
        var deadline = DateTime.UtcNow.AddSeconds(8);
        while (!condition() && DateTime.UtcNow < deadline) await Task.Delay(20);
        if (!condition()) throw new Exception("Notification transition did not complete");
    }
    internal static async Task RunAsync()
    {
        var root = Path.Combine(Path.GetTempPath(), "hako-direct-push-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            var source = Path.Combine(root, "source"); Directory.CreateDirectory(source);
            using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
            var pem = key.ExportPkcs8PrivateKeyPem();
            var keyFile = Path.Combine(source, "key.p8"); File.WriteAllText(keyFile, pem);
            var config = Path.Combine(source, "config.json");
            File.WriteAllText(config, JsonSerializer.Serialize(new { keyId = "ABCDEFGHIJ", teamId = "0123456789", keyFile }));
            var sourceHash = SHA256.HashData(File.ReadAllBytes(keyFile));
            WorkshopPushService.Import(root, config);
            if (!SHA256.HashData(File.ReadAllBytes(keyFile)).SequenceEqual(sourceHash) ||
                Encoding.UTF8.GetString(File.ReadAllBytes(Path.Combine(root, "workshop-apns.dat"))).Contains("PRIVATE KEY"))
                throw new Exception("Credential import changed source or stored plaintext private key");
            var dispatcher = new Dispatcher();
            var installation = Guid.NewGuid().ToString("D");
            var instance = Guid.NewGuid().ToString("D");
            var operation = Guid.NewGuid().ToString("D");
            var sent = 0;
            await using (var service = new WorkshopPushService(root, dispatcher, instance, (_, delivery, _) =>
            {
                if (delivery.OperationId != operation) throw new Exception("Outbox lost operation identity");
                Interlocked.Increment(ref sent); return Task.FromResult(503);
            }))
            {
                _ = await service.CallAsync("notifications.register", JsonSerializer.SerializeToElement(new {
                    installationId = installation, deviceToken = new string('a', 64)
                }), default);
                var notice = new WorkshopTerminal(operation, "completed", DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), "Project", "Session", "Completed", ThreadId: Guid.NewGuid().ToString());
                await dispatcher.Events.Writer.WriteAsync(notice); await dispatcher.Events.Writer.WriteAsync(notice);
                await Until(() => dispatcher.Acknowledged == 2 && Volatile.Read(ref sent) == 1);
            }
            var path = Path.Combine(root, "workshop-push.dat");
            var state = JsonNode.Parse(DataProtection.Unprotect(File.ReadAllBytes(path)))!.AsObject();
            var deliveries = state["deliveries"]!.AsObject();
            if (deliveries.Count != 1 || deliveries.First().Value!["done"]!.GetValue<bool>()) throw new Exception("Duplicate event or failed push was incorrectly acknowledged as delivered");
            deliveries.First().Value!["retryAt"] = 0; // Simulate the persisted retry deadline becoming due.
            File.WriteAllBytes(path, DataProtection.Protect(Encoding.UTF8.GetBytes(state.ToJsonString())));
            var delivered = 0;
            await using (var reopened = new WorkshopPushService(root, new Dispatcher(), instance, (_, delivery, _) =>
            {
                if (delivery.OperationId != operation || delivery.Event.Summary != "Completed") throw new Exception("Restart lost notification payload");
                Interlocked.Increment(ref delivered); return Task.FromResult(200);
            }))
            {
                await Until(() => Volatile.Read(ref delivered) == 1);
                var reply = JsonSerializer.SerializeToElement(await reopened.CallAsync("notifications.disable", JsonSerializer.SerializeToElement(new { installationId = installation }), default), WorkshopProtocol.Json);
                if (reply.GetProperty("enabled").GetBoolean()) throw new Exception("Disabling notifications was not persisted");
            }
            var resent = 0;
            await using (var reopened = new WorkshopPushService(root, new Dispatcher(), instance, (_, _, _) => { Interlocked.Increment(ref resent); return Task.FromResult(200); }))
            {
                await Task.Delay(1200);
                var reply = JsonSerializer.SerializeToElement(await reopened.CallAsync("notifications.status", JsonSerializer.SerializeToElement(new { installationId = installation }), default), WorkshopProtocol.Json);
                if (reply.GetProperty("enabled").GetBoolean() || !reply.GetProperty("configured").GetBoolean()) throw new Exception("Restart lost independent preferences/credentials");
                if (Volatile.Read(ref resent) != 0) throw new Exception("Delivered push resent after restart");
            }
            Console.WriteLine("PASS: account-free APNs registration, encrypted credential import, event deduplication, durable failed delivery/restart recovery and disabling");
        }
        finally { Directory.Delete(root, true); }
    }
}
