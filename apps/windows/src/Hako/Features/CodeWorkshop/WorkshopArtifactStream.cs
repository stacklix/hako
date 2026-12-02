using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;

namespace Hako.Platform;

// Keep only a bounded suffix of active messages. Newly resolved paths are
// attached to the completing delta in the durable log, so arbitrary cursors,
// retries and Agent restarts do not depend on this in-memory accumulator.
internal sealed class WorkshopArtifactStream
{
    private sealed class Message
    {
        public string Text = "";
        public HashSet<string> Paths { get; } = new(StringComparer.OrdinalIgnoreCase);
    }
    private readonly Dictionary<string, Message> messages = new();
    private static readonly Regex ending = new(@"\.html?(?=[\s<>""|'`\)\]\}])", RegexOptions.IgnoreCase);
    internal const int MaximumText = 32768;
    internal const int MaximumMessages = 16;

    public static bool NeedsDiscovery(string text, string delta)
    {
        // Ordinary token deltas should not repeatedly scan a long reply or
        // stat files already mentioned. Include overlap for a split extension.
        var boundary = Math.Max(0, text.Length - delta.Length - 5);
        return delta.Contains('') || ending.IsMatch(text, boundary);
    }

    public string Append(string id, string delta)
    {
        if (!messages.TryGetValue(id, out var message))
        {
            if (messages.Count >= MaximumMessages) messages.Remove(messages.Keys.First());
            messages[id] = message = new();
        }
        message.Text += delta;
        if (message.Text.Length > MaximumText) message.Text = message.Text[^MaximumText..];
        return message.Text;
    }

    public string[] NewPaths(string id, WorkshopArtifact[] files)
    {
        if (!messages.TryGetValue(id, out var message)) return [];
        // Bound identities too; the current response budget independently
        // limits how many complete references can be delivered in a page.
        if (message.Paths.Count >= 256) return [];
        return files.Where(file => message.Paths.Count < 256 && message.Paths.Add(file.Path))
            .Select(file => file.Path).ToArray();
    }

    public void Complete(string id) => messages.Remove(id);
    public void Clear() => messages.Clear();
}
