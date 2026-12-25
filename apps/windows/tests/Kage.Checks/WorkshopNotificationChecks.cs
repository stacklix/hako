using System;
using System.Collections.Concurrent;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Kage.Platform;

internal static class WorkshopNotificationChecks
{
    internal static async Task RunAsync()
    {
        var liveBrowser = new WorkshopJob { NotificationChannel="browser" };
        var native = new WorkshopJob();
        var input = new WorkshopApproval("input", "question", "", [new("choice","请选择部署目标",[])]);
        CodeWorkshop.RecordBrowserQuestion(liveBrowser,input);
        CodeWorkshop.RecordBrowserQuestion(native,input);
        CodeWorkshop.RecordBrowserQuestion(liveBrowser,new("command","command","",[]));
        if (liveBrowser.QuestionNotifications.Count!=1 || !liveBrowser.QuestionNotifications["input"].IsApproval ||
            liveBrowser.QuestionNotifications["input"].Summary!="请选择部署目标" || native.QuestionNotifications.Count!=0)
            throw new Exception("Blocking user-input request did not route exclusively to browser notifications");
        var excerpt = CodeWorkshop.NotificationText("  最后回复\n\t完成。 visualize{\"path\":\"C:/private.html\"} \0", 240);
        if (excerpt != "最后回复 完成。") throw new Exception("Notification excerpt did not normalize whitespace/control characters or remove internal preview references");
        const string markdown = "说明\n\n- **第一项**\n  - 子项\n\t代码缩进\n- 第二项";
        foreach (var newline in new[] { "\n", "\r\n", "\r" })
        {
            excerpt = CodeWorkshop.NotificationText("  " + markdown.Replace("\n", newline) + "\0\a\u007f  ", 240, preserveLineBreaks: true);
            if (excerpt != markdown) throw new Exception("Notification body lost line breaks, blank lines or Markdown indentation");
        }
        excerpt = CodeWorkshop.NotificationText("正文\nvisualize{\"path\":\"private.html\"}\n- 条目", 240, preserveLineBreaks: true);
        if (excerpt != "正文\n\n- 条目") throw new Exception("Multiline notification leaked an internal preview reference");
        excerpt = CodeWorkshop.NotificationText(string.Concat(Enumerable.Repeat("🛠\n", 130)), 240, preserveLineBreaks: true);
        if (excerpt.EnumerateRunes().Count() != 240 || !excerpt.EndsWith("…", StringComparison.Ordinal) || excerpt.Contains('\uFFFD'))
            throw new Exception("Multiline notification exceeded the Unicode length bound");
        excerpt = CodeWorkshop.NotificationText(string.Concat(Enumerable.Repeat("🛠", 250)), 240);
        if (excerpt.EnumerateRunes().Count() != 240 || !excerpt.EndsWith("…", StringComparison.Ordinal) || excerpt.Contains('\uFFFD'))
            throw new Exception("Notification excerpt split Unicode or exceeded its length limit");
        var directory = Path.Combine(Path.GetTempPath(), "hako-workshop-notifications-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        const string savedSummary = "本轮最后回复\n\n- **已完成**\n  - 子项";
        string Save(string state, string? scope, bool acknowledged = false, string channel = "")
        {
            var id = Guid.NewGuid().ToString("D");
            File.WriteAllBytes(Path.Combine(directory,id+".json"),JsonSerializer.SerializeToUtf8Bytes(new WorkshopJob {
                Id=id,State=state,Submitted=state=="running",NotificationScope=scope,NotificationAcknowledged=acknowledged,
                NotificationChannel=channel,
                Cwd=Path.Combine(directory,"Project"),SessionName="我的会话",ReplySummary=savedSummary,InputMessage="secret-prompt",
                FinishedAt=CodeWorkshop.TerminalState(state)?DateTimeOffset.UtcNow.ToUnixTimeMilliseconds():0
            },WorkshopProtocol.Json));
            return id;
        }
        var completed=Save("completed","cloud");
        var failed=Save("failed","cloud");
        var interrupted=Save("interrupted","cloud");
        var recovered=Save("running","cloud");
        var browser=Save("completed","cloud",channel:"browser");
        var browserJob=JsonSerializer.Deserialize<WorkshopJob>(File.ReadAllBytes(Path.Combine(directory,browser+".json")),WorkshopProtocol.Json)!;
        browserJob.QuestionNotifications["browser-question"]=new() { CreatedAt=DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), Summary="请补充选择" };
        browserJob.QuestionNotifications["expired-input"]=new() { CreatedAt=DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), Summary="已失效的问题",IsApproval=true };
        File.WriteAllBytes(Path.Combine(directory,browser+".json"),JsonSerializer.SerializeToUtf8Bytes(browserJob,WorkshopProtocol.Json));
        var ignored=new[] {Save("completed",null),Save("completed","other-server"),Save("completed","cloud",true),Save("paused","cloud"),Save("queued","cloud"),Save("steered","cloud"),Save("cancelled","cloud")};
        using var lifetime=new CancellationTokenSource(TimeSpan.FromSeconds(15));
        try
        {
            await using (var workshop=new CodeWorkshop(directory))
            {
                var received=new ConcurrentDictionary<string,WorkshopTerminal>();
                var watcher=workshop.WatchTerminalsAsync("cloud", item => { received[item.OperationId]=item; return Task.CompletedTask; },lifetime.Token);
                var deadline=DateTime.UtcNow.AddSeconds(5);
                while (received.Count<4 && DateTime.UtcNow<deadline) await Task.Delay(10);
                if (received.Count!=4 || ignored.Any(received.ContainsKey) || received.ContainsKey(browser) || received[recovered].State!="unknown") throw new Exception("Incorrect scope, terminal classification or restart recovery");
                if (received.Values.Any(item => item.ProjectName != "Project" || item.SessionName != "我的会话" || item.Summary != savedSummary))
                    throw new Exception("Restart lost project/session/reply metadata");
                if (JsonSerializer.Serialize(received[completed], WorkshopProtocol.Json).Contains("secret-prompt", StringComparison.Ordinal))
                    throw new Exception("Terminal event leaked the user's input");
                // An ACK from another server cannot remove the durable outbox entry.
                workshop.AcknowledgeTerminal("other-server",completed);
                if (JsonDocument.Parse(File.ReadAllBytes(Path.Combine(directory,completed+".json"))).RootElement.GetProperty("notificationAcknowledged").GetBoolean()) throw new Exception("Cross-server ACK accepted");
                foreach(var id in received.Keys) workshop.AcknowledgeTerminal("cloud",id);
                using (var directTimeout=new CancellationTokenSource(150)) {
                    var directBrowser=0;
                    try { await workshop.WatchTerminalsAsync("direct:fixture", notice=>{if(notice.OperationId==browser)directBrowser++;return Task.CompletedTask;},directTimeout.Token); } catch(OperationCanceledException) { }
                    if(directBrowser!=0) throw new Exception("Browser completion/question leaked into direct iOS push");
                }
                using (var browserTimeout=new CancellationTokenSource(150)) {
                    var browserNotices=new ConcurrentDictionary<string,WorkshopTerminal>();
                    try { await workshop.WatchTerminalsAsync("browser", notice=>{browserNotices[notice.QuestionId]=notice;return Task.CompletedTask;},browserTimeout.Token); } catch(OperationCanceledException) { }
                    if(browserNotices.Count!=2 || browserNotices[""].OperationId!=browser || browserNotices["browser-question"].State!="input_required")
                        throw new Exception("Browser outbox lost completion/question or included native messages");
                    workshop.AcknowledgeTerminal("direct:fixture",browser);
                    workshop.AcknowledgeTerminal("cloud",browser,"browser-question");
                    var unchanged=JsonSerializer.Deserialize<WorkshopJob>(File.ReadAllBytes(Path.Combine(directory,browser+".json")),WorkshopProtocol.Json)!;
                    if(unchanged.NotificationAcknowledged || unchanged.QuestionNotifications["browser-question"].Acknowledged) throw new Exception("Push ACK consumed browser notification");
                    workshop.AcknowledgeTerminal("browser",browser);
                    workshop.AcknowledgeTerminal("browser",browser,"browser-question");
                }
                lifetime.Cancel();
                try { await watcher; } catch(OperationCanceledException) { }
            }
            await using(var reopened=new CodeWorkshop(directory))
            {
                using var timeout=new CancellationTokenSource(150);
                var resent=0;
                try { await reopened.WatchTerminalsAsync("cloud", _=>{resent++;return Task.CompletedTask;},timeout.Token); } catch(OperationCanceledException) { }
                if(resent!=0) throw new Exception("Restart forgot persisted ACKs");
            }
        }
        finally { Directory.Delete(directory,true); }
        var questionDirectory = Path.Combine(Path.GetTempPath(), "hako-question-outbox-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(questionDirectory);
        var questionJob = new WorkshopJob { Id = Guid.NewGuid().ToString("D"), State = "completed", NotificationScope = "cloud",
            NotificationAcknowledged = true, ThreadId = Guid.NewGuid().ToString("D"), Cwd = "C:/Code/hako", SessionName = "Question session",
            QuestionNotifications = new() { ["async-question"] = new() { CreatedAt = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), Summary = "如何升级？" } } };
        File.WriteAllBytes(Path.Combine(questionDirectory, questionJob.Id + ".json"), JsonSerializer.SerializeToUtf8Bytes(questionJob, WorkshopProtocol.Json));
        try {
            await using (var questions = new CodeWorkshop(questionDirectory)) {
                using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(3));
                await questions.WatchTerminalsAsync("cloud", notice => {
                    if (notice.State != "input_required" || notice.QuestionId != "async-question" || notice.ThreadId != questionJob.ThreadId)
                        throw new Exception("Question notification lost routing or question identity");
                    questions.AcknowledgeTerminal("wrong-scope", notice.OperationId, notice.QuestionId);
                    var unchanged = JsonSerializer.Deserialize<WorkshopJob>(File.ReadAllBytes(Path.Combine(questionDirectory, questionJob.Id + ".json")), WorkshopProtocol.Json)!;
                    if (unchanged.QuestionNotifications[notice.QuestionId].Acknowledged) throw new Exception("Cross-scope question ACK accepted");
                    questions.AcknowledgeTerminal("cloud", notice.OperationId, notice.QuestionId);
                    timeout.Cancel(); return Task.CompletedTask;
                }, timeout.Token).ContinueWith(task => { if (task.IsFaulted) throw task.Exception!; });
            }
            await using (var questions = new CodeWorkshop(questionDirectory)) {
                using var timeout = new CancellationTokenSource(150);
                var count = 0;
                try { await questions.WatchTerminalsAsync("cloud", _ => { count++; return Task.CompletedTask; }, timeout.Token); } catch (OperationCanceledException) { }
                if (count != 0) throw new Exception("Restart resent an acknowledged question");
            }
        } finally { Directory.Delete(questionDirectory, true); }
        Console.WriteLine("PASS: durable Workshop completion/failure/interruption outbox, restart unknown, scope isolation, LAN-only exclusion and persisted acknowledgements");
    }
}
