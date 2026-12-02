using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Hako.Core;
using Hako.Platform;

internal static class WorkshopArtifactStreamingChecks
{
    private static JsonElement Json(object? value) => JsonSerializer.SerializeToElement(value, WorkshopProtocol.Json);
    private static void Check(bool condition, string message) { if (!condition) throw new Exception(message); }

    public static async Task RunAsync(string directory, string code, string project, string thread,
        Func<CancellationToken, Task<CodexAppServer>> start)
    {
        var storage = Path.Combine(directory, "stream-state");
        var request = Guid.NewGuid().ToString("D");
        var path = Path.Combine(project, "stream-card.html");
        long continuation = 0;
        string artifactID = "";
        await using (var service = new CodeWorkshop(storage, code, directory, start))
        {
            try
            {
                var catalog = Json(await service.CatalogAsync(Json(new { }), default));
                var application = CodexJson.Text(catalog.GetProperty("applications")[0], "id");
                await service.StartAsync(Json(new { applicationId = application, threadId = thread, requestId = request,
                    message = "Streaming artifact fixture", permission = "auto" }), default);
                var deadline = DateTime.UtcNow.AddSeconds(10);
                while (!File.Exists(Path.Combine(project, ".artifact-stream-ready")) && DateTime.UtcNow < deadline) await Task.Delay(10);
                Check(File.Exists(Path.Combine(project, ".artifact-stream-ready")), "Fixture did not stream a prototype");
                JsonElement first;
                do
                {
                    first = Json(await service.OperationAsync(Json(new { operationId = request, cursor = 0 }), default));
                    if (first.GetProperty("events").GetArrayLength() >= 32) break;
                    await Task.Delay(10);
                } while (DateTime.UtcNow < deadline);
                Check(first.GetProperty("events").GetArrayLength() == 32, "Fixture did not split the reference across event pages");
                Check(first.GetProperty("artifacts").GetArrayLength() == 0, "An incomplete reference rendered a card");
                continuation = first.GetProperty("cursor").GetInt64();
                var page = Json(await service.OperationAsync(Json(new { operationId = request, cursor = continuation }), default));
                Check(CodexJson.Text(page.GetProperty("operation"), "state") == "running", "Card was only tested after turn completion");
                Check(!page.GetProperty("events").EnumerateArray().Any(entry => CodexJson.Text(entry, "kind") == "item"),
                    "A completed assistant message masked streaming discovery");
                var cards = page.GetProperty("artifacts").EnumerateArray().ToArray();
                Check(cards.Length == 1 && CodexJson.Text(cards[0], "path") == path, "Split reference did not produce a live card");
                artifactID = CodexJson.Text(cards[0], "id");
                Check(JsonSerializer.SerializeToUtf8Bytes(page, WorkshopProtocol.Json).Length <= 56 * 1024, "Streaming page exceeded budget");
                var chunk = Json(await service.ArtifactAsync(Json(new { threadId = thread, artifactId = artifactID }), default));
                Check(Encoding.UTF8.GetString(Convert.FromBase64String(CodexJson.Text(chunk, "content"))).Contains("Ready before completion"),
                    "Live card could not be opened");
                var replay = Json(await service.OperationAsync(Json(new { operationId = request, cursor = continuation }), default));
                Check(replay.GetProperty("artifacts").GetArrayLength() == 1, "Retrying the same cursor lost the card");
            }
            finally { File.WriteAllText(Path.Combine(project, ".artifact-stream-finish"), "finish"); }
            var completeBy = DateTime.UtcNow.AddSeconds(5);
            while (DateTime.UtcNow < completeBy)
            {
                var page = Json(await service.OperationAsync(Json(new { operationId = request }), default));
                if (CodexJson.Text(page.GetProperty("operation"), "state") == "completed") break;
                await Task.Delay(10);
            }
        }
        await using (var restarted = new CodeWorkshop(storage, code, directory, start))
        {
            var page = Json(await restarted.OperationAsync(Json(new { operationId = request, cursor = continuation }), default));
            Check(page.GetProperty("artifacts").EnumerateArray().Any(card => CodexJson.Text(card, "id") == artifactID),
                "Persisted streaming card was lost after restart");
        }
        var accumulator = new WorkshopArtifactStream();
        accumulator.Append("a", "left"); accumulator.Append("b", "other");
        Check(accumulator.Append("a", "right") == "leftright", "Messages shared a streaming accumulator");
        Check(accumulator.Append("large", new string('x', 100000)).Length <= WorkshopArtifactStream.MaximumText, "Streaming text grew without bound");
        accumulator.Complete("a");
        Check(accumulator.Append("a", "new") == "new", "Completed message retained its prefix");
        Check(!WorkshopArtifactStream.NeedsDiscovery("plain text", "text"), "Ordinary tokens repeated artifact discovery");
        Check(!WorkshopArtifactStream.NeedsDiscovery("/tmp/demo.html", "l"), "An unfinished filename triggered discovery");
        Check(WorkshopArtifactStream.NeedsDiscovery("/tmp/demo.html)", "l)"), "A split extension delimiter was missed");
        Check(WorkshopArtifactStream.NeedsDiscovery("encoded path", ""), "A visualization ending did not trigger discovery");
        Console.WriteLine("PASS: prototype before completion, split reference across event pages, live preview, cursor replay, restart and bounded message isolation");
    }
}
