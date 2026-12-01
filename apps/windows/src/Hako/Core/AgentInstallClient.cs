using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Hako.Platform;

namespace Hako.Core;

internal sealed record AgentInstallSession(string Id, string Source, string Sha256, AgentGuardianOptions Options,
    bool ShowWindow, string TaskName);
internal sealed record AgentInstallSessionState(string Id, string State, string Message, int? CandidateProcessId = null,
    int? InstalledProcessId = null, string? Error = null)
{
    public bool Finished => State is "complete" or "failed";
}

internal static class AgentInstallClient
{
    internal static string Sessions(string profile) => AgentGuardianControl.FileFor(profile, "install-sessions");
    internal static string StatePath(AgentInstallSession session) => Path.Combine(Sessions(session.Options.ProfileDirectory), session.Id + ".status.json");
    internal static string RequestPath(AgentInstallSession session) => Path.Combine(Sessions(session.Options.ProfileDirectory), session.Id + ".request.json");
    internal static AgentGuardianOptions OptionsFor(string source, string profile, string? installDirectory = null)
    {
        var saved = AgentGuardianControl.Read<AgentGuardianOptions>(AgentGuardianControl.FileFor(profile, "config.json"));
        if (saved is not null)
        {
            saved.Validate();
            if (!Same(saved.ProfileDirectory, profile) || installDirectory is not null && !Same(Path.GetDirectoryName(saved.TargetPath)!, installDirectory))
                throw new InvalidDataException("安装目录或配置与现有守护进程不一致。");
            return saved;
        }
        // Custom profiles remain portable unless an installation directory is explicit.
        var target = installDirectory is not null ? Path.Combine(installDirectory, "Kage.exe")
            : Same(profile, AgentSettingsStore.DefaultDirectory)
                ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Kage", "Kage.exe") : source;
        return new(Path.GetFullPath(target), Path.GetFullPath(profile), "stacklix/hako");
    }
    internal static bool NeedsInstallation(string source, string profile)
    {
        if (File.Exists(Path.Combine(Path.GetDirectoryName(source)!, "Kage.dll"))) return false;
        return !Same(source, OptionsFor(source, profile).TargetPath);
    }
    internal static bool Same(string first, string second) => string.Equals(Path.GetFullPath(first), Path.GetFullPath(second), StringComparison.OrdinalIgnoreCase);
    internal static AgentInstallSession Begin(string source, string profile, bool showWindow, string? directory = null)
    {
        source = Path.GetFullPath(source);
        if (File.Exists(Path.Combine(Path.GetDirectoryName(source)!, "Kage.dll")))
            throw new InvalidDataException("请使用包含运行时的单文件 Kage.exe 安装；开发构建保持便携运行。");
        var options = OptionsFor(source, profile, directory);
        var id = Guid.NewGuid().ToString("N");
        var session = new AgentInstallSession(id, source, AgentGuardian.Hash(source), options, showWindow, "KageInstall-" + id);
        Directory.CreateDirectory(Sessions(profile));
        AgentGuardianControl.Write(RequestPath(session), session);
        AgentGuardianControl.Write(StatePath(session), new AgentInstallSessionState(id, "submitted", "正在启动独立升级程序。"));
        try { ScheduledAgentProcess.Start(session.TaskName, source, ["--install-session", "--request", RequestPath(session)]); }
        catch (Exception error)
        {
            AgentGuardianControl.Write(StatePath(session), new AgentInstallSessionState(id, "failed", "独立升级程序未能启动。", Error: error.Message));
            throw;
        }
        return session;
    }
    internal static AgentInstallSession Load(string requestPath)
    {
        var session = AgentGuardianControl.Read<AgentInstallSession>(requestPath) ?? throw new InvalidDataException("升级请求不存在。");
        session.Options.Validate();
        if (!Guid.TryParseExact(session.Id, "N", out _) || session.TaskName != "KageInstall-" + session.Id
            || !Same(requestPath, RequestPath(session)) || !Same(session.Source, Environment.ProcessPath!)
            || AgentGuardian.Hash(session.Source) != session.Sha256)
            throw new InvalidDataException("升级请求与当前候选程序不一致。");
        return session;
    }
    internal static async Task<AgentInstallSessionState> WaitAsync(AgentInstallSession session, CancellationToken token)
    {
        var deadline = DateTimeOffset.UtcNow.AddSeconds(25);
        while (true)
        {
            var state = AgentGuardianControl.Read<AgentInstallSessionState>(StatePath(session))
                ?? throw new InvalidDataException("升级状态记录丢失。");
            if (state.Finished) return state;
            if (state.State == "submitted" && DateTimeOffset.UtcNow > deadline)
                throw new IOException("独立升级程序尚未确认启动。请检查任务和状态记录，不要重复提交。");
            await Task.Delay(250, token);
        }
    }
    internal static async Task RunAsync(AgentInstallSession session, Action<AgentInstallSessionState> changed, CancellationToken token)
    {
        void Publish(string state, string message, int? installed = null, string? error = null)
        {
            var value = new AgentInstallSessionState(session.Id, state, message, Environment.ProcessId, installed, error);
            AgentGuardianControl.Write(StatePath(session), value); changed(value);
        }
        try
        {
            Publish("checking_guardian", "正在连接守护进程…");
            await EnsureGuardianAsync(session, message => Publish("waiting_server", message), token);
            AgentInstallation? job = AgentInstallQueue.Read(session.Options.ProfileDirectory, session.Id);
            if (job is null)
            {
                Publish("submitting", "正在把候选程序交给守护进程…");
                try
                {
                    var receipt = await LocalRpc.CallAsync(LocalRpc.GuardianPipe(session.Options.ProfileDirectory),
                        LocalRpc.Request("installation", "submit", new { id = session.Id, path = session.Source, sha256 = session.Sha256 }), token);
                    job = receipt.Deserialize<AgentInstallation>(AgentConnection.Json);
                }
                catch (AgentActionException error) when (error.Code is "process_disconnected" or "process_unavailable")
                {
                    // The request ID is stable; consult the durable receipt after an uncertain acknowledgement.
                    job = AgentInstallQueue.Read(session.Options.ProfileDirectory, session.Id);
                    if (job is null) throw new IOException("尚未确认守护进程是否接收升级。原版本保持运行，请重试查询。", error);
                }
            }
            if (job is null || job.Candidate.Sha256 != session.Sha256) throw new InvalidDataException("升级回执不属于当前候选程序。");
            while (true)
            {
                token.ThrowIfCancellationRequested();
                job = AgentInstallQueue.Read(session.Options.ProfileDirectory, session.Id) ?? throw new IOException("升级回执暂不可用。");
                if (job.Finished && job.State != "complete") throw new IOException(job.Message + (job.Error is null ? "" : "\n" + job.Error));
                Publish(job.State, job.Message);
                if (job.State == "complete") break;
                await Task.Delay(500, token);
            }
            Publish("verifying", "守护进程已完成更新，正在确认正式程序…");
            using var process = Process.GetProcessById(job.ProcessId ?? throw new IOException("守护进程未返回正式程序 PID。"));
            if (process.HasExited || !Same(process.MainModule?.FileName ?? "", session.Options.TargetPath)
                || AgentGuardian.Hash(session.Options.TargetPath) != session.Sha256) throw new IOException("正式程序与升级产物不一致。");
            var profile = new AgentProfile(session.Options.ProfileDirectory);
            var status = await AgentPipeClient.TrySendAsync(profile, new("status", new()));
            if (status?.ExitCode != 0 || status.Data?.GetProperty("running").GetBoolean() != true
                || status.Data?.GetProperty("processId").GetInt32() != process.Id) throw new IOException("正式程序接口尚未确认就绪。");
            if (session.ShowWindow) _ = await AgentPipeClient.TrySendAsync(profile, new("show", new()));
            Publish("complete", "Kage 已更新并启动。", process.Id);
        }
        catch (Exception error) when (error is not OperationCanceledException)
        { Publish("failed", "升级未完成，原有配置与升级记录已保留。", error: error.Message); }
    }
    private static async Task EnsureGuardianAsync(AgentInstallSession session, Action<string> waiting, CancellationToken token)
    {
        var options = session.Options;
        var executable = AgentGuardianControl.ExecutableFor(options);
        if (AgentGuardianControl.Running(options.ProfileDirectory, executable) is not null) return;
        // Before replacing even a stopped guardian, obtain the candidate's own compatibility result.
        while (true)
        {
            var result = await CheckAsync(session.Source, options.ProfileDirectory, token);
            if (result.ExitCode == 0) break;
            waiting(result.ErrorMessage ?? result.Text);
            await Task.Delay(TimeSpan.FromSeconds(30), token);
        }
        Directory.CreateDirectory(AgentGuardianControl.DirectoryFor(options.ProfileDirectory));
        using var installation = await AgentGuardianRefresh.LockAsync(AgentGuardianControl.FileFor(options.ProfileDirectory, "install.lock"), token);
        if (AgentGuardianControl.Running(options.ProfileDirectory, executable) is not null) return;
        // A busy lock with missing metadata is unknown, never evidence that no guardian exists.
        using (var owner = new FileStream(AgentGuardianControl.FileFor(options.ProfileDirectory, "owner.lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None)) { }
        Directory.CreateDirectory(Path.GetDirectoryName(executable)!);
        var temporary = executable + "." + session.Id + ".tmp";
        try
        {
            File.Copy(session.Source, temporary, true);
            if (AgentGuardian.Hash(temporary) != session.Sha256) throw new IOException("守护进程副本校验失败。");
            File.Move(temporary, executable, true);
        }
        finally { if (File.Exists(temporary)) File.Delete(temporary); }
        var configuration = AgentGuardianControl.FileFor(options.ProfileDirectory, "config.json");
        AgentGuardianControl.Write(configuration, options);
        File.Delete(AgentGuardianControl.FileFor(options.ProfileDirectory, "stop"));
        using var guardian = DetachedAgentProcess.Start(executable, ["--guardian", "--config", configuration], breakAway: true);
        var deadline = DateTimeOffset.UtcNow.AddSeconds(15);
        while (AgentGuardianControl.Running(options.ProfileDirectory, executable) != guardian.Id)
        {
            if (guardian.HasExited || DateTimeOffset.UtcNow > deadline) throw new IOException("守护进程未能就绪，未替换主程序。");
            await Task.Delay(100, token);
        }
    }
    private static async Task<CommandReply> CheckAsync(string candidate, string profile, CancellationToken token)
    {
        var start = new ProcessStartInfo(candidate) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
        foreach (var argument in new[] { "--check-server-version", "--data-dir", profile, "--json" }) start.ArgumentList.Add(argument);
        using var process = Process.Start(start) ?? throw new IOException("无法运行候选程序检查。");
        var output = process.StandardOutput.ReadToEndAsync(token); var errors = process.StandardError.ReadToEndAsync(token);
        try { await process.WaitForExitAsync(token).WaitAsync(TimeSpan.FromSeconds(20), token); }
        catch { if (!process.HasExited) process.Kill(); throw; }
        using var result = JsonDocument.Parse(await output); await errors;
        var root = result.RootElement;
        return root.GetProperty("ok").GetBoolean() && process.ExitCode == 0 ? CommandReply.Success(new { compatible = true })
            : CommandReply.Failure(3, "server_check_failed", root.GetProperty("error").GetProperty("message").GetString() ?? "无法确认服务端版本。");
    }
}
