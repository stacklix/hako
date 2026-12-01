using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;

namespace Hako.Core;

internal sealed record AgentInstallation(string Id, AgentUpdateCandidate Candidate, string State, string Message,
    DateTimeOffset CreatedAt, DateTimeOffset UpdatedAt, int? ProcessId = null, string? Backup = null, string? Error = null)
{
    public bool Finished => State is "complete" or "failed" or "rolled_back" or "recovered";
}

// Local candidates and GitHub candidates enter the same guardian transaction engine.
// A receipt is written only after the guardian owns a verified, immutable copy.
internal static class AgentInstallQueue
{
    internal static string DirectoryFor(string profile) => AgentGuardianControl.FileFor(profile, "installations");
    internal static string PathFor(string profile, string id)
    {
        if (!Guid.TryParseExact(id, "N", out _)) throw new InvalidDataException("Invalid installation identifier.");
        return Path.Combine(DirectoryFor(profile), id + ".json");
    }
    internal static AgentInstallation? Read(string profile, string id) =>
        AgentGuardianControl.Read<AgentInstallation>(PathFor(profile, id));
    internal static AgentInstallation? Next(string profile) => Directory.Exists(DirectoryFor(profile))
        ? Directory.EnumerateFiles(DirectoryFor(profile), "*.json")
            .Select(AgentGuardianControl.Read<AgentInstallation>).OfType<AgentInstallation>()
            .Where(job => !job.Finished).OrderBy(job => job.CreatedAt).FirstOrDefault() : null;

    internal static async Task<AgentInstallation> SubmitAsync(AgentGuardianOptions options, string id,
        string source, string sha256, CancellationToken token)
    {
        options.Validate();
        var statePath = PathFor(options.ProfileDirectory, id);
        if (sha256.Length != 64 || !sha256.All(Uri.IsHexDigit)) throw new InvalidDataException("Invalid candidate hash.");
        sha256 = sha256.ToLowerInvariant();
        Directory.CreateDirectory(AgentGuardianControl.DirectoryFor(options.ProfileDirectory));
        using var ownership = await AgentGuardianRefresh.LockAsync(
            AgentGuardianControl.FileFor(options.ProfileDirectory, "submission.lock"), token);
        if (Read(options.ProfileDirectory, id) is { } existing)
        {
            if (existing.Candidate.Sha256 != sha256) throw new InvalidDataException("Installation identifier belongs to another candidate.");
            return existing;
        }
        source = Path.GetFullPath(source);
        var version = ReleaseVersion(FileVersionInfo.GetVersionInfo(source).ProductVersion)
            ?? throw new InvalidDataException("Candidate must declare a three-part release version.");
        var directory = Path.Combine(Path.GetDirectoryName(options.TargetPath)!, "updates", "local-" + id);
        Directory.CreateDirectory(directory);
        var candidatePath = Path.Combine(directory, "Kage-new.exe");
        var temporary = candidatePath + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            await using (var input = new FileStream(source, FileMode.Open, FileAccess.Read, FileShare.Read, 65536, true))
            await using (var output = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None, 65536, true))
            {
                if (input.Length is < 1024 or > 1024L * 1024 * 1024) throw new InvalidDataException("Invalid candidate size.");
                await input.CopyToAsync(output, token);
                await output.FlushAsync(token);
            }
            if (AgentGuardian.Hash(temporary) != sha256 || ReleaseVersion(FileVersionInfo.GetVersionInfo(temporary).ProductVersion) != version)
                throw new InvalidDataException("Candidate changed before acceptance.");
            File.Move(temporary, candidatePath, true);
            var now = DateTimeOffset.UtcNow;
            var job = new AgentInstallation(id, new(candidatePath, sha256, 0, version, InstallationId: id),
                "queued", "守护进程已接收新版，等待检查。", now, now);
            AgentGuardianControl.Write(statePath, job);
            return job;
        }
        finally { if (File.Exists(temporary)) File.Delete(temporary); }
    }
    internal static async Task<AgentInstallation> RetryAsync(string profile, string id, CancellationToken token)
    {
        using var ownership = await AgentGuardianRefresh.LockAsync(AgentGuardianControl.FileFor(profile, "submission.lock"), token);
        var previous = Read(profile, id) ?? throw new InvalidDataException("升级任务不存在。");
        if (!previous.Finished || previous.State == "complete") return previous;
        if (AgentGuardian.Hash(previous.Candidate.Path) != previous.Candidate.Sha256) throw new InvalidDataException("保留的候选文件校验失败，请重新运行新版。");
        var next = previous with { State = "queued", Message = "已请求重试，等待守护进程检查。", Error = null, UpdatedAt = DateTimeOffset.UtcNow };
        AgentGuardianControl.Write(PathFor(profile, id), next);
        return next;
    }
    internal static void Report(string profile, AgentUpdateCandidate candidate, string state, string message,
        int? processId = null, string? backup = null, string? error = null)
    {
        if (candidate.InstallationId is not { } id) return;
        var previous = Read(profile, id) ?? throw new InvalidDataException("Installation receipt missing.");
        AgentGuardianControl.Write(PathFor(profile, id), previous with {
            State = state, Message = message, UpdatedAt = DateTimeOffset.UtcNow,
            ProcessId = processId ?? previous.ProcessId, Backup = backup ?? previous.Backup, Error = error });
    }
    internal static string? ReleaseVersion(string? text) =>
        Version.TryParse(text?.Split('+')[0], out var version) && version.Build >= 0 && version.Revision < 0 ? version.ToString() : null;
}
