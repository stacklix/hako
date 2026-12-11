using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Kage.Core;

namespace Kage.Platform;

internal sealed record WorkshopTakeoverSession(string Id, string Title, string Project);
internal sealed record WorkshopTakeoverProcess(int Id, string Name);
internal sealed record WorkshopTakeoverPreview(string Id, string ThreadId, long ExpiresAt,
    WorkshopTakeoverProcess Process, WorkshopTakeoverSession[] Sessions);
internal sealed record WorkshopTakeoverResult(string ThreadId, bool Terminated, WorkshopThreadAccess Access, string Message);

internal sealed class WorkshopTakeovers(string home, ICodexTakeoverSystem system,
    Func<string, CancellationToken, Task<WorkshopTakeoverSession>> describe,
    Func<string, WorkshopThreadAccess> access, Action invalidate, CancellationToken lifetime,
    Func<long>? clock = null)
{
    private sealed record Plan(string Application, WorkshopTakeoverPreview Preview, CodexLockImpact Impact)
    {
        internal Task<WorkshopTakeoverResult>? Execution;
    }
    private readonly object gate = new();
    private readonly SemaphoreSlim takeoverGate = new(1, 1);
    private readonly Dictionary<string, Plan> plans = new();
    private readonly Func<long> now = clock ?? (() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());

    internal async Task<WorkshopTakeoverPreview> PreviewAsync(string thread, string application, CancellationToken token)
    {
        RequireExternal(thread);
        using var budget = CancellationTokenSource.CreateLinkedTokenSource(token, lifetime);
        budget.CancelAfter(TimeSpan.FromSeconds(14));
        try
        {
            var impact = await Task.Run(() => system.Inspect(home, thread, budget.Token), budget.Token);
            if (!impact.Threads.Contains(thread) || impact.Threads.Length is < 1 or > 128 || impact.Threads.Distinct().Count() != impact.Threads.Length)
                throw new InvalidOperationException("无法完整确认受影响会话。");
            var descriptions = new WorkshopTakeoverSession[impact.Threads.Length];
            await Parallel.ForEachAsync(Enumerable.Range(0, descriptions.Length), new ParallelOptions {
                CancellationToken = budget.Token, MaxDegreeOfParallelism = 4
            }, async (index, cancel) => {
                var session = await describe(impact.Threads[index], cancel);
                if (session.Id != impact.Threads[index]) throw new InvalidOperationException("受影响会话标识不一致。");
                descriptions[index] = session;
            });
            RequireExternal(thread);
            var preview = new WorkshopTakeoverPreview(Guid.NewGuid().ToString("D"), thread, now() + 120000,
                new(impact.Process.Id, impact.Process.Name.Equals("codex.exe", StringComparison.OrdinalIgnoreCase) ? "Codex" : impact.Process.Name),
                descriptions.OrderByDescending(value => value.Id == thread).ThenBy(value => value.Title, StringComparer.Ordinal).ToArray());
            if (JsonSerializer.SerializeToUtf8Bytes(preview, WorkshopProtocol.Json).Length > 56 * 1024)
                throw new InvalidOperationException("受影响会话清单过大，无法完整展示，尚未执行接管。");
            lock (gate)
            {
                foreach (var pair in plans.Where(pair => pair.Value.Execution?.IsCompleted != false && pair.Value.Preview.ExpiresAt + 300000 < now()).ToArray())
                    plans.Remove(pair.Key);
                if (plans.Count >= 32) throw new WorkshopException("codex_takeover_busy", "待确认的接管请求过多，请稍后重新检查。");
                plans.Add(preview.Id, new(application, preview, impact));
            }
            return preview;
        }
        catch (OperationCanceledException) when (!token.IsCancellationRequested && !lifetime.IsCancellationRequested)
        { throw new WorkshopException("codex_takeover_unavailable", "检查占用进程超时，尚未执行接管，请重新检查。"); }
        catch (Exception error) when (error is IOException or Win32Exception or UnauthorizedAccessException or InvalidOperationException)
        { throw Unavailable(error); }
    }

    internal Task<WorkshopTakeoverResult> ConfirmAsync(string thread, string application, string id, CancellationToken token)
    {
        Task<WorkshopTakeoverResult> execution;
        lock (gate)
        {
            token.ThrowIfCancellationRequested();
            if (!plans.TryGetValue(id, out var plan) || plan.Application != application || plan.Preview.ThreadId != thread)
                throw new WorkshopException("codex_takeover_expired", "接管确认已失效，请重新查看影响范围。原请求不会自动重复执行。");
            if (plan.Execution is null)
            {
                if (plan.Preview.ExpiresAt <= now())
                    throw new WorkshopException("codex_takeover_expired", "接管确认已过期，请重新查看影响范围。");
                // Once accepted, cancellation of a phone request only ends its
                // wait. Retries join this exact operation, never terminate twice.
                plan.Execution = Task.Run(() => ExecuteAsync(plan), CancellationToken.None);
            }
            execution = plan.Execution;
        }
        return execution.WaitAsync(token);
    }

    private async Task<WorkshopTakeoverResult> ExecuteAsync(Plan plan)
    {
        var thread = plan.Preview.ThreadId;
        ICodexTakeoverProcess? process = null;
        var entered = false;
        try
        {
            await takeoverGate.WaitAsync(lifetime);
            entered = true;
            lifetime.ThrowIfCancellationRequested();
            RequireExternal(thread);
            // Keep a handle to the verified process object. A recycled PID can
            // never redirect the termination to a new process.
            process = system.Open(plan.Impact.Process);
            using var check = CancellationTokenSource.CreateLinkedTokenSource(lifetime);
            check.CancelAfter(TimeSpan.FromSeconds(14));
            var current = system.Inspect(home, thread, check.Token);
            if (current.Process != plan.Impact.Process || !current.Threads.Order().SequenceEqual(plan.Impact.Threads.Order()))
                throw new WorkshopException("codex_takeover_changed", "占用方或受影响会话已变化，尚未结束任何进程，请重新确认。");
            RequireExternal(thread);
            check.Token.ThrowIfCancellationRequested();
            process.Terminate();
            invalidate();
            await Task.Delay(300, lifetime);
            var result = access(thread);
            for (var attempt = 0; result.State == "occupied" && attempt < 15; attempt++)
            {
                await Task.Delay(100, lifetime);
                result = access(thread);
            }
            return new(thread, true, result, result.State switch {
                "available" or "workshop" => "占用已释放，可以继续发送。",
                "occupied" => "原占用进程已结束，但会话仍被其他客户端占用，请重新检查。",
                _ => "已请求结束占用进程，当前可写状态尚待确认，请重新检查。"
            });
        }
        catch (Exception error) when (process?.TerminationRequested == true && error is not OutOfMemoryException)
        {
            invalidate();
            return new(thread, true, new("unknown", now()), "已请求结束占用进程，结果尚待确认。请重新检查，不要重复结束进程。");
        }
        catch (OperationCanceledException) when (!lifetime.IsCancellationRequested)
        { throw new WorkshopException("codex_takeover_unavailable", "检查占用进程超时，尚未结束进程，请重新确认。"); }
        catch (Exception error) when (error is IOException or Win32Exception or UnauthorizedAccessException or InvalidOperationException)
        { throw Unavailable(error); }
        finally { process?.Dispose(); if (entered) takeoverGate.Release(); }
    }

    private void RequireExternal(string thread)
    {
        if (access(thread).State != "occupied")
            throw new WorkshopException("codex_takeover_changed", "会话占用状态已变化，尚未执行接管，请重新检查。");
    }

    internal async Task DrainAsync()
    {
        Task[] running;
        lock (gate) running = plans.Values.Select(plan => plan.Execution).OfType<Task>().ToArray();
        try { await Task.WhenAll(running); }
        catch (Exception error) when (error is not OutOfMemoryException) { }
    }
    private static WorkshopException Unavailable(Exception error) => new("codex_takeover_unavailable",
        error is InvalidOperationException ? error.Message : "无法完整核对占用进程及影响范围，尚未执行接管。请检查电脑端权限后重试。");
}

internal sealed partial class CodeWorkshop
{
    private WorkshopTakeovers? takeovers;
    private WorkshopTakeovers Takeovers
    {
        get
        {
            lock (gate) return takeovers ??= new(home, new CodexTakeoverSystem(), DescribeTakeoverThreadAsync, ThreadAccess, () => {
                lock (gate) { catalogPages.Clear(); historyPages.Clear(); }
            }, stopping.Token);
        }
    }
    private async Task<WorkshopTakeoverSession> DescribeTakeoverThreadAsync(string id, CancellationToken token)
    {
        var reply = await ReadAsync("thread/read", new { threadId = id }, token);
        var thread = CodexJson.Field(reply, "thread");
        if (CodexJson.Text(thread, "id") != id) throw new InvalidOperationException("受影响会话标识不一致。");
        var title = CodexJson.Text(thread, "name");
        if (title.Length == 0) title = CodexJson.Text(thread, "preview");
        var cwd = CodexJson.Text(thread, "cwd");
        return new(id, NotificationText(title.Length == 0 ? id : title, 120),
            NotificationText(ApplicationFor(cwd)?.Name ?? Path.GetFileName(cwd.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)), 80));
    }
    private async Task<(string Thread, string Application)> ValidateTakeoverAsync(JsonElement parameters, CancellationToken token)
    {
        var id = ThreadId(parameters);
        var application = CodexJson.Required(parameters, "applicationId", 100);
        var thread = await ThreadAsync(id, false, token);
        if (ApplicationFor(CodexJson.Text(thread, "cwd"))?.Id != application)
            throw new WorkshopException("codex_workspace_invalid", "会话与所选项目不一致，请刷新列表。");
        return (id, application);
    }
    public async Task<object?> TakeoverPreviewAsync(JsonElement parameters, CancellationToken token)
    {
        CodexJson.Keys(parameters, "threadId", "applicationId");
        var (id, application) = await ValidateTakeoverAsync(parameters, token);
        return await Takeovers.PreviewAsync(id, application, token);
    }
    public async Task<object?> TakeoverConfirmAsync(JsonElement parameters, CancellationToken token)
    {
        CodexJson.Keys(parameters, "threadId", "applicationId", "planId");
        var id = ThreadId(parameters); var application = CodexJson.Required(parameters, "applicationId", 100);
        // The opaque plan was already authorized and bound to this project.
        // Re-reading native thread metadata could fail after its owner exits,
        // preventing a retry from recovering the original confirmation result.
        return await Takeovers.ConfirmAsync(id, application, OperationId(parameters, "planId"), token);
    }
}
