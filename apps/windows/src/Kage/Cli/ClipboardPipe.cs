using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace Kage.Core;

// Runs in the invoking CLI process: clipboard input must never enter the Agent
// control pipe, configuration, logs or the normal command response formatter.
internal static class ClipboardPipe
{
    internal static async Task<CommandReply> CopyAsync(AgentCommand request, Stream input, Stream output,
        bool inputRedirected, CancellationToken token = default)
    {
        if (!inputRedirected)
            return CommandReply.Failure(2, "pipe_required", "请通过管道传入文本，例如 echo hello | Kage.exe pbcopy。");
        Encoding encoding;
        try
        {
            Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
            encoding = Encoding.GetEncoding(request.Options.GetValueOrDefault("encoding", "utf-8"),
                EncoderFallback.ExceptionFallback, DecoderFallback.ExceptionFallback);
        }
        catch (ArgumentException)
        { return CommandReply.Failure(2, "invalid_encoding", "输入编码无效，请通过 --encoding 指定编码名称。"); }
        try
        {
            using var buffer = new MemoryStream();
            await input.CopyToAsync(buffer, token);
            var text = encoding.GetString(buffer.GetBuffer(), 0, checked((int)buffer.Length));
            if (request.Options.ContainsKey("trim")) text = text.Trim();
            var bytes = Encoding.UTF8.GetBytes(text);
            var sequence = Encoding.ASCII.GetBytes("\u001b]52;c;" + Convert.ToBase64String(bytes) + "\u0007");
            await output.WriteAsync(sequence, token);
            await output.FlushAsync(token);
            return CommandReply.Success(new { bytes = bytes.Length }, "");
        }
        catch (DecoderFallbackException)
        { return CommandReply.Failure(1, "invalid_text", "无法按指定编码读取输入，请用 --encoding 指定源文本编码。"); }
        catch (IOException)
        { return CommandReply.Failure(1, "clipboard_io_failed", "无法读取管道或向终端发送剪贴板指令。"); }
    }
}
