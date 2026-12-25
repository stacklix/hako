using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Pipes;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Kage.Core;

namespace Kage.Platform;

// The Codex worker launches this stdio endpoint. It cannot choose a target or
// initiate a delivery. Only a matching native item/started opens a one-shot pipe.
internal static class SidechatMcp
{
    internal const string Name = "kage_sidechat";
    internal const string Tool = "send_to_main";
    internal const string InstanceVariable = "KAGE_SIDECHAT_INSTANCE";
    internal const string Command = "--sidechat-mcp";
    internal sealed record Receipt(bool Success, string Text);

    internal static bool IsSendItem(JsonElement item) =>
        CodexJson.Text(item, "type") == "mcpToolCall" && CodexJson.Text(item, "server") == Name && CodexJson.Text(item, "tool") == Tool;

    internal static void Configure(Dictionary<string, object> options, string instance)
    {
        var command = Environment.ProcessPath ?? throw new IOException("无法定位侧聊工具。");
        var args = new List<string>();
        if (Path.GetFileNameWithoutExtension(command).Equals("dotnet", StringComparison.OrdinalIgnoreCase))
            args.Add(typeof(SidechatMcp).Assembly.Location);
        args.Add(Command);
        options["config"] = new Dictionary<string, object>
        {
            ["mcp_servers." + Name] = new
            {
                command, args, env = new Dictionary<string, string> { [InstanceVariable] = instance },
                enabled_tools = new[] { Tool }, tool_timeout_sec = 120,
                tools = new { send_to_main = new { approval_mode = "approve" } }
            }
        };
    }

    private static string PipeName(string instance, string threadId, string callId) =>
        "Kage.Sidechat." + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(instance + "\n" + threadId + "\n" + callId)));

    internal static async Task ServeCallAsync(string instance, string threadId, string callId, JsonElement arguments,
        Func<Task<Receipt>> deliver, CancellationToken token)
    {
        await using var pipe = new NamedPipeServerStream(PipeName(instance, threadId, callId), PipeDirection.InOut, 1,
            PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly | PipeOptions.FirstPipeInstance);
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
        timeout.CancelAfter(TimeSpan.FromSeconds(10));
        await pipe.WaitForConnectionAsync(timeout.Token);
        var actual = await CliWire.ReadAsync<JsonElement>(pipe, timeout.Token);
        if (!JsonElement.DeepEquals(actual, arguments)) throw new InvalidDataException("侧聊调用参数不匹配。");
        timeout.CancelAfter(TimeSpan.FromSeconds(100));
        var result = await deliver();
        await CliWire.WriteAsync(pipe, result, timeout.Token);
    }

    internal static async Task<Receipt> CallAsync(string instance, JsonElement parameters)
    {
        var meta = CodexJson.Field(parameters, "_meta");
        var threadId = CodexJson.Text(meta, "threadId");
        var callId = CodexJson.Text(meta, "callId");
        var arguments = CodexJson.Field(parameters, "arguments");
        if (CodexJson.Text(parameters, "name") != Tool || !Guid.TryParseExact(threadId, "D", out _) ||
            callId.Length is 0 or > 256 || arguments.ValueKind != JsonValueKind.Object)
            return new(false, "缺少有效的侧聊调用信息，未发送。");

        await using var pipe = new NamedPipeClientStream(".", PipeName(instance, threadId, callId),
            PipeDirection.InOut, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(110));
        try
        {
            await pipe.ConnectAsync(8000, limit.Token);
            await CliWire.WriteAsync(pipe, arguments, limit.Token);
            return await CliWire.ReadAsync<Receipt>(pipe, limit.Token);
        }
        catch (Exception e) when (e is IOException or TimeoutException or OperationCanceledException or UnauthorizedAccessException or JsonException)
        {
            return new(false, "未获取发送回执，请核对主会话，勿重复发送。");
        }
    }

    internal static async Task<int> RunAsync()
    {
        var instance = Environment.GetEnvironmentVariable(InstanceVariable);
        if (!Guid.TryParseExact(instance, "N", out _)) return 1;
        using var reader = new StreamReader(Console.OpenStandardInput(), Encoding.UTF8);
        await using var writer = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false)) { AutoFlush = true };
        var initialized = false;
        while (await reader.ReadLineAsync() is { } line)
        {
            if (line.Length > 256 * 1024) return 1;
            using var document = JsonDocument.Parse(line);
            var request = document.RootElement;
            if (CodexJson.Text(request, "jsonrpc") != "2.0" || !request.TryGetProperty("id", out var id)) continue;
            var parameters = CodexJson.Field(request, "params");
            object result;
            switch (CodexJson.Text(request, "method"))
            {
                case "initialize":
                    initialized = true;
                    result = new { protocolVersion = "2025-06-18", capabilities = new { tools = new { } },
                        serverInfo = new { name = Name, version = typeof(SidechatMcp).Assembly.GetName().Version!.ToString(3) } };
                    break;
                case "ping":
                    result = new { };
                    break;
                case "tools/list" when initialized:
                    result = new { tools = new[] { CodeWorkshop.SendToMainTool } };
                    break;
                case "tools/call" when initialized:
                    var receipt = await CallAsync(instance!, parameters);
                    result = new { isError = !receipt.Success, content = new[] { new { type = "text", text = receipt.Text } } };
                    break;
                default:
                    await writer.WriteLineAsync(JsonSerializer.Serialize(new { jsonrpc = "2.0", id,
                        error = new { code = -32601, message = "Method not found" } }));
                    continue;
            }
            await writer.WriteLineAsync(JsonSerializer.Serialize(new { jsonrpc = "2.0", id, result }));
        }
        return 0;
    }
}
