using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Hako.Core;
using Hako.Platform;

internal static class WorkshopBuildChecks
{
    private static void Check(bool condition, string message) { if (!condition) throw new Exception(message); }
    private static JsonElement Json(object value) => JsonSerializer.SerializeToElement(value, WorkshopProtocol.Json);
    private static async Task Wait(Func<bool> condition)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        while (!condition()) await Task.Delay(20, timeout.Token);
    }
    private static string State(WorkshopBuilds builds, string id) => Json(builds.Status(id)).GetProperty("requests")[0].GetProperty("state").GetString()!;
    private static WorkshopBuildQueue Queue(bool running = false, bool queued = false) => new(DateTimeOffset.UtcNow, "fixture", null,
        running ? [new("running", "current", "fixture", "running")] : [],
        queued ? [new("next", "current", "fixture", "queued")] : [], [], [], []);

    public static async Task RunAsync()
    {
        var root = Path.Combine(Path.GetTempPath(), "hako-build-check-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            var project = Path.Combine(root, "repo"); Directory.CreateDirectory(project);
            await Git(project, "init", "-b", "master");
            await Git(project, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "fixture");
            await CheckQueue(root, project);
            await CheckScheduler(root, project);
            await CheckRestart(root, project);
            await CheckUncertain(root, project);
            await CheckArrivingDuringSubmission(root, project);
            var parsed = CliParser.Parse(["workshop", "queue", "--project", project, "--thread", Guid.NewGuid().ToString("D"), "--json"]);
            Check(parsed.Request?.Command == "workshop queue", "Queue query did not parse");
            foreach (var args in new[] { new[] { "workshop", "queue" }, new[] { "workshop", "build" }, new[] { "workshop", "queue", "--project", project, "--thread", "bad" } })
            {
                try { CliParser.Parse(args); throw new Exception("Invalid build CLI arguments accepted"); }
                catch (CliUsageException) { }
            }
            await using var offline = new AgentRuntime(new AgentSettingsStore(Path.Combine(root, "offline")), false);
            Check((await offline.ExecuteAsync(new("workshop queue", new() { ["project"] = project }))).ExitCode == 3,
                "Offline Agent reported an empty queue");
        }
        finally
        {
            Check(CodeWorkshop.WorkspaceContains(Path.GetTempPath(), root), "Unsafe fixture cleanup path");
            foreach (var file in Directory.EnumerateFiles(root, "*", SearchOption.AllDirectories)) File.SetAttributes(file, FileAttributes.Normal);
            Directory.Delete(root, true);
        }
        Console.WriteLine("PASS: live project queues, worktrees/nested repos, deferred build coalescing, no-edit final turns, restart recovery and uncertain-submit deduplication.");
    }

    private static async Task Git(string path, params string[] arguments)
    {
        if ((await GitCommand.RunAsync(path, default, arguments)).ExitCode != 0) throw new Exception("Fixture Git command failed");
    }

    private static async Task CheckQueue(string root, string project)
    {
        var other = Path.Combine(root, "other"); Directory.CreateDirectory(other); await Git(other, "init", "-b", "master");
        var worktree = Path.Combine(root, "worktree"); await Git(project, "worktree", "add", "-b", "fixture", worktree);
        var nested = Path.Combine(project, "nested"); Directory.CreateDirectory(nested); await Git(nested, "init", "-b", "master");
        var storage = Path.Combine(root, "queue"); Directory.CreateDirectory(storage);
        await using var workshop = new CodeWorkshop(storage, root, root);
        var jobs = (Dictionary<string, WorkshopJob>)typeof(CodeWorkshop).GetField("jobs", BindingFlags.NonPublic | BindingFlags.Instance)!.GetValue(workshop)!;
        var thread = Guid.NewGuid().ToString("D");
        WorkshopJob Add(string cwd, string state, string? threadId = null)
        {
            var job = new WorkshopJob { Id = Guid.NewGuid().ToString("D"), Cwd = cwd, State = state, ThreadId = threadId };
            jobs.Add(job.Id, job); return job;
        }
        Add(project, "running", thread);
        Add(other, "queued", Guid.NewGuid().ToString("D"));
        Add(nested, "running", Guid.NewGuid().ToString("D"));
        Check((await workshop.ReadBuildQueueAsync(project, thread, default)).CanBuild, "Unrelated or nested repositories blocked a build");
        var next = Add(project, "queued", thread);
        var queued = await workshop.ReadBuildQueueAsync(project, thread, default);
        Check(!queued.CanBuild && queued.Queued.Length == 1 && queued.Running.Length == 0, "Excluding current execution also hid its queued messages");
        next.State = "cancelled";
        var concurrent = Add(worktree, "running", Guid.NewGuid().ToString("D"));
        Check(!(await workshop.ReadBuildQueueAsync(project, thread, default)).CanBuild, "Same repository worktree escaped the gate");
        concurrent.State = "waiting";
        concurrent.Approvals.Add("question", (default, new("question", "question", "", [])));
        Check((await workshop.ReadBuildQueueAsync(project, thread, default)).CanBuild, "Confirmed waiting-for-input session was treated as executing");
        concurrent.Approvals.Clear();
        Check(!(await workshop.ReadBuildQueueAsync(project, thread, default)).CanBuild, "Unconfirmed waiting state was treated as idle");
        concurrent.State = "completed";
        var starting = Add(project, "starting");
        Check(!(await workshop.ReadBuildQueueAsync(project, null, default)).CanBuild, "Unbound starting task disappeared from the project queue");
        starting.State = "completed";
        next.State = "paused";
        Check((await workshop.ReadBuildQueueAsync(project, thread, default)).Paused.Length == 1, "Paused messages were not reported separately");
        var corruptStorage = Path.Combine(root, "corrupt"); Directory.CreateDirectory(corruptStorage);
        File.WriteAllText(Path.Combine(corruptStorage, Guid.NewGuid().ToString("D") + ".json"), "{");
        await using var corrupt = new CodeWorkshop(corruptStorage, root, root);
        Check(!(await corrupt.ReadBuildQueueAsync(project, null, default)).CanBuild, "Unreadable jobs were interpreted as an empty queue");
    }

    private static WorkshopBuildRequest Request(string project, string summary) => new(Guid.NewGuid().ToString("D"), project,
        Path.Combine(project, "App.xcodeproj"), Guid.NewGuid().ToString("D"), "App", Environment.ProcessPath!, [], summary);

    private static async Task CheckScheduler(string root, string project)
    {
        var queued = true; var running = true;
        var attempts = new ConcurrentQueue<WorkshopBuildAttempt>();
        Task<WorkshopBuildQueue> Read(string _, string? excluded, CancellationToken token) => Task.FromResult(Queue(running && excluded is null, queued));
        Task<int> Execute(WorkshopBuildAttempt attempt, CancellationToken token) { attempts.Enqueue(attempt); return Task.FromResult(0); }
        await using var builds = new WorkshopBuilds(Path.Combine(root, "builds"), Read, Execute, TimeSpan.FromMilliseconds(20));
        var first = Request(project, "图片紧凑排列");
        builds.Request(first);
        await Wait(() => Json(builds.Status(first.Id)).GetProperty("requests")[0].GetProperty("deferred").GetBoolean());
        var second = Request(project, "执行计划吸顶"); builds.Request(second);
        builds.Request(first); // Original-request retry must retain identity and position.
        queued = false;
        await Task.Delay(120);
        Check(attempts.IsEmpty, "Deferred request excluded its still-running requesting turn");
        // The final queued turn only answers a question; it creates no new build request.
        running = false;
        await Wait(() => State(builds, first.Id) == "submitted" && State(builds, second.Id) == "submitted");
        Check(attempts.Count == 1 && attempts.Single().Summary.Contains(first.Summary) && attempts.Single().Summary.Contains(second.Summary),
            "Queued edits were not merged into one submission after the last no-edit turn");
        Check(attempts.Single().ExcludedThreadId is null, "Deferred build still excluded an active thread");
        builds.Request(first); await Task.Delay(80);
        Check(attempts.Count == 1, "A retry duplicated an accepted build");
        try { builds.Request(first with { Summary = "changed" }); throw new Exception("Conflicting request ID accepted"); }
        catch (ArgumentException) { }

        var immediate = Request(project, "用户要求立即构建") with { Immediate = true };
        queued = true; builds.Request(immediate);
        await Wait(() => State(builds, immediate.Id) == "submitted");
        Check(attempts.Count == 2, "Explicit immediate build authorization was ignored");
    }

    private static async Task CheckRestart(string root, string project)
    {
        var directory = Path.Combine(root, "restart");
        var request = Request(project, "重启后保留待构建改动");
        await using (var first = new WorkshopBuilds(directory, (_, _, _) => Task.FromResult(Queue(queued: true)),
            (_, _) => throw new Exception("Blocked build executed"), TimeSpan.FromMilliseconds(20)))
        {
            first.Request(request);
            await Wait(() => Json(first.Status(request.Id)).GetProperty("requests")[0].GetProperty("deferred").GetBoolean());
        }
        var count = 0;
        await using var restarted = new WorkshopBuilds(directory, (_, _, _) => Task.FromResult(Queue()),
            (_, _) => { Interlocked.Increment(ref count); return Task.FromResult(0); }, TimeSpan.FromMilliseconds(20));
        await Wait(() => State(restarted, request.Id) == "submitted");
        Check(count == 1, "Restart lost or duplicated the pending delivery");
    }

    private static async Task CheckUncertain(string root, string project)
    {
        var directory = Path.Combine(root, "uncertain");
        var calls = 0; var ready = true;
        Task<WorkshopBuildQueue> Read(string _, string? __, CancellationToken token) => Task.FromResult(Queue(queued: !ready));
        var request = Request(project, "最终入口检查暂缓");
        await using (var builds = new WorkshopBuilds(directory, Read, (_, _) => {
            calls++; ready = false; return Task.FromResult(75);
        }, TimeSpan.FromMilliseconds(20)))
        {
            builds.Request(request);
            await Wait(() => calls == 1 && State(builds, request.Id) == "pending");
        }
        ready = true;
        await using (var builds = new WorkshopBuilds(directory, Read, (_, _) => {
            calls++; return Task.FromResult(76);
        }, TimeSpan.FromMilliseconds(20)))
        {
            await Wait(() => State(builds, request.Id) == "unknown");
            builds.Request(Request(project, "新请求不得覆盖未知提交"));
            await Task.Delay(100);
            Check(calls == 2, "Uncertain submission was retried automatically");
        }
        await using var recovered = new WorkshopBuilds(directory, Read, (_, _) => throw new Exception("Unknown build replayed"), TimeSpan.FromMilliseconds(20));
        await Task.Delay(100);
        Check(State(recovered, request.Id) == "unknown", "Restart erased uncertain submission status");
    }

    private static async Task CheckArrivingDuringSubmission(string root, string project)
    {
        var directory = Path.Combine(root, "during-submit");
        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var attempts = new ConcurrentQueue<WorkshopBuildAttempt>();
        await using (var builds = new WorkshopBuilds(directory, (_, _, _) => Task.FromResult(Queue()), async (attempt, token) => {
            attempts.Enqueue(attempt);
            if (attempts.Count == 1) { started.TrySetResult(); await release.Task; }
            return 0;
        }, TimeSpan.FromMilliseconds(20)))
        {
            var first = Request(project, "已开始提交的改动"); builds.Request(first);
            await started.Task.WaitAsync(TimeSpan.FromSeconds(10));
            var next = Request(project, "提交期间的新改动"); builds.Request(next);
            var otherTarget = Request(project, "独立 App 改动") with { Target = "OtherApp" }; builds.Request(otherTarget);
            release.TrySetResult();
            await Wait(() => State(builds, first.Id) == "submitted" && State(builds, next.Id) == "submitted" && State(builds, otherTarget.Id) == "submitted");
            Check(attempts.Count == 3 && attempts.All(attempt => attempt.RequestIds.Length == 1),
                "A new request was erased by an older receipt, or different App targets were merged");
        }
        var interrupted = Request(project, "中断的提交");
        File.WriteAllBytes(Path.Combine(directory, interrupted.Id + ".json"), JsonSerializer.SerializeToUtf8Bytes(
            new WorkshopBuildRecord { Request = interrupted, State = "submitting" }, WorkshopProtocol.Json));
        await using var recovered = new WorkshopBuilds(directory, (_, _, _) => Task.FromResult(Queue()),
            (_, _) => throw new Exception("Interrupted submit replayed"), TimeSpan.FromMilliseconds(20));
        Check(State(recovered, interrupted.Id) == "unknown", "Interrupted submission was not fenced during restart");
    }
}
