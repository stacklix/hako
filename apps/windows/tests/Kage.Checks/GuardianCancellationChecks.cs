using System;
using System.IO;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using Kage.Core;

internal static class GuardianCancellationChecks
{
    internal static async Task RunAsync()
    {
        var profile = Path.Combine(Path.GetTempPath(), "hako-startup-cancel-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(profile);
        var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var key = RSA.Create(2048);
        var starts = 0;
        var connections = 0;
        var hangDisconnect = false;
        var state = "disconnected";
        var settings = new AgentSettings("http://127.0.0.1:1", "fixture", key.ExportPkcs8PrivateKeyPem());
        var connecting = new GuardianConnection(profile, async (_, _) => {
            if (Interlocked.Increment(ref starts) > 1) return 1;
            entered.TrySetResult();
            // Hashing/copying the guardian image is synchronous filesystem work.
            // It can finish after the connect attempt has been cancelled.
            await release.Task;
            throw new IOException("Late startup failure");
        });
        var peer = new LocalRpcServer(LocalRpc.GuardianPipe(profile), async (request, publish, token) => {
            if (request.Kind == "disconnect")
            {
                if (hangDisconnect) await Task.Delay(Timeout.Infinite, token);
                state = "disconnected";
            }
            if (request.Kind == "connect") { Interlocked.Increment(ref connections); state = "connected"; }
            await publish(new GuardianSnapshot(new(state, "fixture"), null, "disconnected", null));
        });
        Task? stop = null;
        try
        {
            await connecting.StartAsync(settings);
            await entered.Task.WaitAsync(TimeSpan.FromSeconds(3));
            stop = connecting.StopAsync();
            await stop.WaitAsync(TimeSpan.FromSeconds(2));
            if (!File.Exists(AgentGuardianControl.FileFor(profile, "connection-paused")))
                throw new Exception("Cancelled startup did not persist disconnect intent");
            await connecting.StartAsync(settings);
            var ready = DateTime.UtcNow.AddSeconds(3);
            while (connecting.Status.State != "connected" && DateTime.UtcNow < ready) await Task.Delay(10);
            if (connecting.Status.State != "connected") throw new Exception("Reconnect waited for cancelled startup");
            release.TrySetResult();
            await Task.Delay(100);
            if (connecting.Status.State != "connected" || connections != 1) throw new Exception("Cancelled startup overwrote or replayed the new connection");
            await connecting.StopAsync();
            hangDisconnect = true;
            using var caller = new CancellationTokenSource(TimeSpan.FromMilliseconds(150));
            try { await connecting.StopAsync(caller.Token).WaitAsync(TimeSpan.FromSeconds(2)); throw new Exception("Cancelled disconnect returned success"); }
            catch (OperationCanceledException) when (caller.IsCancellationRequested) { }
        }
        finally
        {
            release.TrySetResult();
            if (stop is not null) await stop;
            await connecting.DisposeAsync();
            await peer.DisposeAsync();
            Directory.Delete(profile, true);
        }
        Console.WriteLine("PASS: slow startup cancellation, immediate reconnect, stale failure isolation, no connect replay and disconnect caller deadline");
    }
}
