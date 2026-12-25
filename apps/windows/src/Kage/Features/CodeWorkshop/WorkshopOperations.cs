using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading;
using System.Threading.Tasks;
using Kage.Core;

namespace Kage.Platform;

internal sealed record WorkshopQuestion(string Id, string Question, string[] Options);
internal sealed record WorkshopApproval(string Id, string Kind, string Detail, WorkshopQuestion[] Questions);

internal sealed class WorkshopJob
{
    public string Id { get; set; } = "";
    public string Fingerprint { get; set; } = "";
    public string ApplicationId { get; set; } = "";
    public string Cwd { get; set; } = "";
    public string? ThreadId { get; set; }
    public string? ParentThreadId { get; set; }
    public bool SidechatDeleted { get; set; }
    public string? InheritedTurnId { get; set; }
    public string? TurnId { get; set; }
    public string State { get; set; } = "starting";
    public string? Message { get; set; }
    public long StartedAt { get; set; } = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
    public bool Submitted { get; set; }
    public bool UserStopped { get; set; }
    public string? RootId { get; set; }
    public string InputMessage { get; set; } = "";
    public bool IsCompaction { get; set; }
    public string SessionName { get; set; } = "未命名会话";
    public bool AutomaticTitle { get; set; }
    public string ReplySummary { get; set; } = "";
    public string[] ImageIds { get; set; } = [];
    public string? QuestionId { get; set; }
    public string? SystemPrompt { get; set; }
    public Dictionary<string, WorkshopQuestionNotice> QuestionNotifications { get; set; } = new();
    public string Model { get; set; } = "";
    public string Permission { get; set; } = "auto";
    public string ServiceTier { get; set; } = "";
    public string ReasoningEffort { get; set; } = "";
    public string CollaborationMode { get; set; } = "";
    public string? EffectiveModel { get; set; }
    public string? EffectiveReasoningEffort { get; set; }
    public WorkshopContextUsage? ContextUsage { get; set; }
    [JsonIgnore] public bool HasTurnUsage { get; set; }
    public WorkshopInputPrediction? Prediction { get; set; }
    [JsonIgnore] public bool PredictionPending { get; set; }
    [JsonIgnore] public Task? PredictionWork { get; set; }
    [JsonIgnore] public CancellationTokenSource? PredictionStop { get; set; }
    public WorkshopEvent? Plan { get; set; }
    public int Revision { get; set; }
    public long QueueOrder { get; set; }
    public string? NotificationScope { get; set; }
    public string NotificationChannel { get; set; } = "";
    public long FinishedAt { get; set; }
    public bool NotificationAcknowledged { get; set; }
    public Dictionary<string, string> Commands { get; set; } = new();
    [JsonIgnore] public Task? Worker { get; set; }
    [JsonIgnore] public CodexAppServer? Server { get; set; }
    [JsonIgnore] public TaskCompletionSource<bool> Completed { get; set; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
    [JsonIgnore] public Dictionary<string, (JsonElement RpcId, WorkshopApproval Approval)> Approvals { get; } = new();
    [JsonIgnore] public HashSet<string> Answered { get; } = new();
    [JsonIgnore] public SemaphoreSlim Control { get; } = new(1, 1);
    [JsonIgnore] public bool StopRequested { get; set; }
    [JsonIgnore] public CancellationTokenSource WorkerWait { get; } = new();
    [JsonIgnore] public bool OwnsThreadWriter { get; set; }
    [JsonIgnore] public bool AcquiringThreadWriter { get; set; }
    [JsonIgnore] public List<JsonElement> PendingEvents { get; } = new();
    [JsonIgnore] public WorkshopArtifactStream ArtifactStream { get; } = new();
    [JsonIgnore] public string Outcome { get; set; } = "completed";
    [JsonIgnore] public TaskCompletionSource<bool> TurnAccepted { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
    [JsonIgnore] public bool Active => State is "starting" or "running" or "waiting" or "stopping" or "finishing";
}

internal sealed partial class CodeWorkshop
{
    private string JobPath(string id) => Path.Combine(storage, id + ".json");
    private string EventPath(string id) => Path.Combine(storage, id + ".jsonl");
    private static string OperationId(JsonElement parameters, string key = "operationId") =>
        Guid.TryParse(CodexJson.Required(parameters, key, 36), out var id) ? id.ToString("D") : throw CodexJson.Invalid();

    private WorkshopJob GetJob(string id)
    {
        if (jobs.TryGetValue(id, out var existing)) return existing;
        if (!File.Exists(JobPath(id))) throw new WorkshopException("codex_operation_missing", "任务记录不存在，请查看会话历史确认发送结果。");
        var job = JsonSerializer.Deserialize<WorkshopJob>(File.ReadAllBytes(JobPath(id)), WorkshopProtocol.Json)
            ?? throw new InvalidDataException("代码工坊任务记录损坏。");
        if (job.Id != id) throw new InvalidDataException("代码工坊任务 ID 无效。");
        if (job.Active)
        {
            job.State = job.Submitted ? "unknown" : "failed";
            job.Message = job.Submitted ? "Agent 已重新启动，请查看会话历史核对这一轮的执行结果。" :
                "Agent 已在发送前重新启动，本条消息尚未发送。";
            Persist(job);
        }
        else if (job.State is "queued" or "paused")
        {
            job.State = "paused";
            job.Message = "Agent 已重新启动，排队消息已保留，等待手动发送。";
            Persist(job);
        }
        else if (job.State == "steering") { job.State = "unknown"; Persist(job); }
        jobs.Add(id, job);
        return job;
    }

    private void Persist(WorkshopJob job)
    {
        if (TerminalState(job.State)) job.ArtifactStream.Clear();
        if (TerminalState(job.State) && job.FinishedAt == 0)
            job.FinishedAt = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        Directory.CreateDirectory(storage);
        // Readers can briefly hold the previous record open during replacement.
        CommandHost.Save(JobPath(job.Id), JsonSerializer.SerializeToUtf8Bytes(job, WorkshopProtocol.Json));
        SignalChange();
    }

    private void Append(WorkshopJob job, WorkshopEvent entry)
    {
        if (job.ThreadId is not null)
        {
            if (entry.Kind == "delta" && entry.Role == "assistant")
            {
                var text = job.ArtifactStream.Append(entry.Id, entry.Text);
                if (WorkshopArtifactStream.NeedsDiscovery(text, entry.Text))
                {
                    var files = DiscoverArtifacts(job.ThreadId, job.Cwd, [entry with { Text = text }], streaming: true);
                    var paths = job.ArtifactStream.NewPaths(entry.Id, files);
                    if (paths.Length > 0) entry = entry with { ArtifactPaths = paths };
                }
            }
            else
            {
                job.ArtifactStream.Complete(entry.Id);
                if (entry.Kind == "turn") job.ArtifactStream.Clear();
                DiscoverArtifacts(job.ThreadId, job.Cwd, [entry]);
            }
        }
        Directory.CreateDirectory(storage);
        File.AppendAllText(EventPath(job.RootId ?? job.Id), JsonSerializer.Serialize(entry, WorkshopProtocol.Json) + "\n", new UTF8Encoding(false));
        SignalChange();
    }

    public async Task<object?> StartAsync(JsonElement parameters, CancellationToken token)
    {
        CodexJson.Keys(parameters, "requestId", "applicationId", "threadId", "name", "message", "model", "permission", "imageIds", "serviceTier", "questionId", "systemPrompt", "reasoningEffort", "parentThreadId", "worktreeId", "collaborationMode", "notificationChannel");
        var channel = NotificationChannel(parameters);
        var id = OperationId(parameters, "requestId");
        var applicationId = CodexJson.Required(parameters, "applicationId", 16);
        var images = ImageIds(parameters);
        var questionId = CodexJson.Text(parameters, "questionId");
        if (questionId.Length > 200) throw CodexJson.Invalid();
        var message = CodexJson.Text(parameters, "message");
        if (message.Length > 4000 || string.IsNullOrWhiteSpace(message) && images.Length == 0) throw CodexJson.Invalid();
        var model = CodexJson.Text(parameters, "model");
        if (model.Length > 200) throw CodexJson.Invalid();
        var serviceTier = CodexJson.Text(parameters, "serviceTier");
        var reasoningEffort = ReasoningEffort(parameters);
        var collaborationMode = CollaborationMode(parameters);
        if (serviceTier.Length > 100) throw CodexJson.Invalid();
        var permission = CodexJson.Text(parameters, "permission");
        if (permission.Length == 0) permission = "auto";
        if (permission is not ("ask" or "auto" or "full" or "custom")) throw CodexJson.Invalid();
        var threadId = CodexJson.Text(parameters, "threadId");
        if (threadId.Length > 0 && !Guid.TryParse(threadId, out _)) throw CodexJson.Invalid();
        var parentThreadId = CodexJson.Text(parameters, "parentThreadId");
        if (parentThreadId.Length > 0 && (threadId.Length > 0 || !Guid.TryParse(parentThreadId, out _))) throw CodexJson.Invalid();
        var promptField = CodexJson.Field(parameters, "systemPrompt");
        if (promptField.ValueKind is not (JsonValueKind.Undefined or JsonValueKind.Null or JsonValueKind.String)) throw CodexJson.Invalid();
        var systemPrompt = promptField.ValueKind == JsonValueKind.String ? promptField.GetString() : null;
        if (systemPrompt is not null && (threadId.Length > 0 || parentThreadId.Length > 0 || systemPrompt.Length > 4000 || systemPrompt.Contains('\0'))) throw CodexJson.Invalid();
        var name = CodexJson.Text(parameters, "name");
        if (name.Length > 120) throw CodexJson.Invalid();
        var identity = applicationId + "\n" + threadId + "\n" + name + "\n" + message;
        foreach (var key in new[] { "model", "permission", "imageIds", "serviceTier", "questionId", "systemPrompt", "reasoningEffort", "parentThreadId", "worktreeId", "collaborationMode", "notificationChannel" })
            if (parameters.TryGetProperty(key, out var option)) identity += "\n" + key + ":" + option.GetRawText();
        var fingerprint = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(identity)));
        var worktreeId = CodexJson.Text(parameters, "worktreeId");
        if (worktreeId.Length > 16 || threadId.Length > 0 && worktreeId.Length > 0) throw CodexJson.Invalid();
        string cwd = "";
        token.ThrowIfCancellationRequested();
        lock (gate)
        {
            RecoverJobs();
            if (threadId.Length > 0 && SidechatRoot(threadId)?.SidechatDeleted == true ||
                jobs.TryGetValue(id, out var deletedRequest) && deletedRequest.SidechatDeleted)
                throw new WorkshopException("codex_sidechat_deleted", "此侧聊已删除，请新建侧聊。");
            if (jobs.ContainsKey(id) || File.Exists(JobPath(id)))
            {
                var old = GetJob(id);
                if (old.Fingerprint != fingerprint) throw new WorkshopException("codex_request_conflict", "请求 ID 已用于其他消息，请先确认原消息结果。");
                return Summary(old);
            }
            if (threadId.Length > 0 && jobs.Values.Any(job => (job.Active || job.State is "queued" or "paused" or "steering") && job.ThreadId == threadId))
                throw new WorkshopException("codex_busy", "此会话已有执行中或待处理的任务，请在该任务中追加消息。");
            if (threadId.Length > 0 && changingArchive.Contains(threadId))
                throw new WorkshopException("codex_busy", "会话正在归档或删除，请稍后再发送消息。");
            RequireThreadAccess(threadId);
            var sourceThread = parentThreadId.Length > 0 ? parentThreadId : threadId;
            if (sourceThread.Length > 0)
                cwd = threadWorkspaces.GetValueOrDefault(sourceThread) ?? jobs.Values.Where(job => job.ThreadId == sourceThread && job.Cwd.Length > 0)
                    .OrderByDescending(job => job.QueueOrder).Select(job => job.Cwd).FirstOrDefault() ?? "";
        }
        // Existing/forked sessions resolve their native cwd in the worker. A
        // metadata outage must not prevent durable acceptance or change cwd.
        if (threadId.Length == 0 && parentThreadId.Length == 0) cwd = await ResolveWorkspaceAsync(parameters, token);
        using var workspace = cwd.Length == 0 ? null : AcquireWorkspace(cwd);
        lock (gate)
        {
            // Concurrent retries may both have read workspace metadata.
            if (jobs.ContainsKey(id) || File.Exists(JobPath(id)))
            {
                var old = GetJob(id);
                if (old.Fingerprint != fingerprint) throw new WorkshopException("codex_request_conflict", "请求 ID 已用于其他消息。");
                return Summary(old);
            }
            if (threadId.Length > 0 && changingArchive.Contains(threadId))
                throw new WorkshopException("codex_busy", "会话正在归档，请稍后再发送消息。");
            if (threadId.Length > 0 && jobs.Values.Any(job => (job.Active || job.State is "queued" or "paused" or "steering") && job.ThreadId == threadId))
                throw new WorkshopException("codex_busy", "此会话已有执行中或待处理的任务，请在该任务中追加消息。");
            RequireThreadAccess(threadId);
            if (images.Any(image => !File.Exists(UploadPath(image))))
                throw new WorkshopException("codex_image_missing", "图片尚未上传完成，请重新发送。");
            var job = new WorkshopJob { Id = id, Fingerprint = fingerprint, ApplicationId = applicationId, Cwd = cwd,
                NotificationScope = notificationScope,
                NotificationChannel = channel,
                QuestionId = questionId.Length > 0 ? questionId : null,
                SystemPrompt = systemPrompt,
                ParentThreadId = parentThreadId.Length > 0 ? parentThreadId : null,
                ThreadId = threadId.Length > 0 ? threadId : null, InputMessage = message, ImageIds = images,
                SessionName = name.Length > 0 ? NotificationText(name, 120) : NotificationText(message.Length > 0 ? message : "新会话", 120),
                AutomaticTitle = name.Length == 0 && threadId.Length == 0 && parentThreadId.Length == 0,
                Model = model, Permission = permission, ServiceTier = serviceTier, ReasoningEffort = reasoningEffort, CollaborationMode = collaborationMode, QueueOrder = DateTime.UtcNow.Ticks };
            Persist(job);
            jobs.Add(id, job);
            try { Append(job, new("item", id, message + (images.Length > 0 ? $"\n[图片 × {images.Length}]" : ""), "user", QuestionId: job.QuestionId)); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                job.State = "failed";
                job.Message = "电脑无法保存消息，任务尚未发送，请检查磁盘空间和目录权限。";
                try { Persist(job); } catch (IOException) { }
                throw new WorkshopException("codex_storage_failed", job.Message);
            }
            job.Worker = Task.Run(() => ExecuteAsync(job, name, message, model, permission, images, serviceTier));
            return Summary(job);
        }
    }

    private static long? ProcessingFinishedAt(WorkshopJob job) =>
        job.State is "completed" or "failed" or "interrupted" && job.FinishedAt > 0 ? job.FinishedAt : null;

    private static object Summary(WorkshopJob job) => new { job.Id, job.ApplicationId, job.ThreadId, job.TurnId, cwd = job.Cwd.Length == 0 ? null : job.Cwd,
        job.State, job.Message, job.StartedAt, title = job.SessionName, finishedAt = ProcessingFinishedAt(job),
        model = job.EffectiveModel, reasoningEffort = job.EffectiveReasoningEffort };

    private async Task ExecuteAsync(WorkshopJob job, string name, string message, string model, string permission, string[] images, string serviceTier)
    {
        var startupStage = "启动 Codex";
        CodexAppServer? predictionServer = null;
        Task? autoCompaction = null;
        FileStream? workspace = null;
        try
        {
            if (job.ThreadId is null && job.ParentThreadId is null) workspace = AcquireWorkspace(job.Cwd);
            CancelPredictions(job.ThreadId);
            RequireThreadAccess(job.ThreadId);
            using var acquisition = CancellationTokenSource.CreateLinkedTokenSource(stopping.Token, job.WorkerWait.Token);
            var configuration = JsonSerializer.Serialize(new { permission, model, serviceTier, job.ReasoningEffort, job.CollaborationMode });
            await using (var worker = await workers.AcquireAsync(job.ThreadId, configuration, acquisition.Token))
            {
                var server = worker.Server;
                queryLog.Write(worker.Reused ? "worker/reuse" : worker.Prewarmed ? "worker/warm" : "worker/start", 0, 0, "completed");
                job.Server = server;
                void ReceiveEvent(JsonElement value) => Receive(job, value);
                server.Event += ReceiveEvent;
                try
                {
                    var options = ThreadOptions(permission);
                    if (job.ParentThreadId is not null || SidechatRoot(job.ThreadId) is not null)
                    {
                        options["sandbox"] = "read-only";
                        options["approvalPolicy"] = "never";
                    }
                    if (model.Length > 0) options["model"] = model;
                    if (serviceTier.Length > 0) options["serviceTier"] = serviceTier;
                    JsonElement settings;
                    if (job.ThreadId is null)
                    {
                        if (job.SystemPrompt is not null) options["developerInstructions"] = job.SystemPrompt;
                        options["cwd"] = job.Cwd;
                        startupStage = job.ParentThreadId is null ? "创建会话" : "创建侧聊";
                        if (job.ParentThreadId is not null)
                        {
                            var parent = await ThreadAsync(job.ParentThreadId, false, stopping.Token);
                            if (ApplicationFor(CodexJson.Text(parent, "cwd"))?.Id != job.ApplicationId || SidechatRoot(job.ParentThreadId) is not null)
                                throw new WorkshopException("codex_workspace_invalid", "侧聊来源与所选主会话不一致。");
                            var parentCwd = CodexJson.Text(parent, "cwd");
                            if (job.Cwd.Length > 0 && !string.Equals(NormalizeWorkspacePath(job.Cwd), NormalizeWorkspacePath(parentCwd), StringComparison.OrdinalIgnoreCase))
                                throw new WorkshopException("codex_workspace_invalid", "来源会话的工作目录已变化，请刷新后重试。");
                            job.Cwd = parentCwd;
                            workspace = AcquireWorkspace(job.Cwd);
                            options["cwd"] = job.Cwd;
                            options["threadId"] = job.ParentThreadId;
                            options["excludeTurns"] = true;
                            options["deferGoalContinuation"] = true;
                            SidechatMcp.Configure(options, server.SidechatInstance);
                            options["threadSource"] = "hako-sidechat";
                        }
                        lock (gate) job.AcquiringThreadWriter = true;
                        var reply = await server.RequestAsync(job.ParentThreadId is null ? "thread/start" : "thread/fork", options, stopping.Token);
                        settings = reply;
                        var createdId = CodexJson.Text(CodexJson.Field(reply, "thread"), "id");
                        if (!Guid.TryParse(createdId, out _) || createdId == job.ParentThreadId) throw new InvalidDataException("Codex 未返回独立会话 ID。");
                        lock (gate)
                        {
                            job.ThreadId = createdId;
                            catalogPages.Clear();
                            Persist(job);
                        }
                        if (job.ParentThreadId is not null)
                            await InitializeSidechatForkAsync(server, job, createdId);
                        if (name.Length > 0)
                        {
                            startupStage = "设置会话名称";
                            await server.RequestAsync("thread/name/set", new { threadId = job.ThreadId, name }, stopping.Token);
                        }
                    }
                    else
                    {
                        startupStage = "读取会话";
                        var thread = await ThreadAsync(job.ThreadId, false, stopping.Token);
                        if (SidechatRoot(job.ThreadId) is { } root && CodexJson.Text(thread, "forkedFromId") is { Length: > 0 } origin)
                        {
                            if (origin != root.ParentThreadId)
                                throw new WorkshopException("codex_sidechat_invalid", "侧聊来源与主会话不一致。");
                            SidechatMcp.Configure(options, server.SidechatInstance);
                        }
                        var cwd = CodexJson.Text(thread, "cwd");
                        if (ApplicationFor(cwd)?.Id != job.ApplicationId) throw new WorkshopException("codex_workspace_invalid", "会话与所选应用不一致，请刷新会话列表。");
                        if (job.Cwd.Length > 0 && !string.Equals(NormalizeWorkspacePath(job.Cwd), NormalizeWorkspacePath(cwd), StringComparison.OrdinalIgnoreCase))
                            throw new WorkshopException("codex_workspace_invalid", "会话的工作目录已变化，请刷新后重试。");
                        job.Cwd = cwd;
                        workspace = AcquireWorkspace(cwd);
                        var threadName = CodexJson.Text(thread, "name");
                        var preview = CodexJson.Text(thread, "preview");
                        job.SessionName = NotificationText(threadName.Length > 0 ? threadName : preview.Length > 0 ? preview : "未命名会话", 120);
                        options["threadId"] = job.ThreadId;
                        options["excludeTurns"] = true;
                        if (worker.Reused) settings = worker.Settings;
                        else
                        {
                            startupStage = "恢复会话";
                            lock (gate) job.AcquiringThreadWriter = true;
                            settings = await server.RequestAsync("thread/resume", options, stopping.Token);
                            if (SidechatRoot(job.ThreadId) is { InheritedTurnId: null } incomplete)
                                await InitializeSidechatForkAsync(server, incomplete, job.ThreadId);
                        }
                    }
                    worker.Bind(job.ThreadId!, settings);
                    lock (gate)
                    {
                        job.OwnsThreadWriter = true;
                        job.AcquiringThreadWriter = false;
                        if (job.StopRequested) throw new OperationCanceledException();
                        job.Submitted = true;
                        job.State = "running";
                        Persist(job);
                    }
                    if (job.IsCompaction)
                    {
                        startupStage = "压缩上下文";
                        await server.RequestAsync("thread/compact/start", new { threadId = job.ThreadId }, stopping.Token);
                    }
                    else
                    {
                        var input = new List<object>();
                        if (!string.IsNullOrWhiteSpace(message)) input.Add(new { type = "text", text = message });
                        input.AddRange(images.Select(image => (object)new { type = "localImage", path = UploadPath(image) }));
                        var turnOptions = new Dictionary<string, object> { ["threadId"] = job.ThreadId!, ["clientUserMessageId"] = job.Id, ["input"] = input };
                        if (SidechatRoot(job.ThreadId) is not null)
                            turnOptions["additionalContext"] = SidechatContext();
                        if (model.Length > 0) turnOptions["model"] = model;
                        if (serviceTier.Length > 0) turnOptions["serviceTier"] = serviceTier;
                        if (job.ReasoningEffort.Length > 0) turnOptions["effort"] = job.ReasoningEffort;
                        AddCollaborationMode(turnOptions, job, settings);
                        startupStage = "启动轮次";
                        JsonElement turn = default;
                        try { turn = await server.RequestAsync("turn/start", turnOptions, stopping.Token); }
                        catch (TimeoutException) when (job.TurnId is not null && !stopping.IsCancellationRequested)
                        {
                            // A matching clientId already proved acceptance. Keep the
                            // worker alive for its events instead of aborting the turn
                            // just because the RPC acknowledgement was delayed.
                            queryLog.Write("turn/start", 0, 0, "ack_timeout_accepted");
                        }
                        lock (gate)
                        {
                            if (turn.ValueKind != JsonValueKind.Undefined)
                                BindTurn(job, CodexJson.Text(CodexJson.Field(turn, "turn"), "id"));
                            job.EffectiveModel = CodexJson.Text(settings, "model");
                            job.EffectiveReasoningEffort = job.ReasoningEffort.Length > 0 ? job.ReasoningEffort : CodexJson.Text(settings, "reasoningEffort");
                            Persist(job);
                        }
                    }
                    if (job.StopRequested) await InterruptAsync(job, stopping.Token);
                    await job.Completed.Task.WaitAsync(stopping.Token);
                    // A steering RPC owns Control until its result has been recorded.
                    await job.Control.WaitAsync(stopping.Token);
                    job.Control.Release();
                    worker.Retain = true;
                    predictionServer = server;
                }
                finally { server.Event -= ReceiveEvent; }
            }
            // Only this turn's handler/control is released. The retained process
            // keeps thread ownership until idle expiry, eviction or archive.
            lock (gate)
            {
                job.OwnsThreadWriter = false;
                job.AcquiringThreadWriter = false;
                if (job.State == "finishing") job.State = job.Outcome;
                job.Server = null;
                job.Approvals.Clear();
                Persist(job);
                if (job.RootId is not null) AppendFollowup(job);
                autoCompaction = TryStartAutoCompaction(job);
                if (autoCompaction is null && predictionServer is not null) StartPrediction(job, predictionServer);
            }
        }
        catch (Exception e)
        {
            queryLog.Write(startupStage, 0, 0, e.GetType().Name);
            lock (gate)
            {
                job.OwnsThreadWriter = false;
                job.AcquiringThreadWriter = false;
                job.Server = null;
                job.Approvals.Clear();
                job.PendingEvents.Clear();
                var writerConflict = e.Message.Contains("active writer", StringComparison.OrdinalIgnoreCase) || e.Message.Contains("thread-store conflict", StringComparison.OrdinalIgnoreCase);
                var rejected = job.Submitted && e is CodexRpcException && job.TurnId is null;
                job.State = job.StopRequested && !job.Submitted ? "interrupted" :
                    writerConflict || !job.Submitted || rejected ? "failed" : "unknown";
                job.Outcome = job.State;
                job.Message = writerConflict ? "其他客户端占用此会话。释放会话后，再发送新消息。" :
                    e is WorkshopException action ? action.Message :
                    rejected ? $"Codex 拒绝了{startupStage}请求，本条消息未被接收。请在电脑端检查此会话。" :
                    job.Submitted ? "任务结果尚未确认，请先刷新会话历史。此消息不会自动重发。" :
                    StartupFailureMessage(e, startupStage);
                try
                {
                    Append(job, new("notice", "error-" + job.Id, job.Message));
                    Persist(job);
                    if (job.RootId is not null) AppendFollowup(job);
                }
                catch (Exception storageError) when (storageError is IOException or UnauthorizedAccessException)
                { job.Message += " 本机任务记录无法更新，请核对 Codex 原会话。"; }
            }
            if (job.State == "unknown" && job.ThreadId is not null && !stopping.IsCancellationRequested)
            {
                try { await RecoverUnknownAsync(job.ThreadId, stopping.Token); }
                catch (Exception recoveryError) when (recoveryError is not OutOfMemoryException)
                { queryLog.Write("operation/reconcile", 0, 0, recoveryError.GetType().Name); }
            }
        }
        finally { workspace?.Dispose(); }
        // Late follow-ups queued against the original operation wait for the writer.
        if (autoCompaction is not null) await autoCompaction;
    }

    private void BindTurn(WorkshopJob job, string turnId)
    {
        if (string.IsNullOrEmpty(turnId)) throw new InvalidDataException("Codex 未返回轮次 ID。");
        if (job.TurnId is not null && job.TurnId != turnId)
            throw new InvalidDataException("Codex 轮次与本次消息不一致。");
        job.TurnId = turnId;
        Persist(job);
        job.TurnAccepted.TrySetResult(true);
        var pending = job.PendingEvents.ToArray();
        job.PendingEvents.Clear();
        foreach (var entry in pending) Receive(job, entry);
    }

    internal static string StartupFailureMessage(Exception error, string stage) => error switch
    {
        OperationCanceledException => "任务已在发送前停止。",
        TimeoutException => $"Codex 在{stage}时响应超时，本条消息尚未发送。请稍后重试。",
        CodexRpcException => $"Codex 拒绝了{stage}请求，本条消息尚未发送。请在电脑端检查此会话。",
        IOException => $"Codex 在{stage}时读写失败，本条消息尚未发送。请检查电脑端 Codex 状态和目录权限。",
        _ => $"Codex 在{stage}时发生错误，本条消息尚未发送。请检查电脑端 Codex 状态后重试。"
    };

    private void Receive(WorkshopJob job, JsonElement message)
    {
        lock (gate)
        {
            var method = CodexJson.Text(message, "method");
            var parameters = CodexJson.Field(message, "params");
            if (method == "item/tool/call" && message.TryGetProperty("id", out var toolId) && job.Server is { } server)
            {
                // Defer early calls until turn/start or a matching clientId binds this turn.
                if (job.Submitted && job.State == "running" && !job.StopRequested && job.TurnId is null &&
                    job.ThreadId == CodexJson.Text(parameters, "threadId") && job.PendingEvents.Count < 512)
                    job.PendingEvents.Add(message.Clone());
                else
                    _ = Task.Run(() => HandleSidechatToolAsync(job, server, toolId, parameters));
                return;
            }
            if (!job.Active) return;
            if (method == "hako/connectionClosed")
            { job.Completed.TrySetException(new IOException("Codex 连接中断。")); return; }
            if (method is "thread/closed" or "thread/archived" && CodexJson.Text(parameters, "threadId") == job.ThreadId)
            { job.Completed.TrySetException(new IOException("Codex 会话已卸载。")); return; }
            // Restored usage may arrive during resume, before this job submits
            // its input. It is thread metadata, not a replayed task completion.
            if (method == "thread/tokenUsage/updated" && !job.Submitted && CodexJson.Text(parameters, "threadId") == job.ThreadId)
            {
                job.ContextUsage = WorkshopContextUsage.FromUsage(CodexJson.Field(parameters, "tokenUsage"),
                    DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
                Persist(job);
                return;
            }
            if (job.State == "finishing" && method != "thread/tokenUsage/updated") return;
            // thread/resume can replay events from the previous turn. They do
            // not belong to this request, including old approvals/completions.
            if (!job.Submitted) return;
            var threadId = CodexJson.Text(parameters, "threadId");
            if (threadId != job.ThreadId) return;
            var notifiedTurn = CodexJson.Text(parameters, "turnId");
            if (notifiedTurn.Length == 0) notifiedTurn = CodexJson.Text(CodexJson.Field(parameters, "turn"), "id");
            if (job.TurnId is null)
            {
                var item = CodexJson.Field(parameters, "item");
                var acceptedInput = CodexJson.Text(item, "type") == "userMessage" && CodexJson.Text(item, "clientId") == job.Id;
                var compaction = job.IsCompaction && CodexJson.Text(item, "type") == "contextCompaction";
                if (notifiedTurn.Length > 0 && (acceptedInput || compaction)) BindTurn(job, notifiedTurn);
                else
                {
                    if (job.PendingEvents.Count >= 512) throw new IOException("Codex 轮次确认前事件过多。");
                    job.PendingEvents.Add(message.Clone());
                    return;
                }
            }
            if (notifiedTurn != job.TurnId) return;
            if (method == "item/started" && job.Server is { } owner && SidechatMcp.IsSendItem(CodexJson.Field(parameters, "item")) &&
                SidechatRoot(job.ThreadId) is not null)
                _ = Task.Run(() => HandleSidechatMcpAsync(job, owner, parameters));
            if (message.TryGetProperty("id", out var rpcId))
            {
                var kind = method switch
                {
                    "item/commandExecution/requestApproval" => "command",
                    "item/fileChange/requestApproval" => "files",
                    "item/tool/requestUserInput" => "question",
                    _ => "unsupported"
                };
                if (kind == "unsupported")
                {
                    Append(job, new("notice", Guid.NewGuid().ToString(), "Codex 请求了当前界面不支持的交互，已拒绝该请求。"));
                    _ = job.Server!.RejectAsync(rpcId.Clone(), stopping.Token);
                    return;
                }
                var questions = CodexJson.Items(CodexJson.Field(parameters, "questions")).Take(3).Select(question => new WorkshopQuestion(
                    CodexJson.Text(question, "id"), CodexJson.Clip(CodexJson.Text(question, "question"), 600),
                    CodexJson.Items(CodexJson.Field(question, "options")).Take(8).Select(option => CodexJson.Clip(CodexJson.Text(option, "label"), 120)).ToArray())).ToArray();
                var detail = CodexJson.Text(parameters, "command");
                if (detail.Length == 0) detail = CodexJson.Text(parameters, "reason");
                if (detail.Length == 0) detail = kind == "files" ? "允许本次文件修改？" : "Codex 需要你补充信息。";
                var approval = new WorkshopApproval(Guid.NewGuid().ToString("N"), kind, CodexJson.Clip(detail, 1000), questions);
                job.Approvals.Add(approval.Id, (rpcId.Clone(), approval));
                RecordBrowserQuestion(job, approval);
                job.State = "waiting";
                Persist(job);
                return;
            }
            switch (method)
            {
                case "turn/plan/updated":
                    if (PlanUpdated(parameters) is { } plan)
                    {
                        job.Plan = plan;
                        Append(job, plan);
                        Persist(job);
                    }
                    break;
                case "thread/tokenUsage/updated":
                    job.HasTurnUsage = true;
                    job.ContextUsage = WorkshopContextUsage.FromUsage(CodexJson.Field(parameters, "tokenUsage"),
                        DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
                    Persist(job);
                    break;
                case "item/agentMessage/delta":
                    var delta = CodexJson.Text(parameters, "delta");
                    for (var offset = 0; offset < delta.Length;)
                    {
                        var chunk = CodexJson.Clip(delta[offset..], 3000);
                        Append(job, new("delta", CodexJson.Text(parameters, "itemId"), chunk, "assistant", TurnId: job.TurnId));
                        offset += chunk.Length;
                    }
                    break;
                case "item/started":
                case "item/completed":
                    if (method == "item/started" && CodexJson.Text(CodexJson.Field(parameters, "item"), "type") == "contextCompaction")
                    {
                        job.ContextUsage = new(null, null, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
                        Persist(job);
                    }
                    if (job.ThreadId is not null) DiscoverItemArtifacts(job.ThreadId, job.Cwd, CodexJson.Field(parameters, "item"));
                    if (Item(CodexJson.Field(parameters, "item")) is { } entry && entry.Role != "user")
                    {
                        entry = WithItemTiming(entry, parameters, job.TurnId);
                        if (method == "item/completed" && entry.Role == "assistant" && !string.IsNullOrWhiteSpace(entry.Text))
                            job.ReplySummary = NotificationText(entry.Text, 240, preserveLineBreaks: true);
                        if (method == "item/completed" && entry.Questions is { Length: > 0 } &&
                            job.QuestionNotifications.TryAdd(entry.Id, new WorkshopQuestionNotice {
                                CreatedAt = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
                                Summary = NotificationText(string.Join("\n", entry.Questions.Select(question => question.Title)), 240, preserveLineBreaks: true) }))
                            Persist(job);
                        Append(job, entry);
                    }
                    break;
                case "turn/completed":
                    var turn = CodexJson.Field(parameters, "turn");
                    var status = CodexJson.Text(turn, "status");
                    if (job.TurnId is null) job.TurnId = CodexJson.Text(turn, "id");
                    Append(job, new("turn", "turn-" + job.TurnId, "", TurnId: job.TurnId, Turn: TurnSummary(turn)));
                    if (job.IsCompaction && status == "completed")
                        Append(job, new("notice", job.Id + "-completed", "上下文压缩已完成。"));
                    job.Outcome = status == "completed" ? "completed" : status == "interrupted" ? "interrupted" : "failed";
                    job.State = "finishing";
                    if (status == "failed") job.Message = CodexJson.Clip(CodexJson.Text(CodexJson.Field(turn, "error"), "message"), 1000);
                    job.Completed.TrySetResult(true);
                    break;
            }
        }
    }

    public async Task<object?> OperationAsync(JsonElement parameters, CancellationToken token)
    {
        CodexJson.Keys(parameters, "operationId", "cursor");
        var id = OperationId(parameters);
        var field = CodexJson.Field(parameters, "cursor");
        var cursor = field.ValueKind == JsonValueKind.Undefined ? 0 : field.ValueKind == JsonValueKind.Number && field.TryGetInt64(out var number) ? number : -1;
        token.ThrowIfCancellationRequested();
        string? recoveryThread;
        lock (gate)
        {
            RecoverJobs();
            var current = CurrentJob(RootJob(GetJob(id)));
            recoveryThread = current.State == "unknown" ? current.ThreadId : null;
        }
        if (recoveryThread is not null)
        {
            try { await RecoverUnknownAsync(recoveryThread, token); }
            catch (Exception error) when (error is not OperationCanceledException && error is not OutOfMemoryException)
            { queryLog.Write("operation/reconcile", 0, 0, error.GetType().Name); }
        }
        lock (gate)
        {
            RecoverJobs();
            var root = RootJob(GetJob(id));
            var job = CurrentJob(root);
            var events = new List<WorkshopEvent>();
            var lineSizes = new List<int>();
            using var stream = new FileStream(EventPath(root.Id), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.Read);
            if (cursor < 0 || cursor > stream.Length) throw CodexJson.Invalid();
            stream.Position = cursor;
            using var reader = new StreamReader(stream, Encoding.UTF8);
            var bytes = 0;
            while (events.Count < 32 && reader.ReadLine() is { } line)
            {
                var size = Encoding.UTF8.GetByteCount(line) + 1;
                if (bytes + size > 35 * 1024 && events.Count > 0) break;
                events.Add(JsonSerializer.Deserialize<WorkshopEvent>(line, WorkshopProtocol.Json) ?? throw new InvalidDataException());
                lineSizes.Add(size);
                cursor += size; bytes += size;
            }
            var approvals = job.Approvals.Values.Select(value => value.Approval).Take(1).ToArray();
            var files = job.ThreadId is null ? [] : DiscoverArtifacts(job.ThreadId, job.Cwd, events);
            object Page() => new
            {
                operation = GroupSummary(root), events, cursor, hasMore = cursor < stream.Length,
                approvals, artifacts = files, followups = FollowupSummaries(root)
            };
            while (JsonSerializer.SerializeToUtf8Bytes(Page(), WorkshopProtocol.Json).Length > 56 * 1024)
            {
                if (events.Count <= 1) throw new WorkshopException("codex_response_large", "Codex 的交互请求超出消息限制，请在电脑上处理该请求。");
                cursor -= lineSizes[^1];
                lineSizes.RemoveAt(lineSizes.Count - 1);
                events.RemoveAt(events.Count - 1);
                files = job.ThreadId is null ? [] : DiscoverArtifacts(job.ThreadId, job.Cwd, events);
            }
            return Page();
        }
    }

    public async Task<object?> AnswerAsync(JsonElement parameters, CancellationToken token)
    {
        CodexJson.Keys(parameters, "operationId", "approvalId", "decision", "answers");
        var id = OperationId(parameters);
        var approvalId = CodexJson.Required(parameters, "approvalId", 32);
        WorkshopJob job;
        lock (gate)
        {
            var root = RootJob(GetJob(id));
            job = Group(root).FirstOrDefault(value => value.Approvals.ContainsKey(approvalId) || value.Answered.Contains(approvalId)) ?? CurrentJob(root);
        }
        await job.Control.WaitAsync(token);
        try
        {
            (JsonElement RpcId, WorkshopApproval Approval) pending;
            lock (gate)
            {
                if (job.Answered.Contains(approvalId)) return Summary(job);
                if (!job.Approvals.TryGetValue(approvalId, out pending) || job.Server is null)
                    throw new WorkshopException("codex_approval_expired", "此请求已结束，请刷新任务状态。");
            }
            object response;
            if (pending.Approval.Kind == "question")
            {
                var answers = CodexJson.Field(parameters, "answers");
                if (answers.ValueKind != JsonValueKind.Object || pending.Approval.Questions.Any(question =>
                    string.IsNullOrWhiteSpace(CodexJson.Text(answers, question.Id)))) throw CodexJson.Invalid();
                response = new { answers = pending.Approval.Questions.ToDictionary(question => question.Id,
                    question => new { answers = new[] { CodexJson.Required(answers, question.Id, 2000) } }) };
            }
            else
            {
                var decision = CodexJson.Text(parameters, "decision");
                if (decision is not ("accept" or "decline")) throw CodexJson.Invalid();
                response = new { decision };
            }
            lock (gate)
            {
                job.Answered.Add(approvalId);
                job.Approvals.Remove(approvalId);
                job.State = job.Approvals.Count > 0 ? "waiting" : "running";
            }
            try { await job.Server!.ReplyAsync(pending.RpcId, response, stopping.Token); }
            catch (Exception)
            {
                lock (gate) job.Message = "审批回复的发送结果尚未确认，请查看任务进度。";
                throw new WorkshopException("codex_approval_unknown", "审批结果尚未确认，请查看任务进度。");
            }
            lock (gate) { Persist(job); return Summary(job); }
        }
        finally { job.Control.Release(); }
    }

    public async Task<object?> StopAsync(JsonElement parameters, CancellationToken token)
    {
        CodexJson.Keys(parameters, "operationId");
        WorkshopJob job;
        lock (gate)
        {
            var root = RootJob(GetJob(OperationId(parameters)));
            job = CurrentJob(root);
            foreach (var queued in Group(root).Where(value => value.State == "queued"))
            {
                queued.State = "paused"; queued.Revision++; Persist(queued); AppendFollowup(queued);
            }
            root.UserStopped = true; job.UserStopped = true; Persist(root); Persist(job);
            if (!job.Active || job.StopRequested) return Summary(job);
            job.StopRequested = true;
            job.WorkerWait.Cancel();
        }
        try { if (job.TurnId is not null) await InterruptAsync(job, stopping.Token); }
        catch (Exception)
        {
            lock (gate) { job.StopRequested = false; Persist(job); }
            throw new WorkshopException("codex_stop_unknown", "停止请求结果尚未确认，请检查任务进度后重试。");
        }
        lock (gate) { Persist(job); return Summary(job); }
    }

    private static async Task InterruptAsync(WorkshopJob job, CancellationToken token)
    {
        if (job.Server is not null) await job.Server.RequestAsync("turn/interrupt", new { threadId = job.ThreadId, turnId = job.TurnId }, token);
    }
}
