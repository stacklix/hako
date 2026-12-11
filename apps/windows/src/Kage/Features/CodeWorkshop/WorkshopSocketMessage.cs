using System;
using System.IO;
using System.Net.WebSockets;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Kage.Platform;

internal static class WorkshopSocketMessage
{
    internal static async Task<JsonDocument> ReadAsync(WebSocket socket, CancellationToken token)
    {
        using var bytes = new MemoryStream();
        var buffer = new byte[4096];
        while (true)
        {
            var frame = await socket.ReceiveAsync(buffer, token);
            if (frame.MessageType != WebSocketMessageType.Text) throw new IOException("Invalid workshop frame.");
            if (bytes.Length + frame.Count > 17 * 1024) throw new InvalidDataException("Workshop frame too large.");
            bytes.Write(buffer, 0, frame.Count);
            if (frame.EndOfMessage) return JsonDocument.Parse(bytes.ToArray());
        }
    }
}
