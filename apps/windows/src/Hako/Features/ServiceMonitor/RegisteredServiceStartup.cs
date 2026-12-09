using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Hako.Core;

namespace Hako.Platform;

public sealed record ServiceStartupStatus(string State, string Message, string RequestedAt);
public sealed record ServiceStartReply(string Name, string RequestId, string State, string Message);

public sealed partial class RegisteredServices
{
    public const string StartCommand = "admin.services.start";
    public const string StopCommand = "admin.services.stop";
    private readonly string startupDirectory;
    private sealed record Execution(string Name, string RequestId, bool Stopping, string RequestedAt,
        Process? Process = null, string? State = null);
    private readonly object executionGate = new();
    private readonly Dictionary<string, Execution> requests = new(StringComparer.Ordinal);
    private readonly Dictionary<(string Name, bool Stopping), Execution> latest = new();
    private string ScopeDirectory => Path.Combine(startupDirectory,
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(Path.GetFullPath(registryPath).ToUpperInvariant()))));

    public Task<ServiceStartReply> StartAsync(JsonElement parameters, CancellationToken token) => ExecuteServiceAsync(parameters, token, stopping: false);
    public Task<ServiceStartReply> StopAsync(JsonElement parameters, CancellationToken token) => ExecuteServiceAsync(parameters, token, stopping: true);

    private async Task<ServiceStartReply> ExecuteServiceAsync(JsonElement parameters, CancellationToken token, bool stopping)
    {
        var action = stopping ? "关闭" : "启动";
        if (parameters.ValueKind != JsonValueKind.Object || parameters.EnumerateObject().Count() != 2
            || !parameters.TryGetProperty("name", out var nameValue) || nameValue.ValueKind != JsonValueKind.String
            || nameValue.GetString() is not { Length: > 0 and <= 200 } name
            || !parameters.TryGetProperty("requestId", out var idValue) || idValue.ValueKind != JsonValueKind.String
            || !Guid.TryParseExact(idValue.GetString(), "D", out var id))
            throw new AgentActionException("invalid_params", $"{action}服务需要已登记的 name 和唯一 requestId。");
        var requestId = id.ToString("D");
        using var registryLock = await LockRegistryAsync(token);
        var service = (await ReadRegistryAsync(token)).SingleOrDefault(service => service.Name == name)
            ?? throw new AgentActionException("service_not_registered", "该服务已不在登记表中，请刷新列表。");
        lock (executionGate)
        {
            if (requests.TryGetValue(requestId, out var previous))
            {
                if (previous.Name != name || previous.Stopping != stopping)
                    throw new AgentActionException("request_conflict", "该 requestId 已用于其他服务操作。");
                var status = ExecutionStatus(previous);
                return new(name, requestId, status.State, status.Message);
            }
        }
        var listeners = readListeners is not null ? await readListeners(token)
            : await new NetworkListeners().ReadAsync(token, new HashSet<int> { service.Port });
        if (listeners.Warnings.Any(warning => warning.StartsWith("TCP ", StringComparison.Ordinal)))
            throw new AgentActionException("listener_unavailable", $"无法完整确认端口状态，暂不{action}服务。");
        var existing = ReadStartup(name, stopping);
        if (existing?.State is "starting" or "stopping" or "unknown") return new(name, requestId, existing.State, existing.Message);
        if (!stopping && ReadStartup(name, stopping: true) is { State: "stopping" or "unknown" } pendingStop)
            return new(name, requestId, pendingStop.State, pendingStop.Message);
        var listening = listeners.Ports.Any(port => port.Protocol == "TCP" && port.Port == service.Port);
        if (!stopping && listening)
            return new(name, requestId, "already_listening", "登记端口已在监听，未重复启动。请刷新查看当前进程。");
        if (stopping && !listening)
        {
            Remember(new(name, requestId, stopping, DateTimeOffset.UtcNow.ToString("O"), State: "already_stopped"));
            return new(name, requestId, "already_stopped", "登记端口未监听，未重复执行关闭命令。");
        }
        var command = stopping ? service.StopCommand : service.StartCommand;
        if (command is null)
            throw new AgentActionException(stopping ? "stop_command_missing" : "start_command_missing", $"该服务尚未登记 {(stopping ? "stopCommand" : "startCommand")}，请在设备的 server.json 中填写{action}命令。");
        var directory = service.WorkingDirectory ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        if (!Directory.Exists(directory)) throw new AgentActionException("working_directory_missing", "登记的 workingDirectory 不存在，请在设备上修正后重试。");
        token.ThrowIfCancellationRequested();
        var requestedAt = DateTimeOffset.UtcNow.ToString("O");
        try
        {
            Directory.CreateDirectory(ScopeDirectory);
            var process = RegisteredServiceProcess.Start(command, directory, Path.Combine(ScopeDirectory, requestId + ".log"));
            Remember(new(name, requestId, stopping, requestedAt, process));
            return new(name, requestId, stopping ? "stopping" : "starting", stopping
                ? "已提交关闭命令，等待登记端口停止监听。请刷新查看实际状态。"
                : "已启动登记程序，等待登记端口监听。请刷新查看实际状态。");
        }
        catch (Exception error) when (error is Win32Exception or IOException or UnauthorizedAccessException or ArgumentException)
        {
            Remember(new(name, requestId, stopping, requestedAt, State: "failed"));
            throw new AgentActionException(stopping ? "stop_failed" : "start_failed", $"无法执行登记的{action}程序，请检查可执行文件、参数和工作目录。");
        }
    }

    private async Task<FileStream> LockRegistryAsync(CancellationToken token)
    {
        var watch = Stopwatch.StartNew();
        while (true)
        {
            token.ThrowIfCancellationRequested();
            try { return new FileStream(registryPath + ".lock", FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
            catch (DirectoryNotFoundException) { throw new AgentActionException("registry_missing", "设备尚未创建服务登记表。"); }
            catch (UnauthorizedAccessException) { throw new AgentActionException("registry_unavailable", "无法锁定服务登记表，请检查设备上的文件权限。"); }
            catch (IOException)
            {
                if (watch.Elapsed > TimeSpan.FromSeconds(2)) throw new AgentActionException("registry_busy", "登记表正在更新或服务正在启动，请稍后刷新。");
                await Task.Delay(100, token);
            }
        }
    }

    private void Remember(Execution execution)
    {
        lock (executionGate)
        {
            requests[execution.RequestId] = execution;
            latest[(execution.Name, execution.Stopping)] = execution;
            // Live process handles and latest results stay in memory. Older
            // completed requests form a bounded replay cache, never state files.
            if (requests.Count > 2048)
            {
                foreach (var entry in requests.ToArray())
                {
                    if (ReferenceEquals(latest[(entry.Value.Name, entry.Value.Stopping)], entry.Value)
                        || ExecutionStatus(entry.Value).State is "starting" or "stopping" or "unknown") continue;
                    entry.Value.Process?.Dispose(); requests.Remove(entry.Key);
                    if (requests.Count <= 1024) break;
                }
            }
        }
    }

    private ServiceStartupStatus? ReadStartup(string name, bool stopping = false)
    {
        lock (executionGate)
        {
            if (!latest.TryGetValue((name, stopping), out var execution)) return null;
            var status = ExecutionStatus(execution);
            if (!stopping && status.State == "failed" && execution.Process is { HasExited: true }
                && latest.TryGetValue((name, true), out var shutdown)
                && string.CompareOrdinal(shutdown.RequestedAt, execution.RequestedAt) > 0
                && ExecutionStatus(shutdown).State is "stopping" or "exited")
                return new("exited", "服务进程已在关闭请求后结束，请以端口检查结果为准。", execution.RequestedAt);
            return status;
        }
    }

    private static ServiceStartupStatus ExecutionStatus(Execution execution)
    {
        var action = execution.Stopping ? "关闭" : "启动";
        if (execution.State == "already_stopped") return new("already_stopped", "登记端口未监听，未重复执行关闭命令。", execution.RequestedAt);
        if (execution.State == "failed") return new("failed", $"创建{action}进程失败。", execution.RequestedAt);
        try
        {
            if (execution.Process is { } process)
            {
                if (!process.HasExited) return new(execution.Stopping ? "stopping" : "starting", $"{action}程序仍在运行，请以端口和 HTTP 检查结果为准。", execution.RequestedAt);
                var code = process.ExitCode;
                return new(code == 0 ? "exited" : "failed", code == 0 ? $"{action}程序已结束，请以端口和 HTTP 检查结果为准。"
                    : $"{action}程序失败（退出码 {code}），请在设备上检查日志。", execution.RequestedAt);
            }
        }
        catch (Exception error) when (error is InvalidOperationException or Win32Exception) { }
        return new("unknown", $"无法确认{action}进程状态，请刷新端口检查。", execution.RequestedAt);
    }

    private void DisposeExecutions()
    {
        lock (executionGate)
        {
            foreach (var execution in requests.Values) execution.Process?.Dispose();
            requests.Clear(); latest.Clear();
        }
    }
}
