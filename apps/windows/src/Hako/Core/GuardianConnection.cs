using System;
using System.IO;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Hako.Core;

// The main process exposes connection state to its UI but owns no server socket.
public sealed class GuardianConnection : IAsyncDisposable
{
    private readonly string profile;
    private readonly Func<string, CancellationToken, Task<int>> ensureRunning;
    private readonly CancellationTokenSource stopping = new();
    private readonly object gate = new();
    private readonly SemaphoreSlim changes = new(1, 1);
    private Task? watching;
    private Task? connecting;
    private CancellationTokenSource? attempt;
    public AgentConnection.ConnectionState Status { get; private set; } = new("disconnected", "未连接");
    public string? CompatibilityWarning { get; private set; }
    internal string WorkshopState { get; private set; } = "disconnected";
    internal string? ComputerId { get; private set; }
    public event Action<string>? StatusChanged;
    internal GuardianConnection(string profile, Func<string, CancellationToken, Task<int>>? ensureRunning = null)
    { this.profile = profile; this.ensureRunning = ensureRunning ?? AgentGuardianControl.EnsureRunningAsync; }
    private async Task EnsureAsync(CancellationToken token)
    {
        await ensureRunning(profile, token);
        token.ThrowIfCancellationRequested();
        lock (gate) watching ??= Task.Run(WatchAsync);
    }
    public async Task StartAsync(AgentSettings settings)
    {
        settings.Validate();
        await changes.WaitAsync(stopping.Token);
        try
        {
            // A CLI connect immediately after background startup joins the same
            // initialization. The guardian reads the latest settings from disk.
            // Cancelling and awaiting that initialization can stall the CLI reply.
            if (connecting is { IsCompleted: false }) return;
            await CancelConnectAsync();
            attempt = CancellationTokenSource.CreateLinkedTokenSource(stopping.Token);
            var token = attempt.Token;
            Status = new("connecting", "正在连接守护进程…"); StatusChanged?.Invoke(Status.Message);
            lock (gate) watching ??= Task.Run(WatchAsync);
            // Publish the main CLI before waiting for guardian replacement. The old
            // guardian may be completing this main-process update transaction.
            connecting = Task.Run(async () =>
            {
                try
                {
                    await EnsureAsync(token);
                    token.ThrowIfCancellationRequested();
                    var reply = await LocalRpc.CallAsync(LocalRpc.GuardianPipe(profile), LocalRpc.Request("connect"), token);
                    if (!token.IsCancellationRequested) Update(reply);
                }
                catch (OperationCanceledException) when (token.IsCancellationRequested) { }
                catch (Exception) when (!token.IsCancellationRequested)
                { Status = new("guardian_unavailable", "守护进程暂不可用，请检查守护状态。"); StatusChanged?.Invoke(Status.Message); }
                catch (Exception) when (token.IsCancellationRequested) { }
            });
        }
        finally { changes.Release(); }
    }
    private async Task CancelConnectAsync()
    {
        var cancelled = attempt;
        var work = connecting;
        attempt = null; connecting = null;
        if (cancelled is null) return;
        await cancelled.CancelAsync();
        // Image hashing/copying can still be inside synchronous filesystem IO.
        // Disconnect must not wait for that cancelled initialization. Keep its
        // token alive until completion and observe the task without replaying it.
        _ = ReleaseCancelledAsync(work, cancelled);
    }
    private static async Task ReleaseCancelledAsync(Task? work, CancellationTokenSource cancelled)
    {
        try { if (work is not null) await work.ConfigureAwait(false); }
        catch (Exception error) when (error is not OutOfMemoryException) { }
        finally { cancelled.Dispose(); }
    }
    public async Task StopAsync(CancellationToken token = default)
    {
        using var call = CancellationTokenSource.CreateLinkedTokenSource(stopping.Token, token);
        await changes.WaitAsync(call.Token);
        try
        {
            await CancelConnectAsync();
            Directory.CreateDirectory(AgentGuardianControl.DirectoryFor(profile));
            File.WriteAllText(AgentGuardianControl.FileFor(profile, "connection-paused"), "paused");
            try { Update(await LocalRpc.CallAsync(LocalRpc.GuardianPipe(profile), LocalRpc.Request("disconnect"), call.Token)); }
            catch (AgentActionException error) when (error.Code == "process_unavailable")
            {
                Status = new("disconnected", "未连接"); CompatibilityWarning = null; WorkshopState = "disconnected";
                StatusChanged?.Invoke(Status.Message);
            }
        }
        finally { changes.Release(); }
    }
    internal async Task<T> AdminAsync<T>(string method, object parameters, CancellationToken token)
    {
        using var call = CancellationTokenSource.CreateLinkedTokenSource(stopping.Token, token);
        await EnsureAsync(call.Token);
        var value = await LocalRpc.CallAsync(LocalRpc.GuardianPipe(profile), LocalRpc.Request("admin", method, parameters), call.Token);
        return value.Deserialize<T>(AgentConnection.Json) ?? throw new InvalidOperationException("守护进程返回的数据无效。");
    }
    private void Update(JsonElement result)
    {
        var value = result.Deserialize<GuardianSnapshot>(AgentConnection.Json)!;
        var next = value.Error is null ? value.Connection : new AgentConnection.ConnectionState("configuration_error", value.Error);
        var changed = Status != next || CompatibilityWarning != value.CompatibilityWarning;
        Status = next; CompatibilityWarning = value.CompatibilityWarning;
        WorkshopState = value.WorkshopState; ComputerId = value.ComputerId;
        if (changed) StatusChanged?.Invoke(Status.Message);
    }
    private async Task WatchAsync()
    {
        while (!stopping.IsCancellationRequested)
        {
            try { Update(await LocalRpc.CallAsync(LocalRpc.GuardianPipe(profile), LocalRpc.Request("status"), stopping.Token)); }
            catch (OperationCanceledException) when (stopping.IsCancellationRequested) { break; }
            catch (Exception)
            {
                Status = connecting is { IsCompleted: false } ? new("connecting", "守护进程正在启动或更新，等待就绪。")
                    : new("guardian_unavailable", "守护进程暂不可用，等待恢复。");
                StatusChanged?.Invoke(Status.Message);
            }
            try { await Task.Delay(500, stopping.Token); } catch (OperationCanceledException) { break; }
        }
    }
    public async ValueTask DisposeAsync()
    {
        await stopping.CancelAsync();
        await changes.WaitAsync();
        try { await CancelConnectAsync(); }
        finally { changes.Release(); }
        if (watching is not null) await watching;
        changes.Dispose();
        stopping.Dispose();
    }
}
