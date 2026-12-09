using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Hako.Core;
using Hako.Platform;

internal static class ServiceMonitorChecks
{
    private sealed class Handler(Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> send) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token) => send(request, token);
    }
    private sealed class UnreadBody : HttpContent
    {
        protected override Task SerializeToStreamAsync(Stream stream, TransportContext? context) => throw new Exception("Probe read response body");
        protected override bool TryComputeLength(out long length) { length = 0; return false; }
    }
    private static ListenerPort Port(int port, string address = "127.0.0.1", string protocol = "TCP") =>
        new(protocol, port, [new(123, "fixture", null, null, [address])]);

    public static async Task RunAsync()
    {
        var directory = Path.Combine(Path.GetTempPath(), "hako-services-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var registry = Path.Combine(directory, "server.json");
        var startup = Path.Combine(directory, "startups");
        var now = DateTimeOffset.UtcNow.ToString("O");
        ListenerSnapshot listeners = new(now, [], []);
        var expectedProbePath = "/";
        using var monitor = new RegisteredServices(registry, _ => Task.FromResult(listeners), new Handler(async (request, token) =>
        {
            if (request.Method != HttpMethod.Get || request.RequestUri!.AbsolutePath != expectedProbePath || request.Headers.Authorization is not null)
                throw new Exception("Probe must be a credential-free GET of the configured path");
            var port = request.RequestUri.Port;
            if (port == 8106) await Task.Delay(Timeout.Infinite, token);
            if (port == 8104) throw new HttpRequestException("fixture connection refused");
            if (port == 8103 && request.RequestUri.Host != "192.168.0.10") throw new Exception("LAN-only listener was probed through loopback");
            if (port == 8105 && request.RequestUri.Host != "[::1]") throw new Exception("IPv6 wildcard was not mapped to IPv6 loopback");
            return new HttpResponseMessage((HttpStatusCode)(port == 8101 ? 404 : port == 8102 ? 503 : port == 8108 ? 302 : 200)) { Content = new UnreadBody() };
        }), TimeSpan.FromMilliseconds(100), startup);
        async Task Registry(object[] services) => await File.WriteAllTextAsync(registry, JsonSerializer.Serialize(new { version = 1, services }));
        async Task ExpectError(string code, Func<Task> action)
        {
            try { await action(); throw new Exception("Expected " + code); }
            catch (AgentActionException error) when (error.Code == code) { }
        }
        try
        {
            await ExpectError("registry_missing", async () => await monitor.ReadAsync(default));
            await Registry([]);
            if ((await monitor.ReadAsync(default)).Services.Length != 0) throw new Exception("Empty registry was not preserved");
            await Registry(Enumerable.Range(8100, 8).Select(port => (object)new { name = "service-" + port, port,
                description = "fixture", startCommand = "throw 'not for monitoring'", stopCommand = "throw 'private shutdown'", script = "private", token = "not-exported" }).ToArray());
            listeners = new(now, [Port(8100), Port(8101), Port(8102), Port(8103, "192.168.0.10"), Port(8104), Port(8105, "::"), Port(8106), Port(8107, protocol: "UDP")], []);
            var snapshot = await monitor.ReadAsync(default);
            var expected = new[] { "responding", "responding", "http_error", "responding", "unreachable", "responding", "unreachable", "stopped" };
            if (!snapshot.Services.Select(service => service.Status).SequenceEqual(expected))
                throw new Exception("Service status classification failed: " + string.Join(",", snapshot.Services.Select(service => service.Status)));
            if (!snapshot.Services[^1].CanStart || snapshot.Services.Take(7).Any(service => service.CanStart))
                throw new Exception("Only stopped registered services may be started");
            if (snapshot.Services[^1].CanStop || snapshot.Services.Take(7).Any(service => !service.CanStop))
                throw new Exception("Only listening services with a stop command may be stopped");
            var serialized = JsonSerializer.Serialize(snapshot, AgentConnection.Json);
            if (serialized.Contains("not-exported") || serialized.Contains("not for monitoring") || serialized.Contains("private"))
                throw new Exception("Private registry fields or commands leaked into monitoring payload");
            listeners = new(now, [], ["TCP IPv6 端口读取失败，结果可能不完整。"]);
            if ((await monitor.ReadAsync(default)).Services.Any(service => service.Status != "unknown" || service.CanStart))
                throw new Exception("An incomplete listener table must not mark services stopped/startable");
            foreach (var path in new[] { "/health", "/status/ready" })
            {
                expectedProbePath = path;
                await Registry(new[] { 8100, 8101, 8102, 8108 }.Select(port => (object)new { name = "health-" + port, port, healthPath = path }).ToArray());
                listeners = new(now, [Port(8100), Port(8101), Port(8102), Port(8108)], []);
                var health = await monitor.ReadAsync(default);
                if (!health.Services.Select(service => service.Status).SequenceEqual(["responding", "responding", "http_error", "responding"])
                    || health.Services.Any(service => !service.Http!.Url.EndsWith(path, StringComparison.Ordinal)))
                    throw new Exception("Health probes must use the registered path without changing HTTP status semantics or falling back to root");
            }
            expectedProbePath = "/";
            foreach (var path in new object?[] { null, 7, "", "health", "http://example.org/health", "//example.org/health", "/\\example.org", "/health?token=private", "/health#fragment", "/health\r\nInjected: value", "/" + new string('x', 1000) })
            {
                await Registry([new { name = "invalid-health", port = 8100, healthPath = path }]);
                await ExpectError("registry_invalid", async () => await monitor.ReadAsync(default));
            }
            foreach (var json in new[] { "{", "{\"version\":\"1\",\"services\":[]}", "{\"version\":2,\"services\":[]}",
                "{\"version\":1,\"services\":[{\"name\":\"bad\",\"port\":65536}]}",
                "{\"version\":1,\"services\":[{\"name\":\"same\",\"port\":1},{\"name\":\"same\",\"port\":2}]}" })
            {
                await File.WriteAllTextAsync(registry, json);
                await ExpectError("registry_invalid", async () => await monitor.ReadAsync(default));
            }
            await File.WriteAllTextAsync(registry, new string(' ', 256 * 1024 + 1));
            await ExpectError("registry_invalid", async () => await monitor.ReadAsync(default));
            await ServiceCommandChecks.RunAsync(directory);
            var marker = Path.Combine(directory, "launches.txt");
            var release = Path.Combine(directory, "release-startup.txt");
            await Registry([new { name = "launch", port = 8100, startCommand = ServiceCommandChecks.Command("hold", marker, release), workingDirectory = directory }]);
            var originalRegistry = await File.ReadAllBytesAsync(registry);
            listeners = new(now, [], []);
            using var cancelled = new CancellationTokenSource(); cancelled.Cancel();
            try { await monitor.ReadAsync(cancelled.Token); throw new Exception("Cancelled query completed"); }
            catch (OperationCanceledException) { }
            var parameters = JsonSerializer.SerializeToElement(new { name = "launch", requestId = Guid.NewGuid().ToString("D") });
            if ((await monitor.StartAsync(parameters, default)).State != "starting") throw new Exception("Direct startup was not submitted");
            var repeated = await monitor.StartAsync(JsonSerializer.SerializeToElement(new { name = "launch", requestId = Guid.NewGuid().ToString("D") }), default);
            if (repeated.State != "starting") throw new Exception("Concurrent start was not deduplicated");
            await File.WriteAllTextAsync(release, "release");
            var deadline = DateTime.UtcNow.AddSeconds(10);
            while (DateTime.UtcNow < deadline && (await monitor.ReadAsync(default)).Services[0].Startup?.State == "starting") await Task.Delay(50);
            if ((await monitor.ReadAsync(default)).Services[0] is not { CanStart: true, Startup.State: "exited" }
                || !File.Exists(marker) || File.ReadAllLines(marker).Length != 1) throw new Exception("Direct startup completion failed");
            if ((await monitor.StartAsync(parameters, default)).State != "exited" || File.ReadAllLines(marker).Length != 1)
                throw new Exception("In-memory request replay executed twice");
            if (!(await File.ReadAllBytesAsync(registry)).SequenceEqual(originalRegistry)) throw new Exception("Startup wrote runtime state to the registry");
            using var reopened = new RegisteredServices(registry, _ => Task.FromResult(listeners), startupDirectory: startup);
            if ((await reopened.ReadAsync(default)).Services[0] is not { CanStart: true, Startup: null, Shutdown: null })
                throw new Exception("A new monitor read persisted execution state");
            listeners = new(now, [Port(8100)], []);
            if ((await reopened.StartAsync(JsonSerializer.SerializeToElement(new { name = "launch", requestId = Guid.NewGuid().ToString("D") }), default)).State != "already_listening")
                throw new Exception("After restart the live port must still prevent duplicate startup");
            await ExpectError("invalid_params", async () => await monitor.StartAsync(JsonSerializer.SerializeToElement(new { name = "launch", requestId = Guid.NewGuid().ToString("D"), command = "injected" }), default));
            await ExpectError("service_not_registered", async () => await monitor.StartAsync(JsonSerializer.SerializeToElement(new { name = "absent", requestId = Guid.NewGuid().ToString("D") }), default));
            listeners = new(now, [], []);
            await Registry([new { name = "no-command", port = 8100 }]);
            await ExpectError("start_command_missing", async () => await monitor.StartAsync(JsonSerializer.SerializeToElement(new { name = "no-command", requestId = Guid.NewGuid().ToString("D") }), default));
            listeners = new(now, [Port(8100)], []);
            await ExpectError("stop_command_missing", async () => await monitor.StopAsync(JsonSerializer.SerializeToElement(new { name = "no-command", requestId = Guid.NewGuid().ToString("D") }), default));
            var stopMarker = Path.Combine(directory, "stops.txt");
            var stopRelease = Path.Combine(directory, "release-stop.txt");
            await Registry([new { name = "stop", port = 8100, startCommand = ServiceCommandChecks.Command("exit", "7"), stopCommand = ServiceCommandChecks.Command("hold", stopMarker, stopRelease), workingDirectory = directory }]);
            var stopParameters = JsonSerializer.SerializeToElement(new { name = "stop", requestId = Guid.NewGuid().ToString("D") });
            await ExpectError("invalid_params", async () => await monitor.StopAsync(JsonSerializer.SerializeToElement(new { name = "stop", requestId = Guid.NewGuid().ToString("D"), command = "injected" }), default));
            listeners = new(now, [], ["TCP fixture unavailable"]);
            await ExpectError("listener_unavailable", async () => await monitor.StopAsync(stopParameters, default));
            listeners = new(now, [], []);
            if ((await monitor.StopAsync(stopParameters, default)).State != "already_stopped" || File.Exists(stopMarker)) throw new Exception("Stopped port executed shutdown");
            listeners = new(now, [Port(8100)], []);
            if ((await monitor.StopAsync(stopParameters, default)).State != "already_stopped") throw new Exception("Replayed no-op stop affected a newly started service");
            stopParameters = JsonSerializer.SerializeToElement(new { name = "stop", requestId = Guid.NewGuid().ToString("D") });
            if ((await monitor.StopAsync(stopParameters, default)).State != "stopping") throw new Exception("Direct shutdown not submitted");
            if ((await monitor.StopAsync(JsonSerializer.SerializeToElement(new { name = "stop", requestId = Guid.NewGuid().ToString("D") }), default)).State != "stopping"
                || (await monitor.ReadAsync(default)).Services[0].CanStop) throw new Exception("Concurrent shutdown was not deduplicated");
            listeners = new(now, [], []);
            if ((await monitor.ReadAsync(default)).Services[0].CanStart
                || (await monitor.StartAsync(JsonSerializer.SerializeToElement(new { name = "stop", requestId = Guid.NewGuid().ToString("D") }), default)).State != "stopping")
                throw new Exception("Startup was allowed while shutdown was pending");
            await File.WriteAllTextAsync(stopRelease, "release");
            deadline = DateTime.UtcNow.AddSeconds(10);
            while (DateTime.UtcNow < deadline && (await monitor.ReadAsync(default)).Services[0].Shutdown?.State == "stopping") await Task.Delay(50);
            if ((await monitor.ReadAsync(default)).Services[0] is not { CanStart: true, Shutdown.State: "exited" }
                || !File.Exists(stopMarker) || File.ReadAllLines(stopMarker).Length != 1) throw new Exception("Shutdown completion failed");
            if ((await monitor.StopAsync(stopParameters, default)).State != "exited") throw new Exception("Shutdown replay was not deduplicated");
            listeners = new(now, [Port(8100)], []);
            await Registry([new { name = "failed-stop", port = 8100, stopCommand = ServiceCommandChecks.Command("exit", "7"), workingDirectory = directory }]);
            await monitor.StopAsync(JsonSerializer.SerializeToElement(new { name = "failed-stop", requestId = Guid.NewGuid().ToString("D") }), default);
            deadline = DateTime.UtcNow.AddSeconds(10);
            while (DateTime.UtcNow < deadline && (await monitor.ReadAsync(default)).Services[0].Shutdown?.State == "stopping") await Task.Delay(50);
            if ((await monitor.ReadAsync(default)).Services[0] is not { CanStop: true, Shutdown.State: "failed" }) throw new Exception("Failed shutdown hid its error or prevented retry");
            var managedMarker = Path.Combine(directory, "managed-process.txt");
            await Registry([new { name = "managed", port = 8100,
                startCommand = ServiceCommandChecks.Command("hold", managedMarker, Path.Combine(directory, "never-release.txt")),
                stopCommand = ServiceCommandChecks.Command("stop", managedMarker), workingDirectory = directory }]);
            listeners = new(now, [], []);
            await monitor.StartAsync(JsonSerializer.SerializeToElement(new { name = "managed", requestId = Guid.NewGuid().ToString("D") }), default);
            deadline = DateTime.UtcNow.AddSeconds(10);
            while (!File.Exists(managedMarker) && DateTime.UtcNow < deadline) await Task.Delay(50);
            listeners = new(now, [Port(8100)], []);
            await monitor.StopAsync(JsonSerializer.SerializeToElement(new { name = "managed", requestId = Guid.NewGuid().ToString("D") }), default);
            deadline = DateTime.UtcNow.AddSeconds(10);
            while (DateTime.UtcNow < deadline && (await monitor.ReadAsync(default)).Services[0].Shutdown?.State == "stopping") await Task.Delay(50);
            listeners = new(now, [], []);
            if ((await monitor.ReadAsync(default)).Services[0] is not { CanStart: true, Startup.State: "exited", Shutdown.State: "exited" })
                throw new Exception("An explicitly stopped process was incorrectly reported as a startup failure");
            listeners = new(now, [], []);
            foreach (var command in new[] { "& 'not-a-direct-program'", "missing-hako-fixture-program.exe", "node\nexit" })
            {
                await Registry([new { name = "invalid-command", port = 8100, startCommand = command, workingDirectory = directory }]);
                await ExpectError("start_failed", async () => await monitor.StartAsync(JsonSerializer.SerializeToElement(new { name = "invalid-command", requestId = Guid.NewGuid().ToString("D") }), default));
            }
            if (Directory.GetFiles(startup, "*", SearchOption.AllDirectories).Any(path => Path.GetExtension(path) != ".log"))
                throw new Exception("Service execution persisted runtime state instead of output logs only");
            Console.WriteLine("PASS: registry privacy/validation, direct start/stop, in-memory replay, live-port protection, failure handling and no runtime state files");
        }
        finally
        {
            var expectedRoot = Path.GetFullPath(Path.GetTempPath()) + "hako-services-";
            if (!Path.GetFullPath(directory).StartsWith(expectedRoot, StringComparison.OrdinalIgnoreCase)) throw new Exception("Unsafe fixture cleanup");
            Directory.Delete(directory, true);
        }
    }
}
