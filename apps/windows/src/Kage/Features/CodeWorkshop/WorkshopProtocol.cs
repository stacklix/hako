using System;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Kage.Platform;

internal sealed class WorkshopException(string code, string message) : Exception(message)
{
    public string Code { get; } = code;
}

internal sealed record WorkshopError(string Code, string Message);

internal static class WorkshopProtocol
{
    internal const string Name = "hako.workshop/1";
    internal const int RequestLimit = 16;
    internal static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    internal static object Welcome(string computerId) => new { kind = "welcome", protocol = Name, computerId };
    internal static WorkshopError Failure(Exception error) => error is WorkshopException failure
        ? new(failure.Code, failure.Message) : new("execution_failed", "代码工坊请求失败，请检查电脑端状态。");
}

internal interface IWorkshopDispatcher
{
    Task<object?> CallAsync(string method, JsonElement parameters, CancellationToken token);
    void SetNotificationScope(string? scope);
    Task WatchTerminalsAsync(string scope, Func<WorkshopTerminal, Task> publish, CancellationToken token);
    Task AcknowledgeTerminalAsync(string scope, string id, string questionId, CancellationToken token);
    Task WatchAsync(JsonElement parameters, Func<JsonElement, Task> publish, CancellationToken token);
}

internal interface IWorkshopHttpFiles
{
    Task<object?> UploadImageAsync(string id, string sha256, byte[] image, CancellationToken token);
    Task<byte[]> ReadArtifactAsync(string threadId, string artifactId, CancellationToken token);
}

internal sealed class WorkshopDispatcher : IAsyncDisposable, IWorkshopDispatcher, IWorkshopHttpFiles
{
    private readonly CodeWorkshop workshop;
    private readonly string directory;
    private readonly CodexUsage usage;
    private readonly bool ownsUsage;
    internal Func<string, JsonElement, CancellationToken, Task<object?>>? DirectCall { get; set; }
    internal Func<string, JsonElement, CancellationToken, Task<object?>>? ConfigurationCall { get; set; }
    internal CommandTasks? Commands { get; }
    internal WorkshopDispatcher(string dataDirectory, bool commandsOnly = false, bool prewarmWorkers = false, CodexUsage? usage = null)
    {
        directory = dataDirectory;
        ownsUsage = usage is null;
        this.usage = usage ?? new CodexUsage(cachePath: System.IO.Path.Combine(directory, "codex-usage.json"));
        workshop = new CodeWorkshop(System.IO.Path.Combine(dataDirectory, "code-workshop"),
            workerWarmCount: prewarmWorkers && !commandsOnly ? WorkshopWorkers.DefaultWarmCount : 0,
            resumeAfterUpdate: prewarmWorkers && !commandsOnly);
        if (commandsOnly) Commands = new CommandTasks(dataDirectory, workshop);
    }
    public async ValueTask DisposeAsync()
    {
        if (Commands is not null) await Commands.DisposeAsync();
        if (ownsUsage) await usage.DisposeAsync();
        await workshop.DisposeAsync();
    }
    public void SetNotificationScope(string? scope) => workshop.SetNotificationScope(scope);
    public Task WatchTerminalsAsync(string scope, Func<WorkshopTerminal, Task> publish, CancellationToken token) =>
        Commands is null ? workshop.WatchTerminalsAsync(scope, publish, token) : Task.Delay(Timeout.Infinite, token);
    internal void AcknowledgeTerminal(string scope, string id, string questionId = "") => workshop.AcknowledgeTerminal(scope, id, questionId);
    public Task AcknowledgeTerminalAsync(string scope, string id, string questionId, CancellationToken token)
    { token.ThrowIfCancellationRequested(); AcknowledgeTerminal(scope, id, questionId); return Task.CompletedTask; }
    public Task WatchAsync(JsonElement parameters, Func<JsonElement, Task> publish, CancellationToken token) =>
        workshop.WatchOperationAsync(parameters, publish, token);

    public Task<object?> UploadImageAsync(string id, string sha256, byte[] image, CancellationToken token) =>
        workshop.UploadImageAsync(id, sha256, image, token);
    public Task<byte[]> ReadArtifactAsync(string threadId, string artifactId, CancellationToken token) =>
        workshop.ReadArtifactAsync(threadId, artifactId, token);

    public async Task<object?> CallAsync(string method, JsonElement parameters, CancellationToken token)
    {
        if (parameters.ValueKind != JsonValueKind.Object) throw CodexJson.Invalid();
        if (method is "settings.origins.read" or "settings.origins.update" && ConfigurationCall is not null)
            return await ConfigurationCall(method, parameters, token);
        if (method.StartsWith("notifications.", StringComparison.Ordinal) && DirectCall is not null)
            return await DirectCall(method, parameters, token);
        if (method == "account.usage.read")
        {
            CodexJson.Keys(parameters);
            return await usage.ReadAsync(token);
        }
        if (method == "diagnostics.append") return WorkshopDiagnosticReports.ForProfile(directory).AppendIOS(parameters);
        if (Commands is not null) return await Commands.CallAsync(method, parameters, token);
        if (method is "commands.list" or "commands.start" or "commands.read" or "commands.stop")
            return await CommandHost.ForwardAsync(directory, method, parameters, token);
        if (method is "files.list" or "files.modified" or "files.read" or "files.image.read" or "files.write.begin" or "files.write.chunk" or "files.write.commit")
            return await workshop.FilesAsync(method, parameters, token);
        if (method == "commands.open")
        {
            CodexJson.Keys(parameters);
            try { return await CommandHost.OpenAsync(directory, token); }
            catch (System.ComponentModel.Win32Exception error) { throw new WorkshopException("command_host_start_failed", $"守护进程的命令服务启动失败（Windows {error.NativeErrorCode}）。"); }
            catch (System.IO.IOException error) { throw new WorkshopException("command_host_start_failed", error.Message); }
        }
        Func<JsonElement, CancellationToken, Task<object?>> handler = method switch
        {
            "applications.list" => workshop.CatalogAsync, "models.list" => workshop.ModelsAsync,
            "worktrees.list" => workshop.WorktreesAsync, "worktrees.create" => workshop.CreateWorktreeAsync,
            "worktrees.delete" => workshop.DeleteWorktreeAsync,
            "account.limits.read" => workshop.QuotaAsync,
            "account.tokens.read" => workshop.AccountTokensAsync,
            "history.read" => workshop.HistoryAsync, "operation.read" => workshop.OperationAsync,
            "thread.access.read" => workshop.ThreadAccessAsync,
            "thread.takeover.preview" => workshop.TakeoverPreviewAsync,
            "thread.takeover.confirm" => workshop.TakeoverConfirmAsync,
            "sidechat.list" => workshop.SidechatsAsync,
            "sidechat.delete" => workshop.DeleteSidechatAsync,
            "subagent.list" => workshop.SubagentsAsync, "subagent.read" => workshop.SubagentReadAsync,
            "subagent.task.read" => workshop.SubagentTaskReadAsync,
            "tasks.list" => workshop.TaskProgressAsync,
            "artifact.read" => workshop.ArtifactAsync, "image.read" => workshop.ImageAsync,
            "turn.start" => workshop.StartAsync, "turn.stop" => workshop.StopAsync,
            "thread.archive" => workshop.ArchiveAsync,
            "thread.rename" => workshop.RenameAsync, "thread.compact" => workshop.CompactAsync,
            "message.queue" => workshop.QueueAsync, "message.update" => workshop.UpdateMessageAsync,
            "message.cancel" => workshop.CancelMessageAsync, "message.steer" => workshop.SteerMessageAsync,
            "approval.reply" => workshop.AnswerAsync,
            _ => throw new WorkshopException("unsupported_method", "代码工坊不支持此操作。")
        };
        if (!method.EndsWith(".list", StringComparison.Ordinal) && !method.EndsWith(".read", StringComparison.Ordinal))
            return await handler(parameters, token);
        using var budget = CancellationTokenSource.CreateLinkedTokenSource(token);
        budget.CancelAfter(TimeSpan.FromSeconds(8));
        try { return await handler(parameters, budget.Token).WaitAsync(budget.Token); }
        catch (OperationCanceledException) when (!token.IsCancellationRequested)
        { throw new WorkshopException("query_timeout", "电脑读取会话数据超时，最新消息与任务状态尚未同步；请重新同步确认结果，勿重复发送原消息。"); }
    }
}
