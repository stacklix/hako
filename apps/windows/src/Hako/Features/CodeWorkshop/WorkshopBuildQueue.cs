using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;

namespace Hako.Platform;

internal sealed record WorkshopBuildQueueJob(string Id, string? ThreadId, string Cwd, string State);
internal sealed record WorkshopBuildQueue(DateTimeOffset CheckedAt, string Project, string ThreadId, string? ExcludedThreadId,
    WorkshopBuildQueueJob[] Running, WorkshopBuildQueueJob[] Queued, WorkshopBuildQueueJob[] Waiting,
    WorkshopBuildQueueJob[] Paused, string[] Unknown)
{
    public bool CanBuild => Running.Length == 0 && Queued.Length == 0 && Unknown.Length == 0;
}

internal sealed partial class CodeWorkshop
{
    // A local CLI query: unlike the catalog, this reads the live scheduler and
    // selects one conversation without paging, resuming it, or exposing message bodies.
    internal async Task<WorkshopBuildQueue> ReadBuildQueueAsync(string project, string threadId, string? excludedThreadId, CancellationToken token)
    {
        if (!Guid.TryParseExact(threadId, "D", out _) ||
            excludedThreadId is not null && !StringComparer.OrdinalIgnoreCase.Equals(threadId, excludedThreadId))
            throw new ArgumentException("队列查询需要指定会话，且只能排除该会话的当前执行。");
        var identity = await BuildProjectIdentityAsync(project, token);
        WorkshopBuildQueueJob[] before;
        string[] failures;
        lock (gate)
        {
            RecoverJobs();
            before = BuildQueueJobs(threadId);
            failures = recoveryFailures.ToArray();
        }
        var unknown = new List<string>(failures);
        var selected = new List<WorkshopBuildQueueJob>();
        foreach (var group in before.GroupBy(job => job.Cwd, StringComparer.OrdinalIgnoreCase))
        {
            try
            {
                if (StringComparer.OrdinalIgnoreCase.Equals(identity, await BuildProjectIdentityAsync(group.Key, token)))
                    selected.AddRange(group);
                else unknown.Add("指定会话的任务与请求项目不一致。");
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or WorkshopException)
            { unknown.Add("无法确认任务的项目归属：" + string.Join(",", group.Select(job => job.Id))); }
        }
        lock (gate)
            if (!before.SequenceEqual(BuildQueueJobs(threadId))) unknown.Add("查询期间本会话队列发生变化，请重新检查。");
        unknown.AddRange(selected.Where(job => job.State == "unknown").Select(job => "会话任务状态待确认：" + job.Id));
        return new(DateTimeOffset.UtcNow, identity, threadId, excludedThreadId,
            selected.Where(job => job.State is not ("queued" or "paused" or "waiting" or "unknown") &&
                (excludedThreadId is null || !StringComparer.OrdinalIgnoreCase.Equals(job.ThreadId, excludedThreadId))).ToArray(),
            selected.Where(job => job.State == "queued").ToArray(),
            selected.Where(job => job.State == "waiting").ToArray(),
            selected.Where(job => job.State == "paused").ToArray(), unknown.ToArray());
    }

    private WorkshopBuildQueueJob[] BuildQueueJobs(string threadId) => jobs.Values
        .Where(job => StringComparer.OrdinalIgnoreCase.Equals(job.ThreadId, threadId) &&
            (job.Active || job.State is "queued" or "paused" or "steering" or "unknown"))
        .Select(job => new WorkshopBuildQueueJob(job.Id, job.ThreadId, job.Cwd,
            job.State == "steering" ? "queued" : job.State == "waiting" && job.Approvals.Count == 0 ? "running" : job.State))
        .OrderBy(job => job.Id, StringComparer.Ordinal).ToArray();

    internal static async Task<string> BuildProjectIdentityAsync(string directory, CancellationToken token)
    {
        directory = NormalizeWorkspacePath(directory);
        if (!Directory.Exists(directory)) throw new IOException("构建项目目录不存在。");
        var result = await GitCommand.RunAsync(directory, token, ["rev-parse", "--path-format=absolute", "--git-common-dir"]);
        if (result.ExitCode != 0) throw new WorkshopException("build_project_unknown", "无法确认构建项目的 Git 仓库身份。");
        return NormalizeWorkspacePath(result.Output.Trim());
    }
}
