using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Kage.Core;

namespace Kage.Platform;

internal static class WorkshopUpdateResume
{
    internal sealed record Item(string JobId, string ThreadId, string TurnId, string ContinuationId, string[] QueuedIds,
        string State = "pending", string? Message = null);
    internal sealed record Ticket(string UpdateId, string State, Item[] Items);
    internal static string DirectoryFor(string storage) => Path.Combine(storage, "update-resume");
    internal static string ContinuationId(string update, string job) =>
        new Guid(SHA256.HashData(Encoding.UTF8.GetBytes("hako-update-resume/1\n" + update + "\n" + job))[..16]).ToString("D");

    internal static void Record(string profile, AgentUpdateNotifications.Notice notice)
    {
        var storage = Path.Combine(profile, "code-workshop");
        var directory = DirectoryFor(storage);
        var updateId = Guid.Parse(notice.UpdateId).ToString("D");
        var path = Path.Combine(directory, updateId + ".json");
        if (notice.Stage == "started")
        {
            if (File.Exists(path) || !Directory.Exists(storage)) return;
            var jobs = new List<WorkshopJob>();
            foreach (var file in Directory.EnumerateFiles(storage, "*.json"))
            {
                if (!Guid.TryParseExact(Path.GetFileNameWithoutExtension(file), "D", out _)) continue;
                var job = ReadJson<WorkshopJob>(file)
                    ?? throw new InvalidDataException("Cannot capture update resume state.");
                if (job.Id != Path.GetFileNameWithoutExtension(file)) throw new InvalidDataException("Invalid update resume job identity.");
                jobs.Add(job);
            }
            var items = jobs.Where(job => job.State is "running" or "starting" && job.Submitted && !job.IsCompaction &&
                    !job.UserStopped && job.ParentThreadId is null && job.ThreadId is not null && job.TurnId is not null)
                .GroupBy(job => job.ThreadId!).Select(group => group.OrderByDescending(job => job.QueueOrder).First())
                .Select(job => new Item(job.Id, job.ThreadId!, job.TurnId!, ContinuationId(updateId, job.Id),
                    jobs.Where(value => value.ThreadId == job.ThreadId && value.State == "queued" && !value.Submitted)
                        .OrderBy(value => value.QueueOrder).Select(value => value.Id).ToArray())).ToArray();
            if (items.Length > 0) Write(path, new(updateId, "captured", items));
        }
        else if (File.Exists(path))
        {
            var ticket = Read(path);
            if (ticket.State == "captured") Write(path, ticket with { State = notice.Stage == "completed" && notice.Running ? "ready" : "cancelled" });
        }
    }
    internal static T? ReadJson<T>(string path)
    {
        using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        return JsonSerializer.Deserialize<T>(file, WorkshopProtocol.Json);
    }
    internal static Ticket Read(string path) => ReadJson<Ticket>(path)
        ?? throw new InvalidDataException("Invalid update resume ticket.");
    internal static void Write(string path, Ticket ticket)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try { File.WriteAllBytes(temporary, JsonSerializer.SerializeToUtf8Bytes(ticket, WorkshopProtocol.Json)); File.Move(temporary, path, true); }
        finally { if (File.Exists(temporary)) File.Delete(temporary); }
    }
}

internal sealed partial class CodeWorkshop
{
    private Task updateResumeWorker = Task.CompletedTask;
    private const string UpdateResumeMessage = "Kage 更新已完成，上一轮因更新中断。请根据本会话已有上下文继续用户尚未完成的任务，先核对已执行操作和外部状态，避免重复提交、安装或发送。用户的取消、暂停及最新指令优先；若任务已经完成，只报告已有结果。";

    private async Task ResumeAfterUpdateLoopAsync()
    {
        try
        {
            while (!stopping.IsCancellationRequested)
            {
                try { await ResumeAfterUpdateAsync(stopping.Token); }
                catch (Exception error) when (error is not OperationCanceledException and not OutOfMemoryException)
                { queryLog.Write("update/resume", 0, 0, error.GetType().Name); }
                await Task.Delay(2000, stopping.Token);
            }
        }
        catch (OperationCanceledException) when (stopping.IsCancellationRequested) { }
    }

    internal async Task ResumeAfterUpdateAsync(CancellationToken token)
    {
        var directory = WorkshopUpdateResume.DirectoryFor(storage);
        if (!Directory.Exists(directory)) return;
        foreach (var path in Directory.EnumerateFiles(directory, "*.json"))
        {
            var ticket = WorkshopUpdateResume.Read(path);
            if (ticket.State != "ready") continue;
            if (!Guid.TryParseExact(ticket.UpdateId, "D", out _) || Path.GetFileNameWithoutExtension(path) != ticket.UpdateId)
                throw new InvalidDataException("Update resume ticket identity mismatch.");
            for (var index = 0; index < ticket.Items.Length; index++)
            {
                var item = ticket.Items[index];
                if (item.State != "pending") continue;
                if (!Guid.TryParseExact(item.JobId, "D", out _) || !Guid.TryParseExact(item.ThreadId, "D", out _) ||
                    item.QueuedIds.Any(id => !Guid.TryParseExact(id, "D", out _)) ||
                    item.ContinuationId != WorkshopUpdateResume.ContinuationId(ticket.UpdateId, item.JobId))
                    throw new InvalidDataException("Update resume operation identity mismatch.");
                WorkshopJob original;
                lock (gate)
                {
                    RecoverJobs(); original = GetJob(item.JobId);
                    if (original.ThreadId != item.ThreadId || original.TurnId != item.TurnId) throw new InvalidDataException("Update resume source changed.");
                    if (jobs.ContainsKey(item.ContinuationId) || File.Exists(JobPath(item.ContinuationId)))
                    { ticket.Items[index] = item with { State = "resumed" }; continue; }
                    if (original.UserStopped || RootJob(original).UserStopped || original.SidechatDeleted)
                    { ticket.Items[index] = item with { State = "skipped", Message = "任务已完成、停止或删除。" }; continue; }
                    if (jobs.Values.Any(job => job.ThreadId == item.ThreadId && job.Active) || readWriter(item.ThreadId) != CodexWriterState.Free) continue;
                }
                var page = await ReadAsync("thread/turns/list", new { threadId = item.ThreadId, limit = 1, sortDirection = "desc", itemsView = "notLoaded" }, token);
                var latest = CodexJson.Items(CodexJson.Field(page, "data")).FirstOrDefault();
                var state = CodexJson.Text(latest, "status");
                if (CodexJson.Text(latest, "id") != item.TurnId || state == "failed")
                { ticket.Items[index] = item with { State = "skipped", Message = "原轮次已完成或会话已有新的轮次。" }; continue; }
                if (state is not ("completed" or "interrupted" or "inProgress")) continue;
                lock (gate)
                {
                    if (original.UserStopped || RootJob(original).UserStopped || readWriter(item.ThreadId) != CodexWriterState.Free ||
                        jobs.Values.Any(job => job.ThreadId == item.ThreadId && job.Active)) continue;
                    var root = RootJob(original);
                    if (jobs.Values.Any(job => job.ThreadId == item.ThreadId && job.QueueOrder > original.QueueOrder &&
                        job.Id != item.ContinuationId && !item.QueuedIds.Contains(job.Id)))
                    { ticket.Items[index] = item with { State = "skipped", Message = "会话已有新的消息。" }; continue; }
                    WorkshopJob predecessor = original;
                    if (state == "completed")
                    {
                        original.State = "completed"; original.Outcome = "completed"; original.Message = null; Persist(original);
                    }
                    else
                    {
                        original.State = "interrupted"; original.Outcome = "interrupted";
                        original.Message = "此轮在 Kage 更新时中断，已安排在原会话续接。"; Persist(original);
                        var continuation = new WorkshopJob {
                            Id = item.ContinuationId, RootId = root.Id, Fingerprint = item.ContinuationId,
                            ApplicationId = original.ApplicationId, Cwd = original.Cwd, ThreadId = original.ThreadId,
                            SessionName = original.SessionName, InputMessage = UpdateResumeMessage,
                            Model = original.Model, Permission = original.Permission, ServiceTier = original.ServiceTier,
                            ReasoningEffort = original.ReasoningEffort, CollaborationMode = original.CollaborationMode,
                            NotificationScope = original.NotificationScope, NotificationChannel = original.NotificationChannel,
                            QueueOrder = original.QueueOrder + 1
                        };
                        Persist(continuation); jobs.Add(continuation.Id, continuation); AppendFollowup(continuation);
                        continuation.Worker = Task.Run(() => ExecuteAsync(continuation, "", continuation.InputMessage,
                            continuation.Model, continuation.Permission, [], continuation.ServiceTier));
                        predecessor = continuation;
                    }
                    foreach (var queuedId in item.QueuedIds)
                    {
                        var queued = GetJob(queuedId);
                        if (queued.Submitted || queued.UserStopped || queued.State != "paused" || queued.RootId != root.Id) continue;
                        queued.State = "queued"; Persist(queued); AppendFollowup(queued);
                        var previous = predecessor;
                        queued.Worker = Task.Run(() => ExecuteQueuedAsync(queued, previous)); predecessor = queued;
                    }
                    ticket.Items[index] = item with { State = "resumed" };
                }
            }
            if (ticket.Items.All(item => item.State != "pending")) ticket = ticket with { State = "complete" };
            WorkshopUpdateResume.Write(path, ticket);
        }
    }
}
