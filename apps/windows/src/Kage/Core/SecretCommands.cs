using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Kage.Core;

internal sealed class SecretCommands(SecretStore store)
{
    internal const string Connection = "query.secrets.connection";
    internal const string List = "query.secrets.list";
    internal const string Get = "query.secrets.get";
    internal const string Add = "action.secrets.add";
    internal const string Update = "action.secrets.update";
    internal const string Delete = "action.secrets.delete";
    internal static IReadOnlyList<AgentCapability> Capabilities { get; } =
        [new(List, 1), new(Get, 1), new(Add, 1), new(Update, 1), new(Delete, 1)];

    internal static bool IsSecret(string method) => method != Connection &&
        (method.StartsWith("query.secrets.", StringComparison.Ordinal) || method.StartsWith("action.secrets.", StringComparison.Ordinal));

    internal async Task<object> InvokeAsync(string method, int version, JsonElement parameters, CancellationToken token)
    {
        if (version != 1)
            throw new AgentActionException("unsupported_method", "设备不支持此密钥命令版本。");
        CheckParameters(parameters, method switch
        {
            List => [],
            Get or Delete => ["key"],
            Add => ["key", "description", "value"],
            Update => ["key", "newKey", "description", "value"],
            _ => throw new AgentActionException("unsupported_method", "设备不支持此密钥命令。")
        });
        switch (method)
        {
            case List: return await store.ListAsync(token);
            case Get: return await store.GetAsync(Text(parameters, "key"), token);
            case Add: return await store.AddAsync(Text(parameters, "key"), Text(parameters, "description"), Text(parameters, "value"), token);
            case Update:
                var key = Text(parameters, "key");
                return await store.UpdateAsync(key, parameters.TryGetProperty("newKey", out _) ? Text(parameters, "newKey") : key,
                    Text(parameters, "description"),
                    parameters.TryGetProperty("value", out _) ? Text(parameters, "value") : null, token);
            case Delete: return new { deleted = await store.DeleteAsync(Text(parameters, "key"), token) };
            default: throw new AgentActionException("unsupported_method", "设备不支持此密钥命令。");
        }
    }

    private static void CheckParameters(JsonElement parameters, string[] allowed)
    {
        if (parameters.ValueKind != JsonValueKind.Object) throw Invalid();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        if (parameters.EnumerateObject().Any(item => !allowed.Contains(item.Name) || !seen.Add(item.Name)))
            throw Invalid();
    }

    private static string Text(JsonElement parameters, string key) =>
        parameters.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String
            ? value.GetString()! : throw Invalid();

    private static AgentActionException Invalid() => new("invalid_params", "密钥命令参数无效。");
}
