using System;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Hako.Platform;

internal sealed record WorkshopInputPrediction(string SourceTurnId, string Text);

internal sealed partial class CodeWorkshop
{
    private readonly SemaphoreSlim titleGate = new(1, 1);
    // thread/sample samples the loaded context without adding a user turn. Do
    // not use turn/start: a suggestion must never become an actionable message.
    private const string PredictionPrompt = "Predict the user's most likely next message based on this conversation. " +
        "Return only one short message in the user's language, at most 100 characters, without quotes, explanation, or formatting. " +
        "Do not answer or perform the suggested task. If no useful next message is apparent, return an empty string.";

    private const string TitlePredictionPrompt = "Create a concise title summarizing the user's task in this conversation, " +
        "in the user's language, at most 60 characters. Also predict the user's most likely next message, at most 100 characters, " +
        "or an empty string if none is useful. Return only a JSON object with string fields title and nextMessage. " +
        "Do not answer or perform any task. Do not include Markdown or explanations.";

    // Called under gate, after the real turn has finished and its worker has
    // been retained. Sampling never delays completion or reserves a worker.
    private void StartPrediction(WorkshopJob job, CodexAppServer server)
    {
        if (job.State != "completed" || job.IsCompaction || job.ThreadId is null || job.TurnId is null ||
            job.ParentThreadId is not null || SidechatRoot(job.ThreadId) is not null ||
            jobs.Values.Any(value => value.Id != job.Id && value.ThreadId == job.ThreadId &&
                (value.Active || value.State == "queued"))) return;
        var naming = jobs.Values.FirstOrDefault(value => value.ThreadId == job.ThreadId && value.AutomaticTitle);
        var cancel = CancellationTokenSource.CreateLinkedTokenSource(stopping.Token);
        cancel.CancelAfter(TimeSpan.FromSeconds(20));
        job.PredictionStop = cancel;
        job.PredictionPending = true;
        job.PredictionWork = Task.Run(async () =>
        {
            WorkshopInputPrediction? prediction = null;
            try
            {
                var result = await server.RequestAsync("thread/sample", new {
                    threadId = job.ThreadId, expectedTurnId = job.TurnId, prompt = naming is null ? PredictionPrompt : TitlePredictionPrompt,
                    disableMcp = true, turnTrigger = "composer_prediction"
                }, cancel.Token);
                if (naming is null) prediction = ReadPrediction(result, job.TurnId);
                else
                {
                    var suggestion = ReadTitlePrediction(result, job.TurnId);
                    prediction = suggestion.Prediction;
                    if (suggestion.Title is { } title)
                        await ApplyGeneratedTitleAsync(job, naming, title, server, cancel.Token);
                }
            }
            catch (Exception error) when (error is not OutOfMemoryException)
            { queryLog.Write("thread/sample", 0, 0, error.GetType().Name); }
            finally
            {
                lock (gate)
                {
                    if (job.PredictionStop == cancel)
                    {
                        job.PredictionStop = null;
                        job.PredictionPending = false;
                        if (!cancel.IsCancellationRequested && job.State == "completed" &&
                            CurrentJob(RootJob(job)).Id == job.Id) job.Prediction = prediction;
                        Persist(job);
                    }
                }
                cancel.Dispose();
            }
        });
    }

    internal static WorkshopInputPrediction? ReadPrediction(JsonElement result, string sourceTurnId)
    {
        var text = CodexJson.Text(result, "text").Trim();
        return CodexJson.Text(result, "sourceTurnId") == sourceTurnId && text.Length is > 0 and <= 200 &&
            !text.Contains('\n') && !text.Contains('\r') ? new(sourceTurnId, text) : null;
    }

    internal static (string? Title, WorkshopInputPrediction? Prediction) ReadTitlePrediction(JsonElement result, string sourceTurnId)
    {
        if (CodexJson.Text(result, "sourceTurnId") != sourceTurnId) return default;
        var text = CodexJson.Text(result, "text");
        if (text.Length > 4096) return default;
        try
        {
            using var document = JsonDocument.Parse(text);
            var title = CodexJson.Text(document.RootElement, "title").Trim();
            var next = CodexJson.Text(document.RootElement, "nextMessage").Trim();
            return (title.Length is > 0 and <= 60 && !title.Any(char.IsControl) ? title : null,
                next.Length is > 0 and <= 200 && !next.Any(char.IsControl) ? new(sourceTurnId, next) : null);
        }
        catch (JsonException) { return default; }
    }

    private async Task ApplyGeneratedTitleAsync(WorkshopJob current, WorkshopJob naming, string title, CodexAppServer server, CancellationToken token)
    {
        // Serialize with manual renames: whichever completes last must respect
        // the explicit name. Sampling itself never holds this lock.
        await titleGate.WaitAsync(token);
        try
        {
            lock (gate)
            {
                if (!naming.AutomaticTitle || current.State != "completed" || token.IsCancellationRequested) return;
            }
            var reply = await server.RequestAsync("thread/read", new { threadId = current.ThreadId }, token);
            var existing = CodexJson.Text(CodexJson.Field(reply, "thread"), "name").Trim();
            // An explicit title from another client also wins.
            if (existing.Length == 0)
                await server.RequestAsync("thread/name/set", new { threadId = current.ThreadId, name = title }, token);
            else title = existing;
            lock (gate)
            {
                foreach (var value in jobs.Values.Where(value => value.ThreadId == current.ThreadId))
                { value.AutomaticTitle = false; value.SessionName = title; Persist(value); }
                catalogPages.Clear();
                historyPages.Clear();
            }
        }
        finally { titleGate.Release(); }
    }

    private void CancelPredictions(string? threadId)
    {
        if (threadId is null) return;
        lock (gate)
        {
            foreach (var job in jobs.Values.Where(value => value.ThreadId == threadId))
            {
                job.PredictionStop?.Cancel();
                job.Prediction = null;
                job.PredictionPending = false;
            }
        }
    }
}
