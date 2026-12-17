using System;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Kage.Platform;

internal sealed partial class CodeWorkshop
{
    public async Task<object?> RenameAsync(JsonElement parameters, CancellationToken token)
    {
        CodexJson.Keys(parameters, "threadId", "applicationId", "name");
        var id = ThreadId(parameters);
        var name = CodexJson.Required(parameters, "name", 120).Trim();
        if (name.Length == 0 || name.Any(char.IsControl)) throw CodexJson.Invalid();
        var thread = await ThreadAsync(id, false, token);
        if (ApplicationFor(CodexJson.Text(thread, "cwd"))?.Id != CodexJson.Required(parameters, "applicationId", 100))
            throw new WorkshopException("codex_workspace_invalid", "会话与所选项目不一致，请刷新列表。");
        await titleGate.WaitAsync(token);
        try
        {
            await ReadAsync("thread/name/set", new { threadId = id, name }, token);
            lock (gate)
            {
                RecoverJobs();
                foreach (var job in jobs.Values.Where(job => job.ThreadId == id))
                { job.AutomaticTitle = false; job.SessionName = name; Persist(job); }
                catalogPages.Clear();
                historyPages.Clear();
            }
        }
        finally { titleGate.Release(); }
        return new { threadId = id, name };
    }

    public async Task<object?> CompactAsync(JsonElement parameters, CancellationToken token)
    {
        CodexJson.Keys(parameters, "threadId", "applicationId", "requestId", "permission", "notificationChannel");
        var channel = NotificationChannel(parameters);
        var threadId = ThreadId(parameters);
        var id = OperationId(parameters, "requestId");
        var applicationId = CodexJson.Required(parameters, "applicationId", 100);
        var permission = CodexJson.Required(parameters, "permission", 20);
        if (permission is not ("ask" or "auto" or "full" or "custom")) throw CodexJson.Invalid();
        var fingerprint = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes("compact\n" + applicationId + "\n" + threadId + "\n" + permission)));
        if (channel.Length > 0) fingerprint = Digest(fingerprint + "\nnotificationChannel:" + channel);
        lock (gate)
        {
            RecoverJobs();
            if (jobs.ContainsKey(id) || System.IO.File.Exists(JobPath(id)))
            {
                var old = GetJob(id);
                if (old.SidechatDeleted) throw new WorkshopException("codex_sidechat_deleted", "此侧聊已删除。");
                if (old.Fingerprint != fingerprint) throw new WorkshopException("codex_request_conflict", "请求 ID 已用于其他操作。");
                return Summary(old);
            }
            if (changingArchive.Contains(threadId) || jobs.Values.Any(job => job.ThreadId == threadId &&
                (job.Active || job.State is "queued" or "paused" or "steering")))
                throw new WorkshopException("codex_busy", "请先结束当前任务并处理排队消息，再压缩上下文。");
            changingArchive.Add(threadId);
        }
        try
        {
            var thread = await ThreadAsync(threadId, false, token);
            var cwd = CodexJson.Text(thread, "cwd");
            if (ApplicationFor(cwd)?.Id != applicationId)
                throw new WorkshopException("codex_workspace_invalid", "会话与所选项目不一致，请刷新列表。");
            if (CodexJson.Text(CodexJson.Field(thread, "status"), "type") == "active")
                throw new WorkshopException("codex_busy", "会话仍在执行任务，请结束后再压缩。");
            RequireThreadAccess(threadId);
            token.ThrowIfCancellationRequested();
            lock (gate)
            {
                var job = new WorkshopJob { Id = id, Fingerprint = fingerprint, ApplicationId = applicationId,
                    Cwd = cwd, ThreadId = threadId, IsCompaction = true, Permission = permission,
                    NotificationChannel = channel,
                    SessionName = NotificationText(CodexJson.Text(thread, "name"), 120), QueueOrder = DateTime.UtcNow.Ticks };
                StartCompaction(job, "正在压缩上下文…");
                return Summary(job);
            }
        }
        finally { lock (gate) changingArchive.Remove(threadId); }
    }

    // Called under gate as the completed turn releases its writer. Reserve the
    // thread in the same critical section, before accepting another start.
    private Task? TryStartAutoCompaction(WorkshopJob source)
    {
        if (source.IsCompaction || source.State != "completed" || source.StopRequested || source.UserStopped ||
            !source.HasTurnUsage || source.ContextUsage?.ShouldCompact != true || source.ThreadId is not { } threadId ||
            stopping.IsCancellationRequested || changingArchive.Contains(threadId) ||
            jobs.Values.Any(other => (other.ThreadId == threadId || other.RootId == (source.RootId ?? source.Id)) &&
                (other.Active || other.State is "queued" or "paused" or "steering"))) return null;

        try
        {
            var job = new WorkshopJob {
                Id = Guid.NewGuid().ToString("D"), IsCompaction = true, QueueOrder = DateTime.UtcNow.Ticks,
                ApplicationId = source.ApplicationId, Cwd = source.Cwd, ThreadId = threadId, SessionName = source.SessionName,
                Permission = source.Permission, Model = source.Model, ServiceTier = source.ServiceTier,
                ReasoningEffort = source.ReasoningEffort, CollaborationMode = source.CollaborationMode,
                NotificationAcknowledged = true
            };
            return StartCompaction(job, "上下文剩余不超过 20%，正在自动压缩…");
        }
        catch (Exception error) when (error is not OutOfMemoryException)
        {
            // A maintenance failure must not change the user's completed result.
            queryLog.Write("thread/compact/auto", 0, 0, error.GetType().Name);
            return null;
        }
    }

    private Task StartCompaction(WorkshopJob job, string notice)
    {
        Append(job, new("notice", job.Id, notice));
        Persist(job);
        jobs.Add(job.Id, job);
        return job.Worker = Task.Run(() => ExecuteAsync(job, "", "", job.Model, job.Permission, [], job.ServiceTier));
    }
}
