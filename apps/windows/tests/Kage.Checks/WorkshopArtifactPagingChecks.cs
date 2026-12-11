using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Kage.Core;
using Kage.Platform;

internal static class WorkshopArtifactPagingChecks
{
    private static JsonElement Json(object? value) => JsonSerializer.SerializeToElement(value, WorkshopProtocol.Json);
    private static void Check(bool condition, string message) { if (!condition) throw new Exception(message); }
    private static string Reference(string path) => "visualize" + JsonSerializer.Serialize(new { path }) + "";

    // Read-only diagnostic against real Codex history using the same dispatcher
    // as the Agent. Store caches/logs separately from the installed profile.
    public static async Task ReadLiveAsync(string thread, string path, string record)
    {
        path = Path.GetFullPath(path);
        record = Path.GetFullPath(record);
        Directory.CreateDirectory(record);
        await using var dispatcher = new WorkshopDispatcher(record);
        string? cursor = null;
        string? artifactId = null;
        var pages = new List<object>();
        var seen = new HashSet<string>();
        do
        {
            var page = Json(await dispatcher.CallAsync("history.read", Json(new { threadId = thread, cursor }), default));
            var references = page.GetProperty("entries").EnumerateArray().Any(entry =>
                CodexJson.Text(entry, "text").Contains(Path.GetFileName(path), StringComparison.Ordinal));
            var artifact = page.GetProperty("artifacts").EnumerateArray().FirstOrDefault(file =>
                string.Equals(CodexJson.Text(file, "path"), path, StringComparison.OrdinalIgnoreCase));
            var bytes = JsonSerializer.SerializeToUtf8Bytes(page, WorkshopProtocol.Json).Length;
            Check(bytes <= 56 * 1024, "Live history exceeded byte budget");
            pages.Add(new { index = pages.Count, bytes, references, artifacts = page.GetProperty("artifacts").GetArrayLength(), included = artifact.ValueKind == JsonValueKind.Object });
            if (references)
            {
                Check(artifact.ValueKind == JsonValueKind.Object, "Live message has a card reference without metadata");
                artifactId = CodexJson.Text(artifact, "id");
                break;
            }
            cursor = CodexJson.Text(page, "nextCursor");
            Check(cursor.Length == 0 || seen.Add(cursor), "Live cursor did not advance");
        } while (cursor.Length > 0 && pages.Count < 128);
        Check(artifactId is not null, "Expected live reference was not found within 128 history pages");
        using var content = new MemoryStream();
        string? revision = null;
        int total;
        do
        {
            var chunk = Json(await dispatcher.CallAsync("artifact.read", Json(new { threadId = thread, artifactId, offset = content.Length, revision }), default));
            revision ??= CodexJson.Text(chunk, "revision");
            var block = Convert.FromBase64String(CodexJson.Text(chunk, "content"));
            total = chunk.GetProperty("total").GetInt32();
            Check(block.Length > 0 && total <= 2 * 1024 * 1024, "Live artifact chunk did not advance or exceeded the read boundary");
            content.Write(block);
            Check(content.Length == chunk.GetProperty("nextOffset").GetInt32(), "Live artifact cursor disagreed with content length");
        } while (content.Length < total);
        var actual = content.ToArray();
        var expected = await File.ReadAllBytesAsync(path);
        Check(actual.SequenceEqual(expected), "Live artifact bytes differed from source");
        var report = new { threadId = thread, artifactId, path, pages, total, sha256 = Convert.ToHexString(SHA256.HashData(actual)).ToLowerInvariant(), matches = true };
        File.WriteAllBytes(Path.Combine(record, "live-artifact-verification.json"), JsonSerializer.SerializeToUtf8Bytes(report, new JsonSerializerOptions(WorkshopProtocol.Json) { WriteIndented = true }));
        Console.WriteLine(JsonSerializer.Serialize(report, WorkshopProtocol.Json));
    }

    public static async Task RunAsync(string directory, string code, string project, string thread,
        Func<CancellationToken, Task<CodexAppServer>> start)
    {
        var paths = Enumerable.Range(0, 101).Select(index => Path.Combine(project, "cards", index.ToString(), "same.html")).ToArray();
        foreach (var path in paths)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, "<div>" + path + "</div>");
        }
        var items = Enumerable.Range(0, 75).Select(index => (object)new { id = "card-" + index, type = "agentMessage",
            text = Reference(paths[index]) + (index % 3 == 0 ? new string('验', 2300) : "") }).ToList();
        void Save() => File.WriteAllBytes(Path.Combine(project, ".artifact-history.json"), JsonSerializer.SerializeToUtf8Bytes(items));
        Save();
        var storage = Path.Combine(directory, "artifact-pages");
        string CardId(string path) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(thread + "\n" + path.ToUpperInvariant())))[..24].ToLowerInvariant();
        void Validate(JsonElement page, string field)
        {
            Check(JsonSerializer.SerializeToUtf8Bytes(page, WorkshopProtocol.Json).Length <= 56 * 1024, "Artifact page exceeded the response budget");
            var expected = page.GetProperty(field).EnumerateArray().SelectMany(entry =>
                Regex.Matches(CodexJson.Text(entry, "text"), "visualize(\\{[^\\r\\n]*?\\})").Select(match =>
                    JsonSerializer.Deserialize<Dictionary<string, string>>(match.Groups[1].Value)!["path"])).ToHashSet();
            var files = page.GetProperty("artifacts").EnumerateArray().ToArray();
            Check(files.Select(file => CodexJson.Text(file, "path")).ToHashSet().SetEquals(expected),
                "Page metadata omitted a referenced card or included unrelated/basename-matched cards");
            Check(files.All(file => CodexJson.Text(file, "threadId") == thread &&
                CodexJson.Text(file, "id") == CardId(CodexJson.Text(file, "path"))), "Artifact identity crossed a thread or full-path boundary");
        }
        await using (var service = new CodeWorkshop(storage, code, directory, start))
        {
            string? cursor = null;
            var seen = new HashSet<string>();
            var ids = new List<string>();
            var reads = File.ReadAllLines(Path.Combine(project, ".history-item-reads")).Length;
            do
            {
                var page = Json(await service.HistoryAsync(Json(new { threadId = thread, cursor }), default));
                Validate(page, "entries");
                ids.InsertRange(0, page.GetProperty("entries").EnumerateArray().Select(entry => CodexJson.Text(entry, "id")));
                cursor = CodexJson.Text(page, "nextCursor");
                Check(cursor.Length == 0 || seen.Add(cursor), "Artifact pagination did not advance");
            } while (cursor.Length > 0);
            Check(ids.SequenceEqual(Enumerable.Range(0, 75).Select(index => "card-" + index)), "Artifact paging lost, reordered or duplicated messages");
            Check(File.ReadAllLines(Path.Combine(project, ".history-item-reads")).Length == reads + 2,
                "Artifact selection hydrated the transcript instead of bounded upstream pages");
            // The registry is now warm with 75 old cards. A new pure-reference
            // message must return all 26 new cards, not the first 20 registered.
            items.Add(new { id = "new-cards", type = "agentMessage", text = string.Join("\n", paths.Skip(75).Select(Reference)) });
            Save();
            var head = Json(await service.HistoryAsync(Json(new { threadId = thread }), default));
            Validate(head, "entries");
            Check(head.GetProperty("artifacts").EnumerateArray().Count(file => paths.Skip(75).Contains(CodexJson.Text(file, "path"))) == 26,
                "More than 20 cards in the latest pure-visualize message were truncated");
            var chunk = Json(await service.ArtifactAsync(Json(new { threadId = thread, artifactId = CardId(paths[^1]) }), default));
            Check(Convert.FromBase64String(CodexJson.Text(chunk, "content")).SequenceEqual(File.ReadAllBytes(paths[^1])), "Latest artifact bytes changed");
            try
            {
                await service.ArtifactAsync(Json(new { threadId = "22222222-2222-4222-8222-222222222222", artifactId = CardId(paths[^1]) }), default);
                throw new Exception("Cross-thread artifact read accepted");
            }
            catch (WorkshopException error) when (error.Code == "codex_artifact_missing") { }
        }
        await using (var restarted = new CodeWorkshop(Path.Combine(directory, "artifact-restart"), code, directory, start))
        {
            var head = Json(await restarted.HistoryAsync(Json(new { threadId = thread }), default));
            Validate(head, "entries");
            Check(head.GetProperty("artifacts").EnumerateArray().Any(file => CodexJson.Text(file, "path") == paths[^1]), "Reconnect lost the latest card");
            var old = Json(await restarted.ArtifactAsync(Json(new { threadId = thread, artifactId = CardId(paths[0]) }), default));
            Check(Convert.FromBase64String(CodexJson.Text(old, "content")).SequenceEqual(File.ReadAllBytes(paths[0])), "Cold artifact.read could not discover an old history page");
            items.Clear();
            items.Add(new { id = "relative-change", type = "fileChange", changes = new[] {
                new { path = Path.GetRelativePath(project, paths[0]), diff = "+<div>changed</div>" }
            } });
            Save();
            var changed = Json(await restarted.HistoryAsync(Json(new { threadId = thread }), default));
            Check(changed.GetProperty("artifacts").GetArrayLength() == 1 &&
                CodexJson.Text(changed.GetProperty("artifacts")[0], "path") == paths[0],
                "Page association lost relative file-change paths or matched another same-named file");
        }
        // Durable operation events use byte cursors, including after restart.
        var operation = Guid.NewGuid().ToString("D");
        File.WriteAllBytes(Path.Combine(storage, operation + ".json"), JsonSerializer.SerializeToUtf8Bytes(new WorkshopJob {
            Id = operation, ThreadId = thread, Cwd = project, State = "completed", Submitted = true, SessionName = new string('n', 25000)
        }, WorkshopProtocol.Json));
        var events = paths.Select((path, index) => new WorkshopEvent("item", "event-" + index,
            Reference(path) + (index % 3 == 0 ? new string('验', 2300) : ""), "assistant")).ToArray();
        File.WriteAllText(Path.Combine(storage, operation + ".jsonl"),
            string.Join("\n", events.Select(entry => JsonSerializer.Serialize(entry, WorkshopProtocol.Json))) + "\n", new UTF8Encoding(false));
        await using (var incremental = new CodeWorkshop(storage, code, directory, start))
        {
            long cursor = 0;
            var ids = new List<string>();
            bool more;
            do
            {
                var page = Json(await incremental.OperationAsync(Json(new { operationId = operation, cursor }), default));
                Validate(page, "events");
                ids.AddRange(page.GetProperty("events").EnumerateArray().Select(entry => CodexJson.Text(entry, "id")));
                var next = page.GetProperty("cursor").GetInt64();
                Check(next > cursor, "Operation pagination stalled after budgeting artifacts");
                cursor = next; more = page.GetProperty("hasMore").GetBoolean();
            } while (more);
            Check(ids.SequenceEqual(events.Select(entry => entry.Id)), "Incremental artifact paging lost or duplicated events");
        }
        Console.WriteLine("PASS: 101 artifacts, warm/cold history, 26-card message, exact page association, byte budgets/cursors, incremental/reconnect discovery and read boundaries");
    }
}
