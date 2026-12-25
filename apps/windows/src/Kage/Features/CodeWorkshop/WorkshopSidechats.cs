using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Kage.Platform;

internal sealed partial class CodeWorkshop
{
    private readonly SemaphoreSlim sidechatGate = new(1, 1);

    private WorkshopJob? SidechatRoot(string? threadId)
    {
        if (string.IsNullOrEmpty(threadId)) return null;
        lock (gate)
        {
            RecoverJobs();
            return jobs.Values.FirstOrDefault(job => job.ThreadId == threadId && job.ParentThreadId is not null);
        }
    }

    private async Task InitializeSidechatForkAsync(CodexAppServer server, WorkshopJob root, string threadId)
    {
        // Capture the visibility boundary from the fork itself, never from the moving parent.
        await server.RequestAsync("thread/goal/clear", new { threadId }, stopping.Token);
        var inherited = await server.RequestAsync("thread/turns/list", new { threadId, limit = 1,
            sortDirection = "desc", itemsView = "summary" }, stopping.Token);
        var data = CodexJson.Field(inherited, "data");
        if (data.ValueKind != JsonValueKind.Array) throw new InvalidDataException("无法确认侧聊历史边界。");
        var boundary = data.GetArrayLength() == 0 ? "" : CodexJson.Required(data[0], "id");
        lock (gate)
        {
            root.InheritedTurnId = boundary;
            Persist(root);
        }
    }

    public async Task<object?> SidechatsAsync(JsonElement parameters, CancellationToken token)
    {
        await sidechatGate.WaitAsync(token);
        try { return await ReadSidechatsAsync(parameters, token); }
        finally { sidechatGate.Release(); }
    }

    private async Task<object?> ReadSidechatsAsync(JsonElement parameters, CancellationToken token)
    {
        CodexJson.Keys(parameters, "threadId", "applicationId", "cursor");
        var parentId = ThreadId(parameters);
        var applicationId = CodexJson.Required(parameters, "applicationId", 100);
        var cursor = CodexJson.Text(parameters, "cursor");
        if (cursor.Length > 0 && !Guid.TryParse(cursor, out _)) throw CodexJson.Invalid();
        var parent = await ThreadAsync(parentId, false, token);
        if (ApplicationFor(CodexJson.Text(parent, "cwd"))?.Id != applicationId)
            throw new WorkshopException("codex_workspace_invalid", "主会话与所选项目不一致。");
        WorkshopJob[] children;
        bool more;
        lock (gate)
        {
            RecoverJobs();
            var position = cursor.Length == 0 ? null : jobs.GetValueOrDefault(cursor);
            if (cursor.Length > 0 && (position is null || position.ParentThreadId != parentId || position.ApplicationId != applicationId)) throw CodexJson.Invalid();
            var page = jobs.Values.Where(job => job.ParentThreadId == parentId && !job.SidechatDeleted && job.ThreadId is not null &&
                    (position is null || job.QueueOrder < position.QueueOrder || job.QueueOrder == position.QueueOrder && StringComparer.Ordinal.Compare(job.Id, position.Id) > 0))
                .OrderByDescending(job => job.QueueOrder).ThenBy(job => job.Id, StringComparer.Ordinal).Take(31).ToArray();
            more = page.Length > 30;
            children = page.Take(30).ToArray();
        }
        var sessions = new WorkshopSession[children.Length];
        await Parallel.ForEachAsync(Enumerable.Range(0, children.Length),
            new ParallelOptions { MaxDegreeOfParallelism = 4, CancellationToken = token }, async (index, cancellation) =>
        {
            var root = children[index];
            var id = root.ThreadId!;
            var thread = await ThreadAsync(id, false, cancellation);
            var summary = await LatestSummaryAsync(id, cancellation);
            if (!root.Submitted || summary.TurnId == root.InheritedTurnId) summary = summary with { Preview = root.InputMessage };
            WorkshopJob latest;
            lock (gate)
            {
                latest = jobs.Values.Where(job => job.ThreadId == id).MaxBy(job => job.QueueOrder)!;
                summary = ReconcileSummary(summary, CurrentJob(RootJob(latest)));
            }
            var title = CodexJson.Text(thread, "name");
            sessions[index] = new(id, CodexJson.Clip(title.Length > 0 ? title : root.SessionName, 120), applicationId, root.Cwd,
                summary.Preview, CodexJson.Field(thread, "updatedAt").GetInt64(), summary.State,
                latest.RootId ?? latest.Id, summary.CompletionId, AcceptedAt(latest), ThreadAccess(id), parentId);
        });
        var count = sessions.Length;
        object Result() => new { sessions = sessions.Take(count).ToArray(),
            nextCursor = (more || count < sessions.Length) && count > 0 ? children[count - 1].Id : null };
        while (count > 1 && JsonSerializer.SerializeToUtf8Bytes(Result(), WorkshopProtocol.Json).Length > 56 * 1024) count--;
        if (JsonSerializer.SerializeToUtf8Bytes(Result(), WorkshopProtocol.Json).Length > 56 * 1024)
            throw new WorkshopException("codex_sidechat_too_large", "侧聊记录过大，无法读取列表。");
        return Result();
    }

    public async Task<object?> DeleteSidechatAsync(JsonElement parameters, CancellationToken token)
    {
        CodexJson.Keys(parameters, "threadId", "parentThreadId", "applicationId");
        var id = ThreadId(parameters);
        var parentId = OperationId(parameters, "parentThreadId");
        var applicationId = CodexJson.Required(parameters, "applicationId", 100);
        if (id == parentId) throw CodexJson.Invalid();
        await sidechatGate.WaitAsync(token);
        try
        {
            WorkshopJob root;
            lock (gate)
            {
                RecoverJobs();
                root = SidechatRoot(id) ?? throw new WorkshopException("codex_sidechat_invalid", "此会话不是所选主会话的侧聊。");
                if (root.ParentThreadId != parentId || root.ApplicationId != applicationId)
                    throw new WorkshopException("codex_sidechat_invalid", "侧聊与主会话或项目不一致。");
                if (root.SidechatDeleted)
                {
                    ClearSidechatRecords(root);
                    return new { threadId = id, deleted = true };
                }
                if (changingArchive.Contains(id) || jobs.Values.Any(job => job.ThreadId == id &&
                    (job.Active || job.State is "queued" or "paused" or "steering")))
                    throw new WorkshopException("codex_busy", "请先结束侧聊任务并处理排队消息，再删除侧聊。");
                changingArchive.Add(id); // Share lifecycle exclusion with sending, compaction and archiving.
            }
            try
            {
                CancelPredictions(id);
                await workers.ReleaseIdleAsync(id, token);
                var thread = await ThreadAsync(id, false, token);
                if (ApplicationFor(CodexJson.Text(thread, "cwd"))?.Id != applicationId)
                    throw new WorkshopException("codex_workspace_invalid", "侧聊与所选项目不一致。");
                if (CodexJson.Text(CodexJson.Field(thread, "status"), "type") == "active")
                    throw new WorkshopException("codex_busy", "侧聊仍在执行任务，请结束后再删除。");
                var access = ThreadAccess(id);
                if (access.State != "available")
                    throw new WorkshopException("codex_busy", "侧聊被其他客户端占用或状态尚未确认，请稍后再删除。");
                await ReadAsync("thread/delete", new { threadId = id }, token);
                lock (gate)
                {
                    // Keep content-free request tombstones: a lost reply or an old
                    // request retry must never recreate a deleted discussion.
                    root.SidechatDeleted = true;
                    Persist(root); // Durable acknowledgement precedes best-effort content cleanup.
                    ClearSidechatRecords(root);
                }
                return new { threadId = id, deleted = true };
            }
            finally { lock (gate) changingArchive.Remove(id); }
        }
        finally { sidechatGate.Release(); }
    }

    // gate is held. Repeated deletes also complete any previously interrupted cleanup.
    private void ClearSidechatRecords(WorkshopJob root)
    {
        var id = root.ThreadId!;
        var removed = jobs.Values.Where(job => job.ThreadId == id).ToArray();
        var images = removed.SelectMany(job => job.ImageIds).Distinct().ToArray();
        foreach (var job in removed)
        {
            job.SidechatDeleted = true;
            job.InputMessage = ""; job.ReplySummary = ""; job.SessionName = "";
            job.ImageIds = []; job.Message = null; job.Plan = null; job.Prediction = null;
            job.Commands.Clear(); job.QuestionNotifications.Clear(); job.NotificationAcknowledged = true;
            Persist(job);
            File.Delete(EventPath(job.Id));
        }
        foreach (var image in images.Where(image => Guid.TryParse(image, out _) && !jobs.Values.Any(job => job.ImageIds.Contains(image))))
            File.Delete(UploadPath(image));
        historyPages.Clear(); turnSummaryPages.Remove(id); catalogPages.Clear();
        foreach (var key in artifacts.Where(entry => entry.Value.ThreadId == id).Select(entry => entry.Key).ToArray()) artifacts.Remove(key);
        artifactRoots.Remove(id);
    }
}
