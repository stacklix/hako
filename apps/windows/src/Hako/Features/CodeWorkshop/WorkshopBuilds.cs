using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Hako.Platform;

// Only the current-user CLI can register executable commands. This is not a
// remote workshop method and never consumes the retired task-progress channel.
internal sealed record WorkshopBuildRequest(string Id, string Project, string BuildKey, string ThreadId,
    string Target, string Executable, string[] Arguments, string Summary, bool Immediate = false);
internal sealed class WorkshopBuildRecord
{
    public required WorkshopBuildRequest Request { get; init; }
    public string State { get; set; } = "pending";
    public bool Deferred { get; set; }
    public string? Message { get; set; }
    public string? AttemptDirectory { get; set; }
    public DateTimeOffset UpdatedAt { get; set; } = DateTimeOffset.UtcNow;
}
internal sealed record WorkshopBuildAttempt(WorkshopBuildRequest Request, string[] RequestIds, string Summary,
    string? ExcludedThreadId, string Directory);

internal sealed class WorkshopBuilds : IAsyncDisposable
{
    private readonly string directory;
    private readonly Func<string, string, string?, CancellationToken, Task<WorkshopBuildQueue>> queue;
    private readonly Func<WorkshopBuildAttempt, CancellationToken, Task<int>> execute;
    private readonly Dictionary<string, WorkshopBuildRecord> records = new();
    private readonly object gate = new();
    private readonly CancellationTokenSource stopping = new();
    private readonly Task worker;
    private readonly TimeSpan interval;
    private string? recoveryError;

    internal WorkshopBuilds(string directory, Func<string, string, string?, CancellationToken, Task<WorkshopBuildQueue>> queue,
        Func<WorkshopBuildAttempt, CancellationToken, Task<int>>? execute = null, TimeSpan? interval = null)
    {
        this.directory = directory; this.queue = queue; this.execute = execute ?? ExecuteAsync;
        this.interval = interval ?? TimeSpan.FromSeconds(5);
        System.IO.Directory.CreateDirectory(directory);
        foreach (var path in System.IO.Directory.EnumerateFiles(directory, "*.json"))
        {
            try
            {
                var record = JsonSerializer.Deserialize<WorkshopBuildRecord>(File.ReadAllBytes(path), WorkshopProtocol.Json)
                    ?? throw new IOException("空的构建请求。");
                Validate(record.Request);
                if (Path.GetFileNameWithoutExtension(path) != record.Request.Id) throw new IOException("构建请求标识不匹配。");
                if (record.State == "submitting")
                {
                    record.State = "unknown";
                    record.Message = "Agent 在提交期间退出，请先核对外部任务和提交日志；未自动重复提交。";
                    Save(record);
                }
                records.Add(record.Request.Id, record);
            }
            catch (Exception error) when (error is IOException or JsonException or UnauthorizedAccessException or ArgumentException)
            { recoveryError = "存在无法读取的构建请求，自动提交已暂停，请检查本机 workshop-builds 记录。"; }
        }
        worker = Task.Run(RunAsync);
    }

    private static void Validate(WorkshopBuildRequest request)
    {
        if (request is null || !Guid.TryParseExact(request.Id, "D", out _) || !Guid.TryParseExact(request.ThreadId, "D", out _) ||
            !Path.IsPathFullyQualified(request.Project) || !System.IO.Directory.Exists(request.Project) ||
            !Path.IsPathFullyQualified(request.BuildKey) || !CodeWorkshop.WorkspaceContains(request.Project, request.BuildKey) ||
            string.IsNullOrWhiteSpace(request.Target) || request.Target.Length > 200 || request.Target.Any(char.IsControl) ||
            !Path.IsPathFullyQualified(request.Executable) || !File.Exists(request.Executable) ||
            request.Arguments is null || request.Arguments.Length > 100 || request.Arguments.Any(arg => arg is null || arg.Length > 4000) ||
            string.IsNullOrWhiteSpace(request.Summary) || request.Summary.Length > 2000 || request.Summary.Any(char.IsControl))
            throw new ArgumentException("构建请求需要有效标识、项目、构建目标、可执行文件、参数和变更摘要。");
    }

    internal object Request(WorkshopBuildRequest request)
    {
        Validate(request);
        lock (gate)
        {
            if (recoveryError is not null) throw new IOException(recoveryError);
            if (records.TryGetValue(request.Id, out var previous))
            {
                if (JsonSerializer.Serialize(previous.Request) != JsonSerializer.Serialize(request))
                    throw new ArgumentException("请求标识已用于另一项构建，请核对原请求。");
                return Snapshot(previous);
            }
            var record = new WorkshopBuildRecord { Request = request };
            Save(record); records.Add(request.Id, record);
            return Snapshot(record);
        }
    }

    internal object Status(string? id = null)
    {
        lock (gate) return new { requests = records.Values.Where(record => id is null || record.Request.Id == id)
            .OrderByDescending(record => record.UpdatedAt).Select(Snapshot).ToArray(), warning = recoveryError };
    }

    private static object Snapshot(WorkshopBuildRecord record) => new { record.Request.Id, record.Request.Project,
        record.Request.BuildKey, record.Request.Target, record.Request.ThreadId, record.Request.Summary, record.State, record.Deferred,
        record.Message, record.AttemptDirectory, record.UpdatedAt };

    private void Save(WorkshopBuildRecord record)
    {
        record.UpdatedAt = DateTimeOffset.UtcNow;
        var path = Path.Combine(directory, record.Request.Id + ".json");
        var temporary = path + ".tmp";
        File.WriteAllBytes(temporary, JsonSerializer.SerializeToUtf8Bytes(record, WorkshopProtocol.Json));
        File.Move(temporary, path, true);
    }

    private static string Key(WorkshopBuildRecord record) => record.Request.ThreadId + "\n" + record.Request.BuildKey + "\n" + record.Request.Target;

    private async Task RunAsync()
    {
        var submissions = new Dictionary<string, Task>(StringComparer.OrdinalIgnoreCase);
        try
        {
            while (true)
            {
                await Task.Delay(interval, stopping.Token);
                string[] keys;
                lock (gate) keys = recoveryError is null ? records.Values.Where(record => record.State == "pending")
                    .Select(Key).Distinct(StringComparer.OrdinalIgnoreCase).ToArray() : [];
                foreach (var key in submissions.Where(pair => pair.Value.IsCompleted).Select(pair => pair.Key).ToArray())
                    submissions.Remove(key);
                foreach (var key in keys)
                    if (!submissions.ContainsKey(key)) submissions[key] = SubmitGuardedAsync(key, stopping.Token);
            }
        }
        catch (OperationCanceledException) when (stopping.IsCancellationRequested) { }
        finally
        {
            // An external submission already running must finish or leave its
            // persisted uncertain state; stopping another callback cannot erase it.
            try { await Task.WhenAll(submissions.Values); }
            catch (OperationCanceledException) when (stopping.IsCancellationRequested) { }
        }
    }

    private async Task SubmitGuardedAsync(string key, CancellationToken token)
    {
        try { await SubmitAsync(key, token); }
        catch (OperationCanceledException) when (stopping.IsCancellationRequested) { }
        catch (Exception)
        {
            lock (gate)
            {
                try
                {
                    foreach (var record in records.Values.Where(record => record.State == "pending" &&
                        StringComparer.OrdinalIgnoreCase.Equals(Key(record), key)))
                    { record.Deferred = true; record.Message = "暂时无法确认本会话的执行条件，待恢复后重新检查。"; Save(record); }
                }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                { recoveryError = "无法保存延迟执行状态，自动提交已暂停，请检查本机 workshop-builds 目录。"; }
            }
        }
    }

    private async Task SubmitAsync(string key, CancellationToken token)
    {
        WorkshopBuildRecord[] pending;
        string? excluded;
        lock (gate)
        {
            var group = records.Values.Where(record => StringComparer.OrdinalIgnoreCase.Equals(Key(record), key)).ToArray();
            if (group.Any(record => record.State is "submitting" or "unknown")) return;
            pending = group.Where(record => record.State == "pending").OrderBy(record => record.UpdatedAt).ToArray();
            if (pending.Length == 0) return;
            // An immediately eligible request can build from its current turn.
            // Once deferred, wait for this conversation to finish its current turn.
            excluded = !pending[^1].Deferred ? pending[^1].Request.ThreadId : null;
        }
        var latest = pending[^1].Request;
        var snapshot = await queue(latest.Project, latest.ThreadId, excluded, token);
        lock (gate)
        {
            // A new request arrived while querying; coalesce it on the next pass.
            if (records.Values.Count(record => record.State == "pending" &&
                StringComparer.OrdinalIgnoreCase.Equals(Key(record), key)) != pending.Length) return;
            if (!snapshot.CanBuild && !latest.Immediate)
            {
                foreach (var record in pending)
                {
                    record.Deferred = true;
                    record.Message = $"等待本会话任务结束：执行 {snapshot.Running.Length}，排队 {snapshot.Queued.Length}，未知 {snapshot.Unknown.Length}。";
                    Save(record);
                }
                return;
            }
        }
        var attemptDirectory = Path.Combine(directory, "attempts", Guid.NewGuid().ToString("N"));
        System.IO.Directory.CreateDirectory(attemptDirectory);
        var summary = string.Join("；", pending.Select(record => record.Request.Summary).Distinct());
        var attempt = new WorkshopBuildAttempt(latest, pending.Select(record => record.Request.Id).ToArray(), summary, excluded, attemptDirectory);
        File.WriteAllBytes(Path.Combine(attemptDirectory, "request.json"), JsonSerializer.SerializeToUtf8Bytes(attempt, WorkshopProtocol.Json));
        File.WriteAllBytes(Path.Combine(attemptDirectory, "queue.json"), JsonSerializer.SerializeToUtf8Bytes(snapshot, WorkshopProtocol.Json));
        lock (gate)
            foreach (var record in pending) { record.State = "submitting"; record.AttemptDirectory = attemptDirectory; Save(record); }
        var state = "unknown";
        string? message = null;
        try
        {
            var exit = await execute(attempt, token);
            state = exit == 0 ? "submitted" : exit == 75 ? "pending" : exit == 76 ? "unknown" : "failed";
            message = exit == 75 ? "构建入口检查要求暂缓，保留请求并等待下一次检查。" : exit == 0
                ? "已提交后台构建，实际任务标识和结果见提交日志。" : exit == 76
                ? "提交结果未知，请核对日志和构建工具队列；未自动重复提交。" : "提交入口失败，请检查日志；未自动重试。";
        }
        finally
        {
            lock (gate)
                foreach (var record in pending)
                {
                    record.State = state; record.Deferred = true;
                    record.Message = message ?? "提交结果未知，请核对日志和构建工具队列；未自动重复提交。";
                    Save(record);
                }
        }
    }

    private async Task<int> ExecuteAsync(WorkshopBuildAttempt attempt, CancellationToken token)
    {
        var start = new ProcessStartInfo(attempt.Request.Executable) { WorkingDirectory = attempt.Request.Project,
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
        foreach (var argument in attempt.Request.Arguments) start.ArgumentList.Add(argument);
        start.Environment["HAKO_BUILD_ATTEMPT"] = Path.Combine(attempt.Directory, "request.json");
        start.Environment["HAKO_BUILD_PROFILE"] = Path.GetDirectoryName(directory);
        // The external runner owns tool-specific checks and build-queue coordination.
        // No shell concatenation, credentials, or change summary is passed as code.
        using var process = Process.Start(start) ?? throw new IOException("无法启动构建提交入口。");
        await using var output = File.Create(Path.Combine(attempt.Directory, "stdout.json"));
        await using var errors = File.Create(Path.Combine(attempt.Directory, "stderr.log"));
        var stdout = process.StandardOutput.BaseStream.CopyToAsync(output);
        var stderr = process.StandardError.BaseStream.CopyToAsync(errors);
        // Let a submission already in flight finish on graceful Agent shutdown.
        // An abrupt stop is recovered as unknown, never blindly replayed.
        await process.WaitForExitAsync(); await Task.WhenAll(stdout, stderr);
        return process.ExitCode;
    }

    public async ValueTask DisposeAsync()
    {
        await stopping.CancelAsync(); await worker; stopping.Dispose();
    }
}
