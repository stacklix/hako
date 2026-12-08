using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Hako.Core;
using Hako.Platform;

internal static class WorkshopUpdateResumeChecks
{
    private static void Check(bool value, string message) { if (!value) throw new Exception(message); }
    internal static async Task RunIsolatedAsync()
    {
        var directory = Path.Combine(Path.GetTempPath(), "hako-update-resume-" + Guid.NewGuid().ToString("N"));
        var code = Path.Combine(directory, "Code"); var project = Path.Combine(code, "fixture");
        Directory.CreateDirectory(Path.Combine(project, ".git"));
        Task<CodexAppServer> Start(CancellationToken token, string scenario)
        {
            var info = new ProcessStartInfo(Environment.ProcessPath!);
            if (Path.GetFileNameWithoutExtension(Environment.ProcessPath!).Equals("dotnet", StringComparison.OrdinalIgnoreCase))
                info.ArgumentList.Add(typeof(Program).Assembly.Location);
            info.ArgumentList.Add("--codex-workshop-fixture");
            info.Environment["CODEX_WINDOWS_REGISTERED_CORE"] = "1";
            info.Environment["HAKO_CODEX_TEST_PROJECT"] = project;
            info.Environment["HAKO_CODEX_TEST_SCENARIO"] = scenario;
            return CodexAppServer.StartAsync(token, info);
        }
        try { await RunAsync(directory, code, project, "11111111-1111-4111-8111-111111111111",
            token => Start(token, "update-resume"), token => Start(token, "recovery-older")); }
        finally {
            var resolved = Path.GetFullPath(directory);
            if (Path.GetDirectoryName(resolved) == Path.TrimEndingDirectorySeparator(Path.GetFullPath(Path.GetTempPath())) && Path.GetFileName(resolved).StartsWith("hako-update-resume-", StringComparison.Ordinal))
                Directory.Delete(resolved, true);
        }
    }
    internal static async Task RunAsync(string directory, string code, string project, string thread,
        Func<CancellationToken, Task<CodexAppServer>> start, Func<CancellationToken, Task<CodexAppServer>> newer)
    {
        var inputFile = Path.Combine(project, ".update-inputs.jsonl");
        var statusFile = Path.Combine(project, ".summary-status");
        await using var catalog = new CodeWorkshop(Path.Combine(directory, "update-catalog"), code, directory, start);
        var application = JsonSerializer.SerializeToElement(await catalog.CatalogAsync(JsonSerializer.SerializeToElement(new { }), default), WorkshopProtocol.Json)
            .GetProperty("applications")[0].GetProperty("id").GetString()!;
        foreach (var scenario in new[] { "resume", "completed", "queued", "completed-queued", "stopped", "stopped-after-capture", "stopped-after-restart", "failed-update", "incomplete-update", "crash", "busy", "new-message", "new-turn", "failed-turn" })
        {
            File.WriteAllText(statusFile, scenario.StartsWith("completed") ? "completed" : scenario == "failed-turn" ? "failed" : "interrupted");
            if (File.Exists(inputFile)) File.Delete(inputFile);
            var profile = Path.Combine(directory, "update-" + scenario);
            var storage = Path.Combine(profile, "code-workshop"); Directory.CreateDirectory(storage);
            var original = new WorkshopJob {
                Id = Guid.NewGuid().ToString("D"), ApplicationId = application, Cwd = project,
                ThreadId = thread, TurnId = "fixture-turn", Submitted = true, State = "running",
                InputMessage = "Original request must never be resent", QueueOrder = 100,
                UserStopped = scenario == "stopped", Model = "fixture-vision", Permission = "auto",
                ServiceTier = "priority", ReasoningEffort = "high", CollaborationMode = "default"
            };
            void Save(WorkshopJob job) => File.WriteAllBytes(Path.Combine(storage, job.Id + ".json"), JsonSerializer.SerializeToUtf8Bytes(job, WorkshopProtocol.Json));
            Save(original);
            WorkshopJob? queued = null;
            if (scenario is "queued" or "completed-queued")
            {
                queued = new WorkshopJob { Id = Guid.NewGuid().ToString("D"), RootId = original.Id,
                    ThreadId = thread, Cwd = project, ApplicationId = application, State = "queued", QueueOrder = 200,
                    InputMessage = "Queued user message", Model = original.Model, Permission = "auto", CollaborationMode = "default",
                    ServiceTier = original.ServiceTier, ReasoningEffort = original.ReasoningEffort };
                Save(queued);
            }
            var updateId = Guid.NewGuid().ToString("D").ToUpperInvariant();
            var started = AgentUpdateNotifications.Create(updateId, "started", "1.8.7", "1.8.8", false);
            if (scenario != "crash")
            {
                WorkshopUpdateResume.Record(profile, started);
                WorkshopUpdateResume.Record(profile, started); // Duplicate update notices retain the original capture.
                if (scenario == "stopped-after-capture") { original.UserStopped = true; Save(original); }
                if (scenario != "incomplete-update") WorkshopUpdateResume.Record(profile, started with { Stage = scenario == "failed-update" ? "failed" : "completed", Running = true });
            }
            if (scenario == "new-message") Save(new WorkshopJob { Id = Guid.NewGuid().ToString("D"), RootId = original.Id,
                ApplicationId = application, Cwd = project, ThreadId = thread, State = "paused", QueueOrder = 300 });
            var writerFree = scenario is not ("busy" or "stopped-after-restart");
            await using var service = new CodeWorkshop(storage, code, directory, scenario == "new-turn" ? newer : start,
                readWriter: _ => writerFree ? CodexWriterState.Free : CodexWriterState.Held);
            await service.ResumeAfterUpdateAsync(default);
            if (scenario == "stopped-after-restart")
            {
                await service.StopAsync(JsonSerializer.SerializeToElement(new { operationId = original.Id }), default);
                writerFree = true; await service.ResumeAfterUpdateAsync(default);
            }
            if (scenario == "busy")
            {
                Check(!File.Exists(inputFile), "Update recovery competed with an existing thread writer");
                writerFree = true; await service.ResumeAfterUpdateAsync(default);
            }
            var expected = scenario switch { "queued" => 2, "completed-queued" or "resume" or "busy" => 1, _ => 0 };
            var deadline = DateTime.UtcNow.AddSeconds(12);
            while (expected > 0 && DateTime.UtcNow < deadline)
            {
                var operation = JsonSerializer.SerializeToElement(await service.OperationAsync(JsonSerializer.SerializeToElement(new { operationId = original.Id }), default), WorkshopProtocol.Json).GetProperty("operation");
                var state = CodexJson.Text(operation, "state");
                if (state == "completed") break;
                if (state is "failed" or "unknown") throw new Exception("Update resume failed in " + scenario + ": " + CodexJson.Text(operation, "message") + "; " +
                    File.ReadAllText(Path.Combine(storage, "queries.jsonl")));
                await Task.Delay(25);
            }
            await service.ResumeAfterUpdateAsync(default);
            var inputs = File.Exists(inputFile) ? File.ReadAllLines(inputFile).Select(line => JsonSerializer.Deserialize<JsonElement>(line)).ToArray() : [];
            Check(inputs.Length == expected, "Unexpected continuation count for " + scenario + ": " + inputs.Length);
            Check(inputs.All(input => !input.GetRawText().Contains(original.InputMessage)), "Update recovery resent the original prompt");
            if (scenario is "resume" or "busy" or "queued")
            {
                Check(CodexJson.Text(inputs[0], "clientUserMessageId") == WorkshopUpdateResume.ContinuationId(updateId.ToLowerInvariant(), original.Id) &&
                    CodexJson.Text(inputs[0], "model") == original.Model && CodexJson.Text(inputs[0], "serviceTier") == original.ServiceTier &&
                    CodexJson.Text(inputs[0], "effort") == original.ReasoningEffort, "Update continuation lost its stable identity or execution settings");
                Check(WorkshopUpdateResume.ReadJson<WorkshopJob>(Path.Combine(storage, original.Id + ".json"))!.State == "interrupted",
                    "A resumed task retained stale uncertainty that could block later message actions");
            }
            if (queued is not null) Check(CodexJson.Text(inputs[^1], "clientUserMessageId") == queued.Id, "Queued message was lost or reordered");
        }
        File.Delete(statusFile); if (File.Exists(inputFile)) File.Delete(inputFile);
        Console.WriteLine("PASS: controlled updates resume interrupted turns and queued messages once; completion, user stop, new intent, failed updates and ordinary crashes do not replay work.");
    }
}
