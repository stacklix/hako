using System;
using System.IO;
using System.Threading.Tasks;
using Kage.Core;

namespace Kage.Platform;

internal sealed class WorkshopService : IAsyncDisposable
{
    internal WorkshopDispatcher Dispatcher { get; }
    internal WorkshopPairing Pairing { get; }
    internal int Port => local is { IsListening: true } server ? server.Port : 0;
    internal bool Recovering => local is { IsListening: false };
    private readonly string directory;
    private readonly string identityFile;
    private string? computerId;
    private WorkshopLocalServer? local;
    private readonly string instanceId;
    private readonly WorkshopPushService push;
    internal string? ConfigurationError { get; set; }
    internal WorkshopService(string dataDirectory, CodexUsage? usage = null, bool prewarmWorkers = false)
    {
        directory = dataDirectory;
        Pairing = new WorkshopPairing(directory);
        Directory.CreateDirectory(directory);
        var instanceFile = Path.Combine(directory, "workshop-instance-id.txt");
        if (!File.Exists(instanceFile)) File.WriteAllText(instanceFile, Guid.NewGuid().ToString("D"));
        instanceId = File.ReadAllText(instanceFile).Trim();
        if (!Guid.TryParseExact(instanceId, "D", out _)) throw new InvalidDataException("Invalid Workshop instance identity.");
        identityFile = Path.Combine(directory, "workshop-computer-id.txt");
        if (File.Exists(identityFile)) computerId = File.ReadAllText(identityFile).Trim();
        Dispatcher = new WorkshopDispatcher(directory, prewarmWorkers: prewarmWorkers, usage: usage);
        push = new WorkshopPushService(directory, Dispatcher, instanceId);
        Dispatcher.DirectCall = push.CallAsync;
    }
    internal object Status => new { connectionState = local is null ? "disconnected" : Recovering ? "recovering" : "listening", computerId = instanceId, direct = DirectStatus, error = ConfigurationError };
    internal object DirectStatus => new { listening = local?.IsListening == true, port = local?.Port ?? 0 };
    internal WorkshopRegistration Registration => WorkshopRegistration.Snapshot(Port);
    internal async Task ConfigureLocalAsync(int port)
    {
        if (port is < 0 or > 65535) throw new ArgumentException("代码工坊直连端口无效。");
        if ((local?.Port ?? 0) == port && !Recovering) { ConfigurationError = null; return; }
        Pairing.Cancel();
        if (local != null) { await local.DisposeAsync(); local = null; }
        if (port != 0) local = new WorkshopLocalServer(Dispatcher, port, () => instanceId, directory, pairing: Pairing, legacyComputerId: computerId, profileDirectory: directory,
            browserOrigin: () => {
                var settings = new AgentSettingsStore(directory).Load();
                return (Uri.TryCreate(settings.Url, UriKind.Absolute, out var url) && url.Scheme == "https"
                    ? url.GetLeftPart(UriPartial.Authority) : "") + "\n" + settings.WorkshopOrigins;
            });
        ConfigurationError = null;
    }
    public async ValueTask DisposeAsync()
    {
        if (local != null) await local.DisposeAsync();
        await push.DisposeAsync();
        await Dispatcher.DisposeAsync();
    }
}
