using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Kage.Platform;

namespace Kage.Core;

public sealed record AgentCapability(string Name, int Version);
public sealed record CapabilityError(string Code, string Message);
public sealed record CapabilityData(int Version, [property: System.Text.Json.Serialization.JsonIgnore(Condition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull)] JsonElement? Result = null,
    [property: System.Text.Json.Serialization.JsonIgnore(Condition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull)] CapabilityError? Error = null);
public sealed record QueryData(Dictionary<string, CapabilityData> Data);

public sealed class AgentActionException(string code, string message) : Exception(message)
{
    public string Code { get; } = code;
}

// Queries are data providers; actions are invoked explicitly and never by query.all.
public interface IAgentDispatcher : IAsyncDisposable
{
    IReadOnlyList<AgentCapability> Capabilities { get; }
    Task<object?> InvokeAsync(string method, int version, JsonElement parameters, CancellationToken token);
    Task RunTelemetryAsync(Func<string, CapabilityData, Task> publish, CancellationToken token);
}

public sealed class AgentDispatcher : IAgentDispatcher
{
    private sealed record Handler(int Version, Func<JsonElement, CancellationToken, Task<object?>> Invoke, bool Aggregate = true);
    private readonly Dictionary<string, Handler> queries;
    private readonly Dictionary<string, Handler> onDemandQueries;
    private readonly Dictionary<string, Handler> actions;
    private readonly CodexUsage codex;
    private readonly SystemMetrics metrics;
    private readonly Lazy<AndroidManager> android;
    internal AndroidManager Android => android.Value;
    internal Func<Uri?> StreamOrigin { get; set; } = () => null;
    internal Func<int> StreamPort { get; set; } = () => 0;
    internal Func<object> LanSnapshot { get; set; } = () => new { enabled = false, addresses = AgentLanEndpoint.Addresses(), port = 0 };
    internal Func<object>? IssueSecretTicket { get; set; }
    internal SecretStore Secrets { get; }
    public static IReadOnlyList<AgentCapability> MainCapabilities { get; } = [
        new(AgentLanEndpoint.Command, 1), new("query.system.metrics", 1), new("query.codex.usage", 1), new("query.network.listeners", 1),
        new(ResourceHistory.Command, 1),
        new(ProcessMetrics.Command, 1), new(AndroidManager.ListCommand, 1),
        new("action.network.http.check", 1), new("action.git.commit", 1), new("action.git.push", 1), new("action.git.pull", 1),
        .. SecretCommands.Capabilities.Where(item => item.Name.StartsWith("action.", StringComparison.Ordinal)),
        .. AndroidManager.ActionCommands.Select(name => new AgentCapability(name, 1)),
        .. UserFiles.ActionCommands.Select(name => new AgentCapability(name, 1)),
        new("query.git.repositories", 1), new("query.git.repository", 1), new("query.git.operation", 1), new("query.git.remote", 1),
        new(SecretCommands.Connection, 1),
        .. SecretCommands.Capabilities.Where(item => item.Name.StartsWith("query.", StringComparison.Ordinal)),
        .. AndroidManager.QueryCommands.Where(name => name != AndroidManager.ListCommand).Select(name => new AgentCapability(name, 1)),
        .. UserFiles.QueryCommands.Select(name => new AgentCapability(name, 1)),
    ];
    public IReadOnlyList<AgentCapability> Capabilities => queries.Concat(actions).Concat(onDemandQueries)
        .Select(entry => new AgentCapability(entry.Key, entry.Value.Version)).ToArray();
    public event Action<Metrics>? MetricsReceived;

    public AgentDispatcher(SystemMetrics metrics, HttpConnectivity? connectivity = null, CodexUsage? codexUsage = null, string? dataDirectory = null, ResourceHistory? resourceHistory = null)
    {
        this.metrics = metrics;
        Secrets = new SecretStore(dataDirectory ?? System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Kage"));
        codex = codexUsage ?? new CodexUsage();
        android = new(() => {
            var manager = new AndroidManager(dataDirectory ?? System.IO.Path.Combine(System.IO.Path.GetTempPath(), "kage-android-dispatcher-" + Guid.NewGuid().ToString("N")), streamOrigin: () => StreamOrigin());
            manager.VideoPort = () => StreamPort(); return manager;
        });
        var processes = new ProcessMetrics();
        queries = new()
        {
            [AgentLanEndpoint.Command] = new(1, (parameters, token) =>
            {
                if (parameters.EnumerateObject().Any()) throw new AgentActionException("invalid_params", "query.network.lan 不接受参数。");
                return Task.FromResult<object?>(LanSnapshot());
            }),
            ["query.system.metrics"] = new(1, async (parameters, token) =>
            {
                if (parameters.EnumerateObject().Any())
                    throw new AgentActionException("invalid_params", "query.system.metrics 不接受参数。");
                try
                {
                    var result = await metrics.SampleAsync(token);
                    MetricsReceived?.Invoke(result);
                    return result;
                }
                catch (Exception e) when (e is not OperationCanceledException)
                { throw new AgentActionException("sample_failed", "系统指标采样失败。"); }
            }),
            ["query.codex.usage"] = new(1, async (parameters, token) =>
            {
                if (parameters.EnumerateObject().Any())
                    throw new AgentActionException("invalid_params", "query.codex.usage 不接受参数。");
                return await codex.ReadAsync(token);
            }, Aggregate: false),
            ["query.network.listeners"] = new(1, async (parameters, token) =>
            {
                if (parameters.EnumerateObject().Any())
                    throw new AgentActionException("invalid_params", "query.network.listeners 不接受参数。");
                return await new NetworkListeners().ReadAsync(token);
            })
        };
        var history = resourceHistory ?? new ResourceHistory(System.IO.Path.Combine(dataDirectory ?? System.IO.Path.GetTempPath(), "resource-history"));
        queries[ResourceHistory.Command] = new(1, history.QueryAsync, Aggregate: false);
        queries[ProcessMetrics.Command] = new(1, (parameters, token) =>
        {
            if (parameters.EnumerateObject().Any())
                throw new AgentActionException("invalid_params", "进程资源查询不接受参数。");
            return processes.SampleAsync(token);
        });
        var probe = connectivity ?? new HttpConnectivity();
        var git = new GitRepositoryMonitor();
        actions = new()
        {
            ["action.network.http.check"] = new(1, async (parameters, token) => await probe.CheckAsync(parameters, token)),
            ["action.git.commit"] = new(1, (parameters, token) => git.StartAsync(parameters, GitOperationKind.Commit, token)),
            ["action.git.push"] = new(1, (parameters, token) => git.StartAsync(parameters, GitOperationKind.Push, token)),
            ["action.git.pull"] = new(1, (parameters, token) => git.StartAsync(parameters, GitOperationKind.Pull, token)),
        };
        onDemandQueries = new()
        {
            ["query.git.repositories"] = new(1, git.ListAsync),
            ["query.git.repository"] = new(1, git.DetailAsync),
            ["query.git.operation"] = new(1, git.OperationAsync),
            ["query.git.remote"] = new(1, (parameters, token) => git.StartAsync(parameters, GitOperationKind.Fetch, token)),
        };
        onDemandQueries[SecretCommands.Connection] = new(1, (parameters, token) =>
        {
            if (parameters.EnumerateObject().Any()) throw new AgentActionException("invalid_params", "密钥通道发现不接受参数。");
            return Task.FromResult<object?>(IssueSecretTicket?.Invoke() ??
                throw new AgentActionException("secret_direct_required", "请在 Kage 启用设备直连。"));
        });
        var secrets = new SecretCommands(Secrets);
        foreach (var capability in SecretCommands.Capabilities)
        {
            var handlers = capability.Name.StartsWith("query.", StringComparison.Ordinal) ? onDemandQueries : actions;
            handlers[capability.Name] = new(capability.Version,
                async (parameters, token) => await secrets.InvokeAsync(capability.Name, capability.Version, parameters, token));
        }
        queries[AndroidManager.ListCommand] = new(1, (p, t) => Android.QueryAsync(AndroidManager.ListCommand, p, t), Aggregate: false);
        foreach (var name in AndroidManager.QueryCommands.Where(name => name != AndroidManager.ListCommand))
            onDemandQueries[name] = new(1, (p, t) => Android.QueryAsync(name, p, t));
        foreach (var name in AndroidManager.ActionCommands)
            actions[name] = new(1, (p, t) => Android.ActionAsync(name, p, t));
        var files = new UserFiles(dataDirectory ?? System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Kage"));
        foreach (var name in UserFiles.QueryCommands)
            onDemandQueries[name] = new(1, (p, t) => files.CallAsync(name, p, t));
        foreach (var name in UserFiles.ActionCommands)
            actions[name] = new(1, (p, t) => files.CallAsync(name, p, t));
    }

    public async ValueTask DisposeAsync()
    {
        if (android.IsValueCreated) await android.Value.DisposeAsync();
        await metrics.DisposeAsync();
    }

    public async Task RunTelemetryAsync(Func<string, CapabilityData, Task> publish, CancellationToken token)
    {
        using var streams = CancellationTokenSource.CreateLinkedTokenSource(token);
        Task[] workers =
        [
            PublishPeriodicallyAsync("query.system.metrics", TimeSpan.FromSeconds(1), publish, streams.Token),
            PublishPeriodicallyAsync("query.network.listeners", TimeSpan.FromSeconds(10), publish, streams.Token),
            PublishPeriodicallyAsync(AgentLanEndpoint.Command, TimeSpan.FromSeconds(10), publish, streams.Token),
            PublishPeriodicallyAsync(ProcessMetrics.Command, TimeSpan.FromSeconds(1), publish, streams.Token),
            PublishPeriodicallyAsync(AndroidManager.ListCommand, TimeSpan.FromSeconds(10), publish, streams.Token),
            codex.WatchAsync(value => publish("query.codex.usage", value is null
                ? new CapabilityData(1, Error: new("query_failed", "Codex 数据采集失败。"))
                : new CapabilityData(1, JsonSerializer.SerializeToElement(value, AgentConnection.Json))), streams.Token)
        ];
        await Task.WhenAny(workers);
        await streams.CancelAsync();
        await Task.WhenAll(workers);
    }

    private async Task PublishPeriodicallyAsync(string method, TimeSpan interval,
        Func<string, CapabilityData, Task> publish, CancellationToken token)
    {
        var query = queries[method];
        using var parameters = JsonDocument.Parse("{}");
        using var timer = new PeriodicTimer(interval);
        do
        {
            token.ThrowIfCancellationRequested();
            CapabilityData item;
            try
            {
                var value = await query.Invoke(parameters.RootElement, token);
                item = new(query.Version, JsonSerializer.SerializeToElement(value, AgentConnection.Json));
            }
            catch (AgentActionException e) { item = new(query.Version, Error: new(e.Code, e.Message)); }
            catch (Exception e) when (e is not OperationCanceledException)
            { item = new(query.Version, Error: new("query_failed", "数据采集失败。")); }
            await publish(method, item);
        } while (await timer.WaitForNextTickAsync(token));
    }

    public async Task<object?> InvokeAsync(string method, int version, JsonElement parameters, CancellationToken token)
    {
        if (parameters.ValueKind != JsonValueKind.Object)
            throw new AgentActionException("invalid_params", "命令参数必须是 JSON 对象。");
        if (method == "query.all" && version == 1)
        {
            if (parameters.EnumerateObject().Any())
                throw new AgentActionException("invalid_params", "query.all 不接受参数。");
            using var budget = CancellationTokenSource.CreateLinkedTokenSource(token);
            budget.CancelAfter(TimeSpan.FromSeconds(8));
            var data = new Dictionary<string, CapabilityData>();
            var stateQueries = queries.Where(entry => entry.Value.Aggregate).ToArray();
            var remaining = 60 * 1024;
            foreach (var (name, query) in stateQueries)
            {
                CapabilityData item;
                try { item = new(query.Version, JsonSerializer.SerializeToElement(await query.Invoke(parameters, budget.Token), AgentConnection.Json)); }
                catch (AgentActionException e) { item = new(query.Version, Error: new(e.Code, e.Message)); }
                catch (OperationCanceledException) when (!token.IsCancellationRequested)
                { item = new(query.Version, Error: new("query_timeout", "数据采集超时。")); }
                catch (Exception e) when (e is not OperationCanceledException)
                { item = new(query.Version, Error: new("query_failed", "数据采集失败。")); }
                var size = JsonSerializer.SerializeToUtf8Bytes(item, AgentConnection.Json).Length + name.Length + 8;
                if (size > remaining - 256 * (stateQueries.Length - data.Count))
                {
                    item = new(query.Version, Error: new("result_too_large", "数据超出消息大小限制。"));
                    size = JsonSerializer.SerializeToUtf8Bytes(item, AgentConnection.Json).Length + name.Length + 8;
                }
                remaining -= size;
                data.Add(name, item);
            }
            return new QueryData(data);
        }
        if (!queries.TryGetValue(method, out var action) && !onDemandQueries.TryGetValue(method, out action)
            && !actions.TryGetValue(method, out action))
            throw new AgentActionException("unsupported_method", "设备不支持此命令或版本。");
        if (action.Version != version)
            throw new AgentActionException("unsupported_method", "设备不支持此命令或版本。");
        return method.StartsWith("query.", StringComparison.Ordinal)
            ? await AgentRequestSlots.ReadAsync(budget => action.Invoke(parameters, budget), token)
            : await action.Invoke(parameters, token);
    }
}
