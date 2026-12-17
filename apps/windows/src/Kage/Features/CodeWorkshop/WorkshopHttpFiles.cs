using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Kage.Platform;

internal sealed partial class WorkshopLocalServer
{
    private async Task ServeFileAsync(NetworkStream stream, string method, string path, Dictionary<string, string> headers,
        CancellationToken token, WorkshopLocalConnectionLog.Connection trace)
    {
        async Task Reply(int status, string reason, byte[] data, string mime = "application/json", string? revision = null)
        {
            var head = $"HTTP/1.1 {status} {reason}\r\nContent-Type: {mime}\r\nContent-Length: {data.Length}\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n";
            head += BrowserCors(headers);
            if (revision is not null) head += "ETag: \"" + revision + "\"\r\n";
            if (mime.StartsWith("text/html", StringComparison.Ordinal)) head += "Content-Disposition: attachment\r\n";
            await stream.WriteAsync(Encoding.ASCII.GetBytes(head + "\r\n"), token);
            await stream.WriteAsync(data, token);
            trace.Status = status; trace.Write("http_completed");
        }
        async Task Fail(int status, string reason, string code, string message) =>
            await Reply(status, reason, JsonSerializer.SerializeToUtf8Bytes(new { error = new WorkshopError(code, message) }, WorkshopProtocol.Json));

        if (dispatcher is not IWorkshopHttpFiles files)
        { await Fail(404, "Not Found", "unsupported_endpoint", "此服务不提供工坊文件传输。"); return; }
        if (headers.TryGetValue("X-Workshop-Computer-Id", out var expected) && expected != (computerId() ?? localId))
        { await Fail(409, "Conflict", "computer_changed", "工坊地址对应的电脑已改变，请重新选择电脑。"); return; }
        var parts = path.Split('/');
        try
        {
            if (parts.Length == 5 && parts[3] == "images" && Guid.TryParseExact(parts[4], "D", out var id))
            {
                if (method != "PUT") { await Fail(405, "Method Not Allowed", "invalid_method", "图片上传需要 PUT 请求。"); return; }
                if (headers.ContainsKey("Transfer-Encoding") || !headers.TryGetValue("Content-Length", out var text) ||
                    !int.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture, out var length) || length < 4)
                { await Fail(400, "Bad Request", "invalid_body_size", "请提供有效的图片长度。"); return; }
                if (length > 2_000_000) { await Fail(413, "Content Too Large", "codex_image_large", "图片不能超过 2 MB。"); return; }
                if (!headers.TryGetValue("Content-Type", out var mime) || !mime.Equals("image/jpeg", StringComparison.OrdinalIgnoreCase))
                { await Fail(415, "Unsupported Media Type", "codex_image_invalid", "只接受 JPEG 图片。"); return; }
                if (!headers.TryGetValue("X-Content-SHA256", out var digest) || digest.Length != 64 || !System.Linq.Enumerable.All(digest, Uri.IsHexDigit))
                { await Fail(400, "Bad Request", "invalid_digest", "请提供图片 SHA-256。"); return; }
                if (headers.TryGetValue("Expect", out var expectation))
                {
                    if (!expectation.Equals("100-continue", StringComparison.OrdinalIgnoreCase))
                    { await Fail(417, "Expectation Failed", "invalid_expectation", "不支持此上传请求。"); return; }
                    await stream.WriteAsync(Encoding.ASCII.GetBytes("HTTP/1.1 100 Continue\r\n\r\n"), token);
                }
                var image = new byte[length];
                await stream.ReadExactlyAsync(image, token);
                if (pairing != null && !CryptographicOperations.FixedTimeEquals(SHA256.HashData(image), Convert.FromHexString(digest)))
                { await Fail(400, "Bad Request", "invalid_digest", "图片校验失败。"); return; }
                var result = await files.UploadImageAsync(id.ToString("D"), digest, image, token);
                await Reply(200, "OK", JsonSerializer.SerializeToUtf8Bytes(result, WorkshopProtocol.Json));
                return;
            }
            if (parts.Length == 6 && parts[3] == "artifacts" && Guid.TryParseExact(parts[4], "D", out _)
                && parts[5].Length == 24 && System.Linq.Enumerable.All(parts[5], Uri.IsHexDigit))
            {
                if (method != "GET") { await Fail(405, "Method Not Allowed", "invalid_method", "原型读取需要 GET 请求。"); return; }
                if (headers.ContainsKey("Transfer-Encoding") || headers.TryGetValue("Content-Length", out var bodyLength) && bodyLength != "0")
                { await Fail(400, "Bad Request", "invalid_body_size", "原型读取不接受请求正文。"); return; }
                var data = await files.ReadArtifactAsync(parts[4], parts[5], token);
                var revision = Convert.ToHexString(SHA256.HashData(data)).ToLowerInvariant();
                if (headers.TryGetValue("If-None-Match", out var cached) && cached == "\"" + revision + "\"")
                    await Reply(304, "Not Modified", [], revision: revision);
                else await Reply(200, "OK", data, "text/html; charset=utf-8", revision);
                return;
            }
            await Fail(404, "Not Found", "unsupported_endpoint", "工坊文件地址无效。");
        }
        catch (WorkshopException error)
        {
            var status = error.Code switch { "codex_upload_conflict" => 409, "codex_artifact_missing" => 404, "codex_artifact_large" => 413, _ => 400 };
            await Fail(status, status == 409 ? "Conflict" : status == 404 ? "Not Found" : status == 413 ? "Content Too Large" : "Bad Request", error.Code, error.Message);
        }
        catch (FileNotFoundException) { await Fail(404, "Not Found", "codex_artifact_missing", "原型文件已不存在，请刷新会话。"); }
    }
}
