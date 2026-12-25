using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Kage.Platform;

internal sealed partial class WorkshopLocalServer
{
    // Origin was checked before dispatch. Native requests never gain CORS access.
    private static string BrowserCors(Dictionary<string, string> headers) => headers.TryGetValue("Origin", out var origin)
        ? "Access-Control-Allow-Origin: " + origin + "\r\nVary: Origin\r\nAccess-Control-Expose-Headers: ETag\r\n" : "";

    private async Task ServeBrowserAsync(NetworkStream stream, string method, string path, Dictionary<string, string> headers,
        WorkshopPairing.Access? access, CancellationToken token, WorkshopLocalConnectionLog.Connection trace)
    {
        async Task Reply(int status, object value)
        {
            var bytes = JsonSerializer.SerializeToUtf8Bytes(value, WorkshopProtocol.Json);
            var head = $"HTTP/1.1 {status} {(status == 200 ? "OK" : "Bad Request")}\r\nContent-Type: application/json\r\nContent-Length: {bytes.Length}\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n" + BrowserCors(headers) + "\r\n";
            await stream.WriteAsync(Encoding.ASCII.GetBytes(head), token);
            await stream.WriteAsync(bytes, token);
            trace.Status = status; trace.Write("http_completed");
        }
        if (method != "POST" || !headers.ContainsKey("Origin") || headers.ContainsKey("Transfer-Encoding") ||
            !headers.TryGetValue("Content-Type", out var mime) || !mime.Equals("application/json", StringComparison.OrdinalIgnoreCase) ||
            !headers.TryGetValue("Content-Length", out var lengthText) || !int.TryParse(lengthText, NumberStyles.None, CultureInfo.InvariantCulture, out var length) || length is < 2 or > 16384)
        { await Reply(400, new { error = new WorkshopError("invalid_browser_request", "网页工坊需要有效的 JSON 请求。") }); return; }
        if (headers.TryGetValue("X-Workshop-Computer-Id", out var expected) && expected != (computerId() ?? localId))
        { await Reply(409, new { error = new WorkshopError("computer_changed", "工坊地址对应的电脑已改变，请重新保存连接。") }); return; }
        var bytes = new byte[length];
        using (var reading = CancellationTokenSource.CreateLinkedTokenSource(token))
        {
            reading.CancelAfter(TimeSpan.FromSeconds(15));
            await stream.ReadExactlyAsync(bytes, reading.Token);
        }
        if (pairing != null && !string.Equals(headers.GetValueOrDefault("X-Content-SHA256"),
            Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(bytes)), StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("Invalid workshop body digest.");
        using var request = JsonDocument.Parse(bytes);
        var data = request.RootElement;
        if (path.EndsWith("/events", StringComparison.Ordinal))
        {
            if (data.TryGetProperty("notifications", out var notifications) && notifications.ValueKind == JsonValueKind.True)
            {
                CodexJson.Keys(data, "notifications");
                await ServeBrowserEventsAsync(stream, data, headers, token, trace, notifications: true);
                return;
            }
            CodexJson.Keys(data, "operationId", "cursor");
            if (!Guid.TryParseExact(CodexJson.Text(data, "operationId"), "D", out _) || !data.TryGetProperty("cursor", out var cursor) || !cursor.TryGetInt64(out var offset) || offset < 0)
            { await Reply(400, new { error = new WorkshopError("invalid_subscription", "工坊订阅无效。") }); return; }
            await ServeBrowserEventsAsync(stream, data, headers, token, trace);
            return;
        }
        CodexJson.Keys(data, "id", "method", "params", "userInitiated");
        var id = CodexJson.Text(data, "id");
        if (id.Length is 0 or > 80 || !data.TryGetProperty("params", out var parameters) || parameters.ValueKind != JsonValueKind.Object)
        { await Reply(400, new { error = new WorkshopError("invalid_request", "工坊请求无效。") }); return; }
        try
        {
            var command = CodexJson.Text(data, "method");
            if (command is "turn.start" or "message.queue" or "thread.compact")
            {
                var fields = new Dictionary<string, JsonElement>();
                foreach (var field in parameters.EnumerateObject()) fields[field.Name] = field.Value;
                fields["notificationChannel"] = JsonSerializer.SerializeToElement("browser");
                parameters = JsonSerializer.SerializeToElement(fields);
            }
            if (command == "notifications.acknowledge")
            {
                CodexJson.Keys(parameters, "operationId", "questionId");
                var operationId = CodexJson.Required(parameters, "operationId", 36);
                if (!Guid.TryParseExact(operationId, "D", out _)) throw CodexJson.Invalid();
                var questionId = CodexJson.Text(parameters, "questionId");
                if (questionId.Length > 200) throw CodexJson.Invalid();
                await dispatcher.AcknowledgeTerminalAsync("browser", operationId, questionId, token);
                await Reply(200, new { kind = "result", id, result = new { } });
                return;
            }
            // Only an explicit action in the authenticated request body counts as usage.
            if (access != null && data.TryGetProperty("userInitiated", out var action) && action.ValueKind == JsonValueKind.True)
                pairing!.RecordBrowserAction(access, headers);
            object? result = command == "connection.open"
                ? new { protocol = WorkshopProtocol.Name, computerId = computerId() ?? localId }
                : await dispatcher.CallAsync(command, parameters, token);
            await Reply(200, new { kind = "result", id, result });
        }
        catch (Exception error) when (error is not OperationCanceledException and not OutOfMemoryException)
        { await Reply(200, new { kind = "failure", id, error = WorkshopProtocol.Failure(error) }); }
    }

    private async Task ServeBrowserEventsAsync(NetworkStream stream, JsonElement parameters, Dictionary<string, string> headers,
        CancellationToken token, WorkshopLocalConnectionLog.Connection trace, bool notifications = false)
    {
        var head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n" + BrowserCors(headers) + "\r\n";
        await stream.WriteAsync(Encoding.ASCII.GetBytes(head), token);
        trace.Status = 200; trace.Write("browser_events_ready");
        using var lifetime = CancellationTokenSource.CreateLinkedTokenSource(token);
        using var writing = new SemaphoreSlim(1, 1);
        async Task Chunk(string value)
        {
            var chunk = Encoding.UTF8.GetBytes(value);
            if (chunk.Length > 256 * 1024) throw new InvalidDataException("Browser event is too large.");
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
            timeout.CancelAfter(TimeSpan.FromSeconds(10));
            await writing.WaitAsync(timeout.Token);
            try
            {
                await stream.WriteAsync(Encoding.ASCII.GetBytes(chunk.Length.ToString("X", CultureInfo.InvariantCulture) + "\r\n"), timeout.Token);
                await stream.WriteAsync(chunk, timeout.Token);
                await stream.WriteAsync("\r\n"u8.ToArray(), timeout.Token);
            }
            finally { writing.Release(); }
        }
        async Task Heartbeats()
        {
            using var timer = new PeriodicTimer(TimeSpan.FromSeconds(15));
            while (await timer.WaitForNextTickAsync(lifetime.Token)) await Chunk(": keepalive\n\n");
        }
        async Task Events()
        {
            try {
                if (notifications)
                    await dispatcher.WatchTerminalsAsync("browser", notice => Chunk("data: " + JsonSerializer.Serialize(new {
                        kind = "event", result = new { operationId = notice.OperationId, notice }
                    }, WorkshopProtocol.Json) + "\n\n"), lifetime.Token);
                else
                    await dispatcher.WatchAsync(parameters, page => Chunk("data: " + JsonSerializer.Serialize(new { kind = "event", result = page }, WorkshopProtocol.Json) + "\n\n"), lifetime.Token);
            }
            catch (Exception error) when (error is not OperationCanceledException and not OutOfMemoryException)
            { await Chunk("data: " + JsonSerializer.Serialize(new { kind = "failure", error = WorkshopProtocol.Failure(error) }, WorkshopProtocol.Json) + "\n\n"); }
        }
        await Chunk(": connected\n\n");
        var heartbeat = Heartbeats();
        var events = Events();
        async Task Disconnected()
        {
            var one = new byte[1];
            _ = await stream.ReadAsync(one, lifetime.Token);
        }
        var disconnected = Disconnected();
        try { await await Task.WhenAny(events, heartbeat, disconnected); }
        finally
        {
            await lifetime.CancelAsync();
            try { await Task.WhenAll(events, heartbeat, disconnected); } catch (OperationCanceledException) { }
        }
    }
}
