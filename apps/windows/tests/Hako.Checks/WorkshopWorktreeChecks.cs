using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Hako.Core;
using Hako.Platform;

internal static class WorkshopWorktreeChecks
{
    private const string ExistingThread = "22222222-2222-4222-8222-222222222222";
    private static JsonElement Json(object value) => JsonSerializer.SerializeToElement(value, WorkshopProtocol.Json);
    private static void Check(bool condition, string message) { if (!condition) throw new Exception(message); }
    private static async Task Git(string path, params string[] args)
    {
        var result = await GitCommand.RunAsync(path, default, args);
        Check(result.ExitCode == 0, "Fixture git failed: " + string.Join(' ', args));
    }
    private static async Task Reject(Func<Task<object?>> action, string code)
    {
        try { await action(); throw new Exception("Expected rejection: " + code); }
        catch (WorkshopException error) when (error.Code == code) { }
    }

    internal static async Task RunAsync()
    {
        var directory = Path.Combine(Path.GetTempPath(), "hako-worktrees-" + Guid.NewGuid().ToString("N"));
        var code = Path.Combine(directory, "Code");
        var main = Path.Combine(code, "fixture");
        var linked = Path.Combine(code, "fixture sibling");
        var outside = Path.Combine(directory, "外部 worktree");
        var storage = Path.Combine(directory, "state");
        Directory.CreateDirectory(main);
        Check(CodeWorkshop.WorkspaceContains(main, @"\\?\" + main + Path.DirectorySeparatorChar + "src"), "Extended Windows path was not normalized");
        var writer = CodexWriterState.Free;
        Task<CodexAppServer> Start(CancellationToken token)
        {
            var start = new ProcessStartInfo(Environment.ProcessPath!);
            if (Path.GetFileNameWithoutExtension(Environment.ProcessPath!).Equals("dotnet", StringComparison.OrdinalIgnoreCase))
                start.ArgumentList.Add(typeof(Program).Assembly.Location);
            start.ArgumentList.Add("--workshop-worktrees-fixture");
            start.Environment["HAKO_WORKTREE_MAIN"] = main;
            start.Environment["HAKO_WORKTREE_LINKED"] = linked;
            start.Environment["HAKO_WORKTREE_RECORD"] = Path.Combine(directory, "cwd.txt");
            return CodexAppServer.StartAsync(token, start);
        }
        CodeWorkshop Service() => new(storage, code, directory, Start, _ => writer);
        try
        {
            await Git(main, "init", "-b", "master");
            await Git(main, "config", "user.name", "Fixture");
            await Git(main, "config", "user.email", "fixture@example.invalid");
            await Git(main, "config", "commit.gpgSign", "false");
            File.WriteAllText(Path.Combine(main, "base.txt"), "main");
            await Git(main, "add", "base.txt"); await Git(main, "commit", "-m", "initial");
            await Git(main, "worktree", "add", "-b", "feature/linked", "--", linked);
            await Git(main, "worktree", "add", "-b", "feature/external", "--", outside);
            var parsed = CodeWorkshop.ParseWorktrees((await GitCommand.RunAsync(main, default, ["worktree", "list", "--porcelain", "-z"])).Output);
            Check(parsed.Length == 3 && parsed[0].IsMain && parsed.Any(tree => tree.Path == outside && tree.Branch == "feature/external"),
                "Porcelain parser lost main, sibling, Unicode or external paths");
            await using (var service = Service())
            {
                var catalog = Json((await service.CatalogAsync(Json(new { }), default))!);
                Check(catalog.GetProperty("applications").GetArrayLength() == 1, "Sibling worktrees became separate projects");
                var app = catalog.GetProperty("applications")[0].GetProperty("id").GetString()!;
                var trees = Json((await service.WorktreesAsync(Json(new { applicationId = app }), default))!).GetProperty("worktrees");
                var treeId = trees.EnumerateArray().Single(tree => tree.GetProperty("path").GetString() == linked).GetProperty("id").GetString()!;
                var mainId = trees[0].GetProperty("id").GetString()!;
                Check((await service.ResolveWorkspaceAsync(Json(new { applicationId = app }), default)) == main, "No selection did not resolve to main");
                Check((await service.ResolveWorkspaceAsync(Json(new { applicationId = app, worktreeId = treeId }), default)) == linked,
                    "Selected worktree did not resolve");
                Check((await service.ResolveWorkspaceAsync(Json(new { applicationId = app, threadId = ExistingThread }), default)) == linked,
                    "Existing session lost its cwd");
                await using (var commands = new CommandTasks(Path.Combine(directory, "profile"), service))
                {
                    foreach (var workspaceId in new string?[] { treeId, null })
                    {
                        var commandId = Guid.NewGuid().ToString("D");
                        var input = Json(new { requestId = commandId, applicationId = app, worktreeId = workspaceId,
                            name = "Verify cwd", command = "Write-Output (Get-Location).Path", timeoutSeconds = 10, allowBackgroundProcesses = false });
                        var started = Json((await commands.CallAsync("commands.start", input, default))!);
                        var expected = workspaceId is null ? main : linked;
                        Check(started.GetProperty("directory").GetString() == expected, "Command started in another workspace");
                        JsonElement page = default;
                        for (var attempt = 0; attempt < 200; attempt++)
                        {
                            page = Json((await commands.CallAsync("commands.read", Json(new { taskId = commandId, cursor = 0 }), default))!);
                            if (CodexJson.Text(page.GetProperty("task"), "state") is not ("starting" or "running")) break;
                            await Task.Delay(30);
                        }
                        Check(CodexJson.Text(page.GetProperty("task"), "state") == "succeeded" &&
                            CodexJson.Text(page, "output").Contains(expected, StringComparison.OrdinalIgnoreCase), "Command cwd output did not match its binding");
                    }
                }
                await Reject(() => service.ResolveWorkspaceAsync(Json(new { applicationId = app, threadId = ExistingThread, worktreeId = mainId }), default)
                    .ContinueWith<object?>(task => task.GetAwaiter().GetResult()), "codex_workspace_invalid");
                File.WriteAllText(Path.Combine(linked, "base.txt"), "linked");
                var changed = Json((await service.WorktreesAsync(Json(new { applicationId = app }), default))!).GetProperty("worktrees")
                    .EnumerateArray().Single(tree => tree.GetProperty("id").GetString() == treeId);
                Check(changed.GetProperty("changes").GetInt32() == 1, "Worktree status did not report modified files");
                var read = Json((await service.FilesAsync("files.read", Json(new { applicationId = app, threadId = ExistingThread, path = "base.txt" }), default))!);
                Check(Encoding.UTF8.GetString(Convert.FromBase64String(read.GetProperty("data").GetString()!)) == "linked", "Session files were read from main");
                await Reject(() => service.DeleteWorktreeAsync(Json(new { applicationId = app, worktreeId = mainId }), default), "worktree_protected");
                await Reject(() => service.DeleteWorktreeAsync(Json(new { applicationId = app, worktreeId = treeId }), default), "worktree_dirty");
                await Git(linked, "restore", "base.txt");
                using (service.AcquireWorkspace(linked))
                    await Reject(() => service.DeleteWorktreeAsync(Json(new { applicationId = app, worktreeId = treeId }), default), "worktree_busy");
                writer = CodexWriterState.Held;
                await Reject(() => service.DeleteWorktreeAsync(Json(new { applicationId = app, worktreeId = treeId }), default), "worktree_busy");
                writer = CodexWriterState.Free;
                var request = Json(new { applicationId = app, requestId = Guid.NewGuid().ToString("D"), branch = "feature/new", baseBranch = "master" });
                var created = Json((await service.CreateWorktreeAsync(request, default))!);
                var retry = Json((await service.CreateWorktreeAsync(request, default))!);
                Check(created.GetProperty("id").GetString() == retry.GetProperty("id").GetString(), "Create retry duplicated a worktree");
                var createdId = created.GetProperty("id").GetString()!;
                var selected = Json(new { applicationId = app, worktreeId = createdId, requestId = Guid.NewGuid().ToString("D"), message = "fixture" });
                var accepted = Json((await service.StartAsync(selected, default))!);
                Check(accepted.GetProperty("cwd").GetString() == created.GetProperty("path").GetString(), "New session ignored selected worktree");
                for (var attempt = 0; attempt < 100 && !File.Exists(Path.Combine(directory, "cwd.txt")); attempt++) await Task.Delay(30);
                Check(File.ReadAllText(Path.Combine(directory, "cwd.txt")) == created.GetProperty("path").GetString(), "Codex thread/start used another cwd");
                var again = Json((await service.StartAsync(selected, default))!);
                Check(again.GetProperty("id").GetString() == accepted.GetProperty("id").GetString(), "Send retry lost request identity");
                await service.DeleteWorktreeAsync(Json(new { applicationId = app, worktreeId = treeId }), default);
                Check(!Directory.Exists(linked), "Clean worktree was not removed");
                Check((await GitCommand.RunAsync(main, default, ["show-ref", "--verify", "refs/heads/feature/linked"])).ExitCode == 0,
                    "Deleting a worktree deleted its branch");
                var history = Json((await service.HistoryAsync(Json(new { threadId = ExistingThread }), default))!);
                Check(history.GetProperty("cwd").GetString() == linked, "Removed worktree lost session history");
                await Reject(() => service.StartAsync(Json(new { applicationId = app, threadId = ExistingThread,
                    requestId = Guid.NewGuid().ToString("D"), message = "must not retarget" }), default), "worktree_missing");
            }
            await using (var restarted = Service())
            {
                var catalog = Json((await restarted.CatalogAsync(Json(new { }), default))!);
                Check(catalog.GetProperty("sessions").EnumerateArray().Any(session => session.GetProperty("cwd").GetString() == linked),
                    "Restart forgot deleted worktree history association");
            }
            Console.WriteLine("Worktree checks passed: grouping, paths, selection, fixed bindings, retry, files, deletion guards and history.");
        }
        finally
        {
            Check(Path.GetDirectoryName(directory) == Path.GetTempPath().TrimEnd(Path.DirectorySeparatorChar), "Unexpected fixture cleanup path");
            if (Directory.Exists(directory))
            {
                foreach (var file in Directory.EnumerateFiles(directory, "*", SearchOption.AllDirectories)) File.SetAttributes(file, FileAttributes.Normal);
                Directory.Delete(directory, true);
            }
        }
    }

    internal static async Task FixtureAsync()
    {
        var linked = Environment.GetEnvironmentVariable("HAKO_WORKTREE_LINKED")!;
        var threadId = ExistingThread;
        var cwd = linked;
        void Write(object value) { Console.WriteLine(JsonSerializer.Serialize(value, WorkshopProtocol.Json)); Console.Out.Flush(); }
        while (await Console.In.ReadLineAsync() is { } line)
        {
            var input = JsonDocument.Parse(line).RootElement;
            if (!input.TryGetProperty("id", out var id)) continue;
            var method = CodexJson.Text(input, "method");
            var p = CodexJson.Field(input, "params");
            if (method == "thread/start")
            {
                cwd = CodexJson.Text(p, "cwd"); threadId = Guid.NewGuid().ToString("D");
                File.WriteAllText(Environment.GetEnvironmentVariable("HAKO_WORKTREE_RECORD")!, cwd);
            }
            var thread = new { id = threadId, cwd, name = "Fixture", preview = "fixture", updatedAt = 100L, recencyAt = 100L };
            object result = method switch
            {
                "thread/list" => new { data = CodexJson.Field(p, "archived").ValueKind == JsonValueKind.True ? [] : new[] { thread }, nextCursor = (string?)null },
                "thread/read" or "thread/start" or "thread/resume" => new { thread },
                "turn/start" => new { turn = new { id = "fixture-turn", status = "inProgress" } },
                _ => new { data = Array.Empty<object>(), nextCursor = (string?)null }
            };
            Write(new { id, result });
            if (method == "turn/start")
                Write(new { method = "turn/completed", @params = new { threadId, turn = new { id = "fixture-turn", status = "completed" } } });
        }
    }
}
