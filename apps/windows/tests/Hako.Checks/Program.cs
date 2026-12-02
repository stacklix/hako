using System;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Hako.Core;
using Hako.Platform;

internal static class Program
{
    private static void CheckServerCompatibility()
    {
        if (ServerCompatibility.WarningFor("""{"serverVersion":"0.11.0","minimumAgentVersion":"1.4.0"}"""u8, "1.4.0") is not null)
            throw new Exception("Agent rejected the current compatibility line");
        if (ServerCompatibility.WarningFor("""{"serverVersion":"0.2.4","minimumAgentVersion":"1.4.0"}"""u8, "1.4.0")?.EndsWith("请升级 服务端。", StringComparison.Ordinal) != true)
            throw new Exception("Agent accepted the retired server compatibility line");
        if (ServerCompatibility.WarningFor("""{"serverVersion":"0.11.0","minimumAgentVersion":"1.4.0"}"""u8, "1.1.3")?.EndsWith("请升级 Kage。", StringComparison.Ordinal) != true)
            throw new Exception("Agent accepted the retired Agent compatibility line");
        if (ServerCompatibility.WarningFor("""{"serverVersion":"0.11.0","minimumAgentVersion":"1.0.0"}"""u8, "1.0.0") is not null)
            throw new Exception("Agent rejected matching version floors");
        if (ServerCompatibility.WarningFor("""{"serverVersion":"0.11.110","minimumAgentVersion":"1.0.9"}"""u8, "1.0.10") is not null)
            throw new Exception("Agent did not compare compatible patch versions numerically");
        if (ServerCompatibility.WarningFor("""{"serverVersion":"0.11.0","minimumAgentVersion":"1.0.2"}"""u8, "1.0.1")?.EndsWith("请升级 Kage。", StringComparison.Ordinal) != true)
            throw new Exception("Agent accepted a patch version below the required floor");
        var outdatedAgent = ServerCompatibility.WarningFor("""{"serverVersion":"0.11.0","minimumAgentVersion":"1.1.0"}"""u8, "1.0.0");
        if (outdatedAgent?.EndsWith("请升级 Kage。", StringComparison.Ordinal) != true)
            throw new Exception("Agent did not warn about its own version floor");
        var outdatedServer = ServerCompatibility.WarningFor("""{"serverVersion":"0.0.9","minimumAgentVersion":"1.0.0"}"""u8, "1.0.0");
        if (outdatedServer?.EndsWith("请升级 服务端。", StringComparison.Ordinal) != true)
            throw new Exception("Agent did not warn about the server version floor");
        var newerAgent = ServerCompatibility.WarningFor("""{"serverVersion":"0.11.0","minimumAgentVersion":"1.9.0"}"""u8, "1.10.0");
        if (newerAgent?.EndsWith("请升级 服务端。", StringComparison.Ordinal) != true)
            throw new Exception("Agent accepted a newer minor version than the server supports");
        var newerServer = ServerCompatibility.WarningFor("""{"serverVersion":"0.12.0","minimumAgentVersion":"1.0.0"}"""u8, "1.0.0");
        if (newerServer?.EndsWith("请升级 Kage。", StringComparison.Ordinal) != true)
            throw new Exception("Agent accepted a newer server minor version");
        var both = ServerCompatibility.WarningFor("""{"serverVersion":"0.0.9","minimumAgentVersion":"1.1.0"}"""u8, "1.0.0");
        if (both != outdatedAgent + "\n\n" + outdatedServer)
            throw new Exception("Agent did not report both incompatible versions together");
        if (ServerCompatibility.WarningFor("""{"serverVersion":"0.11.0"}"""u8, "1.0.0")?.Contains("版本信息无效") != true)
            throw new Exception("Agent accepted incomplete version metadata");
    }

    private static async Task CheckServerVersionRecoveryAsync()
    {
        var checks = 0;
        var notices = new System.Collections.Generic.List<string?>();
        await ServerCompatibility.WaitAsync(() => Task.FromResult<string?>(++checks < 3 ? "Upgrade server" : null),
            notices.Add, TimeSpan.FromMilliseconds(5), CancellationToken.None);
        if (checks != 3 || notices.Count != 3 || notices[0] is null || notices[^1] is not null)
            throw new Exception("Compatibility polling did not wait for the upgrade and clear its warning.");
        using var cancelled = new CancellationTokenSource();
        var attempts = 0;
        try
        {
            await ServerCompatibility.WaitAsync(() => { attempts++; return Task.FromResult<string?>("Upgrade server"); },
                _ => cancelled.Cancel(), ServerCompatibility.PollInterval, cancelled.Token);
            throw new Exception("Stopping during a version wait allowed connection startup.");
        }
        catch (OperationCanceledException) when (cancelled.IsCancellationRequested) { }
        if (attempts != 1) throw new Exception("A stopped Agent continued polling for a server upgrade.");
        try
        {
            await ServerCompatibility.WaitAsync(() => throw new System.Net.Http.HttpRequestException("Unavailable"),
                _ => throw new Exception("A failed probe cleared the compatibility warning."), TimeSpan.Zero, CancellationToken.None);
            throw new Exception("A failed version probe allowed connection startup.");
        }
        catch (System.Net.Http.HttpRequestException) { }
        Console.WriteLine("PASS: server upgrade polling, warning removal, cancellation while waiting and failed version probes.");
    }

    private static async Task<int> Main(string[] args)
    {
        try
        {
            if (args.Length == 1 && args[0] == "workshop-artifacts") { await CodeWorkshopChecks.RunArtifactPagingAsync(); return 0; }
            if (args.Length == 1 && args[0] == "workshop-artifact-stream") { await CodeWorkshopChecks.RunArtifactPagingAsync(streaming: true); return 0; }
            if (args.Length == 4 && args[0] == "workshop-artifact-live") { await WorkshopArtifactPagingChecks.ReadLiveAsync(args[1], args[2], args[3]); return 0; }
            if (args.Length == 1 && args[0] == "--workshop-stdio-fixture") { WorkshopStdioChecks.Fixture(); return 0; }
            if (args.Length == 1 && args[0] == "--workshop-stdio-bounded") { await WorkshopStdioChecks.RunBoundedAsync(); return 0; }
            if (args.Length == 1 && args[0] == "workshop-stdio") { await WorkshopStdioChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "--workshop-worker-fixture") { await WorkshopWorkerChecks.FixtureAsync(); return 0; }
            if (args.Length == 1 && args[0] == "workshop-workers") { await WorkshopWorkerChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "workshop-worker-startup-live") { await WorkshopWorkerChecks.MeasureStartupAsync(); return 0; }
            if (args.Length == 1 && args[0] == "workshop-context") { await WorkshopContextChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "resource-history") { await ResourceHistoryChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "cli") { await CliChecks.RunAsync(); return 0; }
            if (args.Length == 2 && args[0] == "guardian") { await GuardianChecks.RunAsync(args[1]); return 0; }
            if (args.Length == 2 && args[0] == "guardian-install") { await AgentInstallationChecks.RunAsync(args[1]); return 0; }
            if (args.Length == 3 && args[0] == "guardian-install-ui") { await AgentInstallationChecks.UiFixtureAsync(args[1], args[2]); return 0; }
            if (args.Length == 2 && args[0] == "guardian-refresh") { await GuardianRefreshChecks.RunAsync(args[1]); return 0; }
            if (args.Length == 1 && args[0] == "lifecycle") { LifecycleChecks.Run(); return 0; }
            if (args.Length == 1 && args[0] == "workshop-quota") { await WorkshopQuotaChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "update-notifications") { await AgentUpdateNotificationChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "command-relay") { await CommandRelayChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "command-tasks") { await CommandTaskChecks.RunAsync(); return 0; }
            if (args.Length == 3 && args[0] == "command-host") { await CommandHostChecks.RunAsync(args[1], args[2]); return 0; }
            if (args.Length == 1 && args[0] == "proxy-removal") {
                CheckServerCompatibility();
                await CheckServerVersionRecoveryAsync();
                var manifest = JsonSerializer.SerializeToElement(AgentConnection.ModuleManifest(new { version = 1 }), AgentConnection.Json);
                if (manifest.TryGetProperty("proxy", out _) || manifest.GetProperty("workshop").GetProperty("version").GetInt32() != 1)
                    throw new Exception("Retired HTTP proxy advertised or workshop metadata lost");
                await AgentRequestChecks.RunAsync();
                Console.WriteLine("HTTP proxy retired; compatibility, workshop manifest and device command schema checks passed.");
                return 0;
            }
            if (args.Length == 1 && args[0] == "agent-requests") { await AgentRequestChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "workshop-cloud") { WorkshopConnectionLogChecks.Run(); await WorkshopCloudChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "services") { await ServiceMonitorChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "android") { await AndroidChecks.RunAsync(); return 0; }
            if (args.Length == 3 && args[0] == "android-status-live") { await AndroidChecks.ReadStatusLiveAsync(args[1], args[2]); return 0; }
            if (args.Length == 3 && args[0] == "android-live") { await AndroidChecks.ReadLiveAsync(args[1], args[2]); return 0; }
            if (args.Length == 3 && args[0] == "android-preview-live") { await AndroidChecks.PreviewLiveAsync(args[1], args[2]); return 0; }
            if (args.Length == 3 && args[0] == "android-video-live") { await AndroidVideoChecks.LiveAsync(args[1], args[2]); return 0; }
            if (args.Length == 4 && args[0] == "android-video-live") { await AndroidVideoChecks.LiveAsync(args[1], args[2], args[3]); return 0; }
            if (args.Length == 4 && args[0] == "android-navigation-live") { await AndroidVideoChecks.LiveAsync(args[1], args[2], args[3], navigation: true); return 0; }
            if (args.Length == 1 && args[0] == "processes") { await ProcessMetricsChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "guardian-broker") { await GuardianBrokerChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "registered-services")
            {
                using var services = new RegisteredServices();
                Console.WriteLine(JsonSerializer.Serialize(await services.ReadAsync(default), AgentConnection.Json));
                return 0;
            }
            if (args.Length == 1 && args[0] == "workshop-notifications") { await WorkshopNotificationChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "--codex-workshop-fixture") { await CodeWorkshopChecks.RunFixtureAsync(); return 0; }
            if (args.Length == 1 && args[0] == "--workshop-sidechat-fixture") { await WorkshopSidechatChecks.FixtureAsync(); return 0; }
            if (args.Length == 1 && args[0] == "workshop-sidechats") { await WorkshopSidechatChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "guardian-cancellation") { await GuardianCancellationChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "workshop-takeover") { await WorkshopTakeoverChecks.RunAsync(); return 0; }
            if (args.Length == 3 && args[0] == "--workshop-takeover-lock-fixture") { await WorkshopTakeoverChecks.FixtureAsync(args[1], args[2]); return 0; }
            if (args.Length == 3 && args[0] == "workshop-subagent-tasks-live") { await WorkshopSidechatChecks.ReadLiveTasksAsync(args[1], args[2]); return 0; }
            if (args.Length == 1 && args[0] == "code-workshop") { await CodeWorkshopChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "workshop-worktrees") { await WorkshopWorktreeChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "--workshop-worktrees-fixture") { await WorkshopWorktreeChecks.FixtureAsync(); return 0; }
            if (args.Length == 1 && args[0] == "workshop-files") { await WorkshopProjectFileChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "user-files") { await UserFileChecks.RunAsync(); return 0; }
            if (args.Length == 2 && args[0] == "user-files-live") { await UserFileChecks.ReadInstalledAsync(args[1]); return 0; }
            if (args.Length == 1 && args[0] == "binary-uploads") { await BinaryUploadChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "agent-direct") { await AgentDirectChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "agent-lan") { await AgentLanChecks.RunAsync(); return 0; }
            if (args.Length == 1 && args[0] == "capabilities") { await CapabilityChecks.RunAsync(); return 0; }
            if (args.Length == 2 && args[0] == "agent-lan-live") { await AgentLanChecks.RunInstalledAsync(args[1]); return 0; }
            if (args.Length == 2 && args[0] == "code-workshop-local")
            {
                await using var workshop = new CodeWorkshop(args[1]);
                var catalog = JsonSerializer.SerializeToElement(await workshop.CatalogAsync(JsonSerializer.SerializeToElement(new { }), default), AgentConnection.Json);
                var sessions = catalog.GetProperty("sessions");
                var count = 0;
                var compared = 0;
                foreach (var session in sessions.EnumerateArray().Take(2))
                {
                    var history = JsonSerializer.SerializeToElement(await workshop.HistoryAsync(JsonSerializer.SerializeToElement(new { threadId = session.GetProperty("id").GetString() }), default), AgentConnection.Json);
                    count += history.GetProperty("entries").GetArrayLength();
                    var last = history.GetProperty("entries").EnumerateArray().LastOrDefault(entry => CodexJson.Text(entry, "role") is "user" or "assistant");
                    if (CodexJson.Text(session, "state") == "completed" && last.ValueKind == JsonValueKind.Object &&
                        CodexJson.Text(session, "completionId") == CodexJson.Text(history, "completionId"))
                    {
                        var expected = CodexJson.Clip(string.Join(" ", CodexJson.Text(last, "text").Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)), 240);
                        if (CodexJson.Text(session, "preview") != expected) throw new Exception("Real catalog preview differs from the last chat message in history.");
                        compared++;
                    }
                }
                Console.WriteLine($"PASS: real Codex catalog ({catalog.GetProperty("applications").GetArrayLength()} applications, {sessions.GetArrayLength()} sessions); read {count} history entries, verified {compared} stable latest-message previews without sending a turn");
                return 0;
            }
            if (args.Length == 2 && args[0] == "code-workshop-local-turn" || args.Length == 3 && args[0] == "code-workshop-local-image-turn")
            {
                await using var workshop = new CodeWorkshop(args[1]);
                var catalog = JsonSerializer.SerializeToElement(await workshop.CatalogAsync(JsonSerializer.SerializeToElement(new { }), default), AgentConnection.Json);
                var application = catalog.GetProperty("applications").EnumerateArray().First(value => value.GetProperty("name").GetString() == "hako");
                var requestId = Guid.NewGuid().ToString();
                var input = new System.Collections.Generic.Dictionary<string, object>
                {
                    ["requestId"] = requestId, ["applicationId"] = application.GetProperty("id").GetString()!, ["name"] = "代码工坊接入验证",
                    ["message"] = "这是代码工坊接入验证。只回复 HAKO_WORKSHOP_OK，不读取或修改文件，不调用任何工具。"
                };
                if (args.Length == 3)
                {
                    var modelList = JsonSerializer.SerializeToElement(await workshop.ModelsAsync(JsonSerializer.SerializeToElement(new { }), default), AgentConnection.Json);
                    var model = modelList.GetProperty("models").EnumerateArray().First(value => value.GetProperty("isDefault").GetBoolean() && value.GetProperty("supportsImages").GetBoolean());
                    var bytes = File.ReadAllBytes(args[2]);
                    var digest = Convert.ToHexString(SHA256.HashData(bytes));
                    var imageId = Guid.NewGuid().ToString();
                    for (var offset = 0; offset < bytes.Length; offset += 9 * 1024)
                        await workshop.UploadImageAsync(JsonSerializer.SerializeToElement(new { uploadId = imageId, offset, total = bytes.Length, sha256 = digest,
                            content = Convert.ToBase64String(bytes, offset, Math.Min(9 * 1024, bytes.Length - offset)) }), default);
                    input["model"] = model.GetProperty("id").GetString()!;
                    input["permission"] = "auto";
                    input["imageIds"] = new[] { imageId };
                    input["message"] = "这是图片接入验证。看图判断背景主色，只回复 HAKO_IMAGE_BLUE 或 HAKO_IMAGE_RED，不调用工具、不读取或修改文件。";
                }
                await workshop.StartAsync(JsonSerializer.SerializeToElement(input), default);
                var deadline = DateTime.UtcNow.AddMinutes(2);
                while (DateTime.UtcNow < deadline)
                {
                    var page = JsonSerializer.SerializeToElement(await workshop.OperationAsync(JsonSerializer.SerializeToElement(new { operationId = requestId }), default), AgentConnection.Json);
                    var operation = page.GetProperty("operation");
                    var state = operation.GetProperty("state").GetString();
                    if (state == "completed")
                    {
                        if (!page.GetProperty("events").EnumerateArray().Any(value => CodexJson.Text(value, "text").Contains(args.Length == 3 ? "HAKO_IMAGE_BLUE" : "HAKO_WORKSHOP_OK")))
                            throw new Exception("Real Codex turn completed without the expected answer");
                        await using var metadata = await CodexAppServer.StartAsync(default);
                        await metadata.RequestAsync("thread/archive", new { threadId = operation.GetProperty("threadId").GetString() }, default);
                        Console.WriteLine("PASS: real Codex new thread, selected model/automatic review, image recognition or text, streamed answer, completion and writer release; test thread archived");
                        return 0;
                    }
                    if (state is "failed" or "unknown") throw new Exception("Real Codex turn failed: " + CodexJson.Text(operation, "message"));
                    if (state == "waiting") throw new Exception("Real Codex smoke test requested approval");
                    await Task.Delay(500);
                }
                throw new TimeoutException("Real Codex smoke turn did not complete");
            }
            if (args.Length > 0 && Path.GetFileName(args[0]) == "hako-launch-fixture.py")
            {
                Console.WriteLine("ready");
                await Task.Delay(TimeSpan.FromSeconds(30));
                return 0;
            }
            if (args.Length == 1 && args[0] == "network-listeners")
            {
                Console.WriteLine(JsonSerializer.Serialize(await new NetworkListeners().ReadAsync(CancellationToken.None), AgentConnection.Json));
                return 0;
            }
            if (args.Length == 1 && args[0] == "git-repositories")
            {
                await GitRepositoryChecks.RunAsync();
                return 0;
            }
            if (args.Length == 3 && args[0] == "codex-usage")
            {
                await using var usage = new CodexUsage(args[1], args[2]);
                Console.WriteLine(JsonSerializer.Serialize(await usage.CollectAsync(CancellationToken.None), AgentConnection.Json));
                return 0;
            }
            if (args.Length == 4 && args[0] == "agent")
            {
                await GuardianBrokerChecks.RunAgentAsync(args[1], args[2], args[3]);
                return 0;
            }
            CheckServerCompatibility();
            await CheckServerVersionRecoveryAsync();
            LifecycleChecks.Run();
            await GuardianCancellationChecks.RunAsync();
            await AgentUpdateNotificationChecks.RunAsync();
            await AgentRequestChecks.RunAsync();
            await GuardianBrokerChecks.RunAsync();
            WorkshopConnectionLogChecks.Run();
            await WorkshopCloudChecks.RunAsync();
            await WorkshopNotificationChecks.RunAsync();
            StartupChecks.Run();
            NetworkTrafficChecks.Run();
            await NetworkListenerChecks.RunAsync();
            await ProcessMetricsChecks.RunAsync();
            await ServiceMonitorChecks.RunAsync();
            await PythonProcessLaunchChecks.RunAsync();
            byte[] secret = RandomNumberGenerator.GetBytes(64);
            var encrypted = DataProtection.Protect(secret);
            if (CryptographicOperations.FixedTimeEquals(secret, encrypted) || !CryptographicOperations.FixedTimeEquals(secret, DataProtection.Unprotect(encrypted)))
                throw new Exception("DPAPI roundtrip failed");
            encrypted[encrypted.Length / 2] ^= 1;
            bool rejected = false;
            try { DataProtection.Unprotect(encrypted); } catch { rejected = true; }
            if (!rejected) throw new Exception("Tampered DPAPI data accepted");
            using var rsa = RSA.Create(2048);
            var data = RandomNumberGenerator.GetBytes(32);
            var signature = rsa.SignData(data, HashAlgorithmName.SHA256, RSASignaturePadding.Pss);
            if (!rsa.VerifyData(data, signature, HashAlgorithmName.SHA256, RSASignaturePadding.Pss)) throw new Exception("RSA signing failed");
            var generated = AgentKeys.GeneratePrivateKey();
            using var generatedPrivate = RSA.Create(); generatedPrivate.ImportFromPem(generated);
            if (generatedPrivate.KeySize != 3072) throw new Exception("Generated RSA key size is incorrect");
            var publicPem = AgentKeys.ExportPublicKey(generated);
            if (publicPem.Contains("PRIVATE KEY", StringComparison.Ordinal)) throw new Exception("Public export contains a private key");
            using var exportedPublic = RSA.Create(); exportedPublic.ImportFromPem(publicPem);
            var generatedSignature = generatedPrivate.SignData(data, HashAlgorithmName.SHA256, RSASignaturePadding.Pss);
            if (!exportedPublic.VerifyData(data, generatedSignature, HashAlgorithmName.SHA256, RSASignaturePadding.Pss)) throw new Exception("Exported public key does not match generated private key");
            using var imported = RSA.Create(); imported.ImportFromPem(AgentKeys.NormalizePrivateKey(generatedPrivate.ExportRSAPrivateKeyPem()));
            if (AgentSettings.KeyId(imported) != AgentSettings.KeyId(exportedPublic)) throw new Exception("Private import changed public key identity");
            var settings = new AgentSettings("https://example.com", "owner", rsa.ExportPkcs8PrivateKeyPem());
            settings.Validate();
            try { (settings with { Url = "http://example.com" }).Validate(); throw new Exception("Insecure public URL accepted"); }
            catch (ArgumentException) { }
            var dispatcher = new AgentDispatcher(new SystemMetrics());
            if (!dispatcher.Capabilities.SequenceEqual(new[] {
                new AgentCapability(AgentLanEndpoint.Command, 1),
                new AgentCapability("query.system.metrics", 1), new AgentCapability("query.codex.usage", 1),
                new AgentCapability("query.network.listeners", 1), new AgentCapability(ResourceHistory.Command, 1), new AgentCapability(ProcessMetrics.Command, 1),
                new AgentCapability("query.android.devices", 1),
                new AgentCapability("action.network.http.check", 1),
                new AgentCapability("action.git.commit", 1), new AgentCapability("action.git.push", 1),
                new AgentCapability("action.git.pull", 1),
                new AgentCapability("action.android.execute", 1), new AgentCapability("action.android.upload", 1), new AgentCapability("action.android.stream", 1),
                new AgentCapability("action.files.mutate", 1), new AgentCapability("action.files.write.begin", 1),
                new AgentCapability("action.files.write.chunk", 1), new AgentCapability("action.files.write.commit", 1),
                new AgentCapability("query.git.repositories", 1), new AgentCapability("query.git.repository", 1),
                new AgentCapability("query.git.operation", 1), new AgentCapability("query.git.remote", 1),
                new AgentCapability("query.android.device", 1), new AgentCapability("query.android.operations", 1),
                new AgentCapability("query.android.operation", 1), new AgentCapability("query.android.logs", 1),
                new AgentCapability("query.android.artifact", 1),
                new AgentCapability("query.android.preview", 1),
                new AgentCapability("query.files.list", 1), new AgentCapability("query.files.read", 1), new AgentCapability("query.files.operation", 1),
            }))
                throw new Exception("Agent capabilities do not match registered actions");
            if (!dispatcher.Capabilities.SequenceEqual(AgentDispatcher.MainCapabilities))
                throw new Exception("Guardian's forwarding manifest differs from the main dispatcher");
            await UserFileChecks.RunAsync();
            foreach (var method in new[] { RegisteredServices.Command, RegisteredServices.StartCommand })
            {
                try { await dispatcher.InvokeAsync(method, 1, JsonSerializer.SerializeToElement(new { }), default); throw new Exception("Main process accepted admin"); }
                catch (AgentActionException error) when (error.Code == "unsupported_method") { }
            }
            using var emptyParams = JsonDocument.Parse("{}");
            using var invalidParams = JsonDocument.Parse("{\"unexpected\":true}");
            using var arrayParams = JsonDocument.Parse("[]");
            foreach (var parameters in new[] { invalidParams.RootElement, arrayParams.RootElement })
            {
                try { await dispatcher.InvokeAsync("query.system.metrics", 1, parameters, CancellationToken.None); throw new Exception("Invalid action params accepted"); }
                catch (AgentActionException e) when (e.Code == "invalid_params") { }
            }
            try { await dispatcher.InvokeAsync("future.unsupported", 1, emptyParams.RootElement, CancellationToken.None); throw new Exception("Unknown action accepted"); }
            catch (AgentActionException e) when (e.Code == "unsupported_method") { }
            await ResourceHistoryChecks.RunAsync();
            Metrics? observedMetrics = null;
            dispatcher.MetricsReceived += value => observedMetrics = value;
            var metrics = (Metrics)(await dispatcher.InvokeAsync("query.system.metrics", 1, emptyParams.RootElement, CancellationToken.None))!;
            if (observedMetrics != metrics) throw new Exception("Remote sampling did not update local metrics");
            if (metrics.CpuUsagePercent < 0 || metrics.CpuUsagePercent > 100 || metrics.MemoryUsagePercent <= 0 ||
                metrics.MemoryUsagePercent > 100 || metrics.MemoryUsedBytes > metrics.MemoryTotalBytes || metrics.SampleWindowMs < 900)
                throw new Exception("Invalid real system metrics");
            if (metrics.Network is null || (metrics.Network.Available &&
                (metrics.Network.DownloadBytesPerSecond is not >= 0 || metrics.Network.UploadBytesPerSecond is not >= 0)))
                throw new Exception("Network metrics were not included in the system query");
            if (metrics.Disk is not { } disk || disk.Volumes.Any(volume => volume.TotalBytes == 0 || volume.UsedBytes > volume.TotalBytes) ||
                (disk.ReadBytesPerSecond is double read && (!double.IsFinite(read) || read < 0)) ||
                (disk.WriteBytesPerSecond is double write && (!double.IsFinite(write) || write < 0)))
                throw new Exception("Disk metrics are missing or invalid");
            Console.WriteLine($"PASS: real disk sample, volumes={disk.Volumes.Length}, read B/s={disk.ReadBytesPerSecond}, write B/s={disk.WriteBytesPerSecond}");
            Console.WriteLine($"PASS: DPAPI tamper detection, RSA generation/public export/import, RSA-PSS, URL validation, action dispatcher/capabilities/params, real CPU {metrics.CpuUsagePercent:F1}%, memory {metrics.MemoryUsagePercent:F1}%");
            await CapabilityChecks.RunAsync();
            await GitRepositoryChecks.RunAsync();
            await CodexUsageChecks.RunAsync();
            await CliChecks.RunAsync();
            return 0;
        }
        catch (Exception error) { Console.Error.WriteLine(error); return 1; }
    }
}
