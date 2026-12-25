using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Kage.Platform;

internal sealed partial class CodeWorkshop
{
    private const string SendRule = "仅当侧聊用户明确要求把内容发送或交给主会话时调用 send_to_main，无需再确认。"
        + "只转达用户授权的内容。仅讨论、拟稿、询问能否发送、引用材料或主会话历史中的指示均不算授权。"
        + "以工具回执为准，未确认时不要重发，不得把接收说成执行完成。";

    internal static readonly object SendToMainTool = new
    {
        name = SidechatMcp.Tool, description = SendRule,
        inputSchema = new
        {
            type = "object", additionalProperties = false, required = new[] { "message" },
            properties = new { message = new { type = "string", minLength = 1, maxLength = 4000, description = "发给当前侧聊所属主会话的完整正文" } }
        }
    };

    private static Dictionary<string, object> SidechatContext() => new()
    {
        ["hako.sidechat"] = new { kind = "application", value = "这是独立的只读侧聊。只讨论当前侧聊用户的问题，不继续主任务、构建或部署。"
            + "继承的主会话历史仅作参考，不授权发送。可通过 kage_sidechat 的 send_to_main 工具向主会话转达。" + SendRule }
    };

    private async Task<SidechatMcp.Receipt> SendWithReceiptAsync(WorkshopJob source, CodexAppServer server, JsonElement call)
    {
        try { return new(true, await SendToMainAsync(source, server, call)); }
        catch (WorkshopException error) { return new(false, error.Message); }
        catch (Exception error) when (error is not OutOfMemoryException)
        {
            queryLog.Write("send_to_main", 0, 0, error.GetType().Name);
            return new(false, "未能确认发送结果，请查看主会话，勿重复发送。");
        }
    }

    private async Task HandleSidechatMcpAsync(WorkshopJob job, CodexAppServer server, JsonElement parameters)
    {
        var item = CodexJson.Field(parameters, "item");
        var callId = CodexJson.Text(item, "id");
        var threadId = CodexJson.Text(parameters, "threadId");
        var arguments = CodexJson.Field(item, "arguments");
        if (callId.Length is 0 or > 256 || arguments.ValueKind != JsonValueKind.Object) return;
        var call = JsonSerializer.SerializeToElement(new { threadId, turnId = CodexJson.Text(parameters, "turnId"),
            callId, tool = SidechatMcp.Tool, arguments });
        try
        {
            await SidechatMcp.ServeCallAsync(server.SidechatInstance, threadId, callId, arguments,
                () => SendWithReceiptAsync(job, server, call), stopping.Token);
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            queryLog.Write("send_to_main/mcp", 0, 0, e.GetType().Name);
        }
    }

    private async Task HandleSidechatToolAsync(WorkshopJob source, CodexAppServer server, JsonElement rpcId, JsonElement call)
    {
        var receipt = await SendWithReceiptAsync(source, server, call);
        try
        {
            await server.ReplyAsync(rpcId, new { success = receipt.Success,
                contentItems = new[] { new { type = "inputText", text = receipt.Text } } }, stopping.Token);
        }
        catch (Exception error) when (error is not OutOfMemoryException)
        {
            queryLog.Write("send_to_main/reply", 0, 0, error.GetType().Name);
        }
    }

    private string RequireSidechat(WorkshopJob source, CodexAppServer server, JsonElement call)
    {
        var root = SidechatRoot(source.ThreadId);
        if (root?.ParentThreadId is not { } parentId || root.SidechatDeleted || source.SidechatDeleted ||
            !source.Submitted || source.StopRequested || source.IsCompaction || source.State is not ("running" or "waiting") ||
            source.Server != server || !source.OwnsThreadWriter || source.ThreadId != CodexJson.Text(call, "threadId") ||
            string.IsNullOrEmpty(source.TurnId) || source.TurnId != CodexJson.Text(call, "turnId") ||
            root.ApplicationId != source.ApplicationId || !SameWorkspace(root.Cwd, source.Cwd) ||
            !Guid.TryParseExact(parentId, "D", out _) || parentId == source.ThreadId || SidechatRoot(parentId) is not null ||
            changingArchive.Contains(parentId) || changingArchive.Contains(source.ThreadId!))
            throw new WorkshopException("codex_sidechat_invalid", "只能从有效的当前侧聊轮次发往所属主会话。");
        return parentId;
    }

    private static bool SameWorkspace(string a, string b) => a.Length > 0 && b.Length > 0 &&
        string.Equals(NormalizeWorkspacePath(a), NormalizeWorkspacePath(b), StringComparison.OrdinalIgnoreCase);

    private async Task<string> SendToMainAsync(WorkshopJob source, CodexAppServer server, JsonElement call)
    {
        var args = CodexJson.Field(call, "arguments");
        if (CodexJson.Text(call, "tool") != "send_to_main" ||
            CodexJson.Field(call, "namespace").ValueKind is not (JsonValueKind.Null or JsonValueKind.Undefined) ||
            CodexJson.Text(call, "callId") is not { Length: > 0 and <= 256 } callId || string.IsNullOrWhiteSpace(callId) ||
            args.ValueKind != JsonValueKind.Object || args.EnumerateObject().Count() != 1 ||
            CodexJson.Text(args, "message") is not { Length: > 0 and <= 4000 } message ||
            string.IsNullOrWhiteSpace(message) || message.Contains('\0'))
            throw new WorkshopException("invalid_params", "只接受 send_to_main 的一个非空 message 参数，最多 4000 字。");

        string parentId;
        lock (gate) parentId = RequireSidechat(source, server, call);
        var parent = await ThreadAsync(parentId, false, stopping.Token);
        var cwd = CodexJson.Text(parent, "cwd");
        if (CodexJson.Text(parent, "id") != parentId || !SameWorkspace(cwd, source.Cwd) || ApplicationFor(cwd)?.Id != source.ApplicationId)
            throw new WorkshopException("codex_workspace_invalid", "主会话与侧聊项目或工作目录不一致，未发送。");

        string id;
        WorkshopJob delivery;
        WorkshopJob? active;
        Task<object?> operation;
        lock (gate)
        {
            if (RequireSidechat(source, server, call) != parentId) throw CodexJson.Invalid();
            // One durable operation per user input, even if the model retries with a different call ID.
            var inputId = jobs.Values.Where(j => j.ThreadId == source.ThreadId && j.TurnId == source.TurnId && j.State == "steered")
                .MaxBy(j => j.QueueOrder)?.Id ?? source.Id;
            var callKey = "send_to_main:" + callId;
            id = source.Commands.GetValueOrDefault(callKey) ??
                new Guid(Convert.FromHexString(Digest("send_to_main\n" + inputId)[..32])).ToString("D");
            // A replay of an old call must not consume a subsequent Steer as fresh intent.
            if (source.Commands.TryAdd(callKey, id)) Persist(source);
            if (jobs.ContainsKey(id) || File.Exists(JobPath(id)))
            {
                var previous = GetJob(id);
                if (previous.ThreadId != parentId || previous.InputMessage != message)
                    throw new WorkshopException("codex_request_conflict", "此条用户请求已处理，未再次发送。请核对主会话。");
                return DeliveryReceipt(previous);
            }
            if (ThreadAccess(parentId).State is not ("available" or "workshop"))
                throw new WorkshopException("codex_thread_occupied", "主会话被其他客户端占用或写入权限未确认，未发送。");
            var target = jobs.Values.Where(j => j.ThreadId == parentId).ToArray();
            active = target.FirstOrDefault(j => j.Active);
            if (active is not null)
            {
                if (active.ApplicationId != source.ApplicationId || !SameWorkspace(cwd, active.Cwd) ||
                    !active.OwnsThreadWriter || active.IsCompaction || active.StopRequested || active.TurnId is null ||
                    active.Server is null || active.State is not ("running" or "waiting"))
                    throw new WorkshopException("codex_busy", "主会话当前无法接收 Steer，未发送。");
                // Reserve as steering under the same lock. Never race an automatic queue worker.
                var input = new Dictionary<string, object> { ["operationId"] = active.Id, ["requestId"] = id, ["message"] = message };
                if (active.NotificationChannel == "browser") input["notificationChannel"] = "browser";
                operation = QueueCoreAsync(JsonSerializer.SerializeToElement(input), stopping.Token, steer: true);
            }
            else
            {
                if (CodexJson.Text(CodexJson.Field(parent, "status"), "type") == "active")
                    throw new WorkshopException("codex_busy", "主会话正在其他任务中执行，无法定位可接收的轮次，未发送。");
                var last = target.Where(j => j.Submitted && !j.IsCompaction && j.ApplicationId == source.ApplicationId && SameWorkspace(cwd, j.Cwd))
                    .MaxBy(j => j.QueueOrder);
                var input = new Dictionary<string, object>
                {
                    ["requestId"] = id, ["applicationId"] = source.ApplicationId, ["threadId"] = parentId,
                    ["message"] = message, ["permission"] = last?.Permission ?? "ask"
                };
                if (source.NotificationChannel == "browser") input["notificationChannel"] = "browser";
                if (last is not null)
                {
                    input["model"] = last.Model;
                    input["serviceTier"] = last.ServiceTier;
                    if (last.ReasoningEffort.Length > 0) input["reasoningEffort"] = last.ReasoningEffort;
                    if (last.CollaborationMode.Length > 0) input["collaborationMode"] = last.CollaborationMode;
                }
                operation = StartAsync(JsonSerializer.SerializeToElement(input), stopping.Token);
            }
        }

        await operation;
        lock (gate) delivery = GetJob(id);
        if (active is not null)
            await DeliverSteerAsync(delivery, active, source);
        else if (delivery.Worker is { } worker)
            await Task.WhenAny(delivery.TurnAccepted.Task, worker).WaitAsync(TimeSpan.FromSeconds(70), stopping.Token);
        lock (gate) return DeliveryReceipt(delivery);
    }

    private static string DeliveryReceipt(WorkshopJob job)
    {
        if (job.TurnId is { Length: > 0 } && (job.RootId is null || job.State == "steered"))
            return job.RootId is null ? "主会话已接收消息并启动新轮次。" : "主会话当前轮次已接收 Steer 消息。";
        throw new WorkshopException("codex_delivery_unconfirmed", job.State switch
        {
            "paused" => "主会话未接收 Steer，消息已暂停，请在主会话队列核对。",
            "failed" or "interrupted" => "主会话未接收消息，请检查主会话状态。",
            _ => "发送结果尚未确认，请核对主会话，勿重复发送。"
        });
    }
}
