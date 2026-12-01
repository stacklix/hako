using System;
using System.Collections.Generic;
using System.Collections.Concurrent;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Hako.Platform;

internal sealed record WorkshopWorktree(string Id, string Path, string Branch, bool IsMain, bool Locked, bool Missing, int? Changes = null);
internal sealed record WorkshopRepository(WorkshopApplication Application, string CommonDirectory, WorkshopWorktree[] Worktrees);

internal sealed partial class CodeWorkshop
{
    private readonly SemaphoreSlim worktreeGate = new(1, 1);
    private WorkshopRepository[]? repositories;
    private Dictionary<string, WorkshopApplication> rememberedWorktrees = new(StringComparer.OrdinalIgnoreCase);
    private long worktreesCheckedAt;
    private string WorktreeIndexPath => Path.Combine(storage, "worktree-projects.json");

    private static string NormalizeWorkspacePath(string path)
    {
        var value = Path.GetFullPath(path);
        if (value.StartsWith(@"\\?\UNC\", StringComparison.OrdinalIgnoreCase)) value = @"\\" + value[8..];
        else if (value.StartsWith(@"\\?\", StringComparison.Ordinal)) value = value[4..];
        return Path.TrimEndingDirectorySeparator(value);
    }
    private static string WorkspaceId(string path) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(
        NormalizeWorkspacePath(path).ToUpperInvariant())))[..16].ToLowerInvariant();

    internal static bool WorkspaceContains(string parent, string path)
    {
        if (!Path.IsPathFullyQualified(path) || !Path.IsPathFullyQualified(parent)) return false;
        var relative = Path.GetRelativePath(NormalizeWorkspacePath(parent), NormalizeWorkspacePath(path));
        return relative == "." || relative != ".." && !relative.StartsWith(".." + Path.DirectorySeparatorChar, StringComparison.Ordinal)
            && !Path.IsPathRooted(relative);
    }

    private static bool SafeWorkspacePath(string path, string parent)
    {
        path = NormalizeWorkspacePath(path); parent = NormalizeWorkspacePath(parent);
        return string.Equals(path, parent, StringComparison.OrdinalIgnoreCase) ? !IsReparse(path) : SafePath(path, parent);
    }

    internal static WorkshopWorktree[] ParseWorktrees(string output)
    {
        var result = new List<WorkshopWorktree>();
        string path = "", branch = "";
        bool locked = false, missing = false;
        void Add()
        {
            if (path.Length == 0) return;
            result.Add(new(WorkspaceId(path), path, branch, result.Count == 0, locked, missing || !Directory.Exists(path)));
            path = ""; branch = ""; locked = false; missing = false;
        }
        foreach (var field in output.Split('\0'))
        {
            if (field.Length == 0) { Add(); continue; }
            if (field.StartsWith("worktree ", StringComparison.Ordinal)) path = NormalizeWorkspacePath(field[9..]);
            else if (field.StartsWith("branch refs/heads/", StringComparison.Ordinal)) branch = field[18..];
            else if (field == "locked" || field.StartsWith("locked ", StringComparison.Ordinal)) locked = true;
            else if (field == "prunable" || field.StartsWith("prunable ", StringComparison.Ordinal)) missing = true;
        }
        Add();
        return result.ToArray();
    }

    private static async Task<string> WorktreeGit(string directory, CancellationToken token, params string[] arguments)
    {
        var result = await GitCommand.RunAsync(directory, token, arguments);
        if (result.ExitCode != 0) throw new WorkshopException("worktree_git_failed",
            "Git 操作失败。请检查分支是否存在或已被占用、工作目录是否有未提交文件。未强制删除任何文件。");
        return result.Output;
    }

    private async Task RefreshWorktreesAsync(CancellationToken token, bool force = false)
    {
        await worktreeGate.WaitAsync(token);
        try { await RefreshWorktreesCoreAsync(token, force); }
        finally { worktreeGate.Release(); }
    }

    private async Task RefreshWorktreesCoreAsync(CancellationToken token, bool force = true)
    {
        if (!force && repositories is not null && Environment.TickCount64 - worktreesCheckedAt < 10_000) return;
        var found = new ConcurrentDictionary<string, WorkshopRepository>(StringComparer.OrdinalIgnoreCase);
        var directories = Directory.Exists(root) ? Directory.EnumerateDirectories(root).Where(directory => !IsReparse(directory) &&
            (Directory.Exists(Path.Combine(directory, ".git")) || File.Exists(Path.Combine(directory, ".git"))))
            .Order(StringComparer.OrdinalIgnoreCase).Take(100).ToArray() : [];
        await Parallel.ForEachAsync(directories, new ParallelOptions { MaxDegreeOfParallelism = 4, CancellationToken = token }, async (directory, cancellation) =>
        {
            var common = await GitCommand.RunAsync(directory, cancellation, ["rev-parse", "--path-format=absolute", "--git-common-dir"]);
            if (common.ExitCode != 0)
            {
                // Keep project discovery independent of repository health.
                found[directory] = new(Application(directory), "", []);
                return;
            }
            var identity = NormalizeWorkspacePath(common.Output.Trim());
            if (found.ContainsKey(identity)) return;
            var trees = ParseWorktrees(await WorktreeGit(directory, cancellation, "worktree", "list", "--porcelain", "-z"));
            var main = trees.FirstOrDefault(tree => tree.IsMain);
            found[identity] = new(Application(main?.Path ?? directory) with { Worktrees = trees }, identity, trees);
        });
        var next = found.Values.OrderBy(repo => repo.Application.Path, StringComparer.OrdinalIgnoreCase).ToArray();
        var known = new Dictionary<string, WorkshopApplication>(rememberedWorktrees, StringComparer.OrdinalIgnoreCase);
        if (File.Exists(WorktreeIndexPath))
            foreach (var entry in JsonSerializer.Deserialize<Dictionary<string, WorkshopApplication>>(
                File.ReadAllBytes(WorktreeIndexPath), WorkshopProtocol.Json) ?? []) known.TryAdd(entry.Key, entry.Value);
        foreach (var repo in next)
            foreach (var tree in repo.Worktrees) known[tree.Path] = repo.Application;
        if (next.Any(repo => repo.Worktrees.Length > 0))
        {
            Directory.CreateDirectory(storage);
            var temporary = WorktreeIndexPath + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                File.WriteAllBytes(temporary, JsonSerializer.SerializeToUtf8Bytes(known, WorkshopProtocol.Json));
                File.Move(temporary, WorktreeIndexPath, true);
            }
            finally { if (File.Exists(temporary)) File.Delete(temporary); }
        }
        rememberedWorktrees = known;
        repositories = next;
        worktreesCheckedAt = Environment.TickCount64;
    }

    private WorkshopRepository Repository(string applicationId) => repositories?.FirstOrDefault(repo => repo.Application.Id == applicationId)
        ?? throw new WorkshopException("codex_application_missing", "项目目录已变化，请刷新项目列表。");

    // Shared handles span execution, file operations and the separate command host.
    // Exclusive deletion handles make the final busy check and removal indivisible
    // relative to operations accepted by this Agent. No process is terminated.
    internal FileStream AcquireWorkspace(string path, bool exclusive = false)
    {
        if (!Directory.Exists(path)) throw new WorkshopException("worktree_missing", "会话绑定的工作区已不存在，请创建新会话选择工作区。");
        var directory = Path.Combine(storage, "workspace-locks");
        Directory.CreateDirectory(directory);
        var tree = repositories?.SelectMany(repo => repo.Worktrees).Where(tree => WorkspaceContains(tree.Path, path))
            .OrderByDescending(tree => tree.Path.Length).FirstOrDefault();
        var file = Path.Combine(directory, WorkspaceId(tree?.Path ?? path) + ".lock");
        try
        {
            if (!File.Exists(file))
            {
                using var initialize = new FileStream(file, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.ReadWrite);
            }
            var lease = new FileStream(file, FileMode.Open, exclusive ? FileAccess.ReadWrite : FileAccess.Read,
                exclusive ? FileShare.None : FileShare.Read);
            if (!Directory.Exists(path)) { lease.Dispose(); throw new WorkshopException("worktree_missing", "工作区已被删除。"); }
            return lease;
        }
        catch (IOException) { throw new WorkshopException("worktree_busy", "工作区正在执行任务或删除中，请稍后重试。"); }
    }

    internal async Task<string> ResolveWorkspaceAsync(JsonElement parameters, CancellationToken token)
    {
        await RefreshWorktreesAsync(token);
        var applicationId = CodexJson.Required(parameters, "applicationId", 16);
        var repo = Repository(applicationId);
        var threadId = CodexJson.Text(parameters, "threadId");
        var worktreeId = CodexJson.Text(parameters, "worktreeId");
        if (worktreeId.Length > 16) throw CodexJson.Invalid();
        if (worktreeId.Length > 0 && !repo.Worktrees.Any(tree => tree.Id == worktreeId))
        {
            await RefreshWorktreesAsync(token, force: true);
            repo = Repository(applicationId);
        }
        string path;
        if (threadId.Length > 0)
        {
            var thread = await ThreadAsync(ThreadId(parameters), false, token);
            path = CodexJson.Text(thread, "cwd");
            repo = Repository(applicationId);
            if (ApplicationFor(path)?.Id != applicationId) throw new WorkshopException("codex_workspace_invalid", "会话与所选项目不一致。");
            if (worktreeId.Length > 0 && !repo.Worktrees.Any(tree => tree.Id == worktreeId && WorkspaceContains(tree.Path, path)))
                throw new WorkshopException("codex_workspace_invalid", "已有会话不能切换绑定工作区。");
        }
        else path = worktreeId.Length == 0 ? repo.Application.Path : repo.Worktrees.FirstOrDefault(tree => tree.Id == worktreeId && !tree.Missing)?.Path
            ?? throw new WorkshopException("worktree_missing", "所选工作区已不存在，请刷新后重新选择。");
        var live = repo.Worktrees.Where(tree => WorkspaceContains(tree.Path, path)).OrderByDescending(tree => tree.Path.Length).FirstOrDefault();
        if (live is null && repo.CommonDirectory.Length > 0)
        {
            await RefreshWorktreesAsync(token, force: true);
            repo = Repository(applicationId);
            live = repo.Worktrees.Where(tree => WorkspaceContains(tree.Path, path)).OrderByDescending(tree => tree.Path.Length).FirstOrDefault();
        }
        if (!Directory.Exists(path) || live?.Missing == true || live is null && repo.CommonDirectory.Length > 0)
            throw new WorkshopException("worktree_missing", "会话绑定的工作区已不存在，请创建新会话选择工作区。");
        if (!SafeWorkspacePath(path, live?.Path ?? repo.Application.Path)) throw CodexJson.Invalid();
        return path;
    }

    public async Task<object?> WorktreesAsync(JsonElement parameters, CancellationToken token)
    {
        CodexJson.Keys(parameters, "applicationId");
        await RefreshWorktreesAsync(token, force: true);
        var repo = Repository(CodexJson.Required(parameters, "applicationId", 16));
        if (repo.CommonDirectory.Length == 0) throw new WorkshopException("worktree_git_failed", "当前目录不是可用的 Git 仓库。");
        var branches = (await WorktreeGit(repo.Application.Path, token, "for-each-ref", "--format=%(refname:short)", "refs/heads/"))
            .Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        var worktrees = repo.Worktrees.ToArray();
        await Parallel.ForEachAsync(Enumerable.Range(0, worktrees.Length),
            new ParallelOptions { MaxDegreeOfParallelism = 4, CancellationToken = token }, async (index, cancellation) =>
        {
            if (worktrees[index].Missing) return;
            var status = await GitCommand.RunAsync(worktrees[index].Path, cancellation,
                ["status", "--porcelain=v1", "--untracked-files=all", "-z"]);
            if (status.ExitCode != 0) return;
            var fields = status.Output.Split('\0', StringSplitOptions.RemoveEmptyEntries);
            var count = 0;
            for (var position = 0; position < fields.Length; position++)
            {
                count++;
                if (fields[position].Length >= 2 && (fields[position][0] is 'R' or 'C' || fields[position][1] is 'R' or 'C')) position++;
            }
            worktrees[index] = worktrees[index] with { Changes = count };
        });
        return new { worktrees, branches };
    }

    public async Task<object?> CreateWorktreeAsync(JsonElement parameters, CancellationToken token)
    {
        CodexJson.Keys(parameters, "applicationId", "requestId", "branch", "baseBranch");
        var request = OperationId(parameters, "requestId");
        var applicationId = CodexJson.Required(parameters, "applicationId", 16);
        var branch = CodexJson.Required(parameters, "branch", 200);
        var basis = CodexJson.Required(parameters, "baseBranch", 200);
        if (branch.StartsWith('-') || basis.StartsWith('-')) throw CodexJson.Invalid();
        await worktreeGate.WaitAsync(token);
        try
        {
            await RefreshWorktreesCoreAsync(token);
            var repo = Repository(applicationId);
            var destination = Path.GetFullPath(Path.Combine(root, ".hako-worktrees", applicationId, request));
            var receipt = Path.Combine(storage, "worktree-create-" + request + ".json");
            var identity = JsonSerializer.Serialize(new { applicationId, branch, basis, destination }, WorkshopProtocol.Json);
            if (File.Exists(receipt) && File.ReadAllText(receipt) != identity)
                throw new WorkshopException("worktree_request_conflict", "请求 ID 已用于另一个工作区，请先核对原请求结果。");
            var existing = repo.Worktrees.FirstOrDefault(tree => tree.Id == WorkspaceId(destination));
            if (existing is not null && File.Exists(receipt)) return existing;
            if ((await GitCommand.RunAsync(repo.Application.Path, token, ["check-ref-format", "--branch", branch])).ExitCode != 0 ||
                (await GitCommand.RunAsync(repo.Application.Path, token, ["check-ref-format", "--branch", basis])).ExitCode != 0)
                throw new WorkshopException("worktree_branch_invalid", "请输入有效的分支名称。");
            var revision = (await WorktreeGit(repo.Application.Path, token, "rev-parse", "--verify", "refs/heads/" + basis + "^{commit}")).Trim();
            Directory.CreateDirectory(storage);
            if (!File.Exists(receipt)) File.WriteAllText(receipt, identity);
            Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
            if (!SafePath(Path.GetDirectoryName(destination)!, root)) throw CodexJson.Invalid();
            await WorktreeGit(repo.Application.Path, token, "worktree", "add", "-b", branch, "--", destination, revision);
            await RefreshWorktreesCoreAsync(token);
            lock (gate) catalogPages.Clear();
            return Repository(applicationId).Worktrees.Single(tree => tree.Id == WorkspaceId(destination));
        }
        finally { worktreeGate.Release(); }
    }

    public async Task<object?> DeleteWorktreeAsync(JsonElement parameters, CancellationToken token)
    {
        CodexJson.Keys(parameters, "applicationId", "worktreeId");
        await worktreeGate.WaitAsync(token);
        try
        {
            await RefreshWorktreesCoreAsync(token);
            var repo = Repository(CodexJson.Required(parameters, "applicationId", 16));
            var tree = repo.Worktrees.FirstOrDefault(tree => tree.Id == CodexJson.Required(parameters, "worktreeId", 16));
            if (tree is null) return new { deleted = true };
            if (tree.IsMain || tree.Locked || tree.Missing || !SafeWorkspacePath(tree.Path, tree.Path))
                throw new WorkshopException("worktree_protected", "主工作区、已锁定或不可用的工作区不能删除。");
            using var lease = AcquireWorkspace(tree.Path, exclusive: true);
            lock (gate)
            {
                RecoverJobs();
                if (jobs.Values.Any(job => WorkspaceContains(tree.Path, job.Cwd) &&
                    (job.Active || job.State is "queued" or "paused" or "steering")))
                    throw new WorkshopException("worktree_busy", "此工作区有执行中或待处理的消息，请先结束任务。");
            }
            foreach (var archived in new[] { false, true })
            {
                string? cursor = null;
                var seen = new HashSet<string>();
                do
                {
                    var page = await ReadAsync("thread/list", new { limit = 100, cursor, archived,
                        useStateDbOnly = true, modelProviders = Array.Empty<string>() }, token);
                    foreach (var thread in CodexJson.Items(CodexJson.Field(page, "data")))
                    {
                        if (!WorkspaceContains(tree.Path, CodexJson.Text(thread, "cwd"))) continue;
                        var id = CodexJson.Text(thread, "id");
                        lock (gate)
                            if (jobs.Values.Any(job => job.ThreadId == id && (job.Active || job.State is "queued" or "paused" or "steering")))
                                throw new WorkshopException("worktree_busy", "此工作区的会话有执行中或待处理的消息。");
                        var summary = await LatestSummaryAsync(id, token);
                        if (summary.State is "running" or "starting" or "waiting" || ThreadAccess(id).State is "occupied" or "unknown")
                            throw new WorkshopException("worktree_busy", "工作区会话正在执行、被其他客户端占用，或无法确认其占用状态。");
                    }
                    cursor = CodexJson.Text(page, "nextCursor");
                    if (cursor.Length > 0 && !seen.Add(cursor)) throw new WorkshopException("worktree_busy", "无法完整核对会话，请刷新后重试。");
                } while (cursor.Length > 0);
            }
            if ((await WorktreeGit(tree.Path, token, "status", "--porcelain", "--untracked-files=all")).Length > 0)
                throw new WorkshopException("worktree_dirty", "工作区有未提交或未跟踪文件，请先提交或处理修改。");
            // Git also refuses ignored files/submodules. Never force removal,
            // recursively delete folders, prune metadata or delete branches.
            await WorktreeGit(repo.Application.Path, token, "worktree", "remove", "--", tree.Path);
            await RefreshWorktreesCoreAsync(token);
            lock (gate) catalogPages.Clear();
            return new { deleted = true };
        }
        finally { worktreeGate.Release(); }
    }
}
