using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Kage.Core;

internal static class AgentSshChecks
{
    private const string Pin = "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
    private static AgentSshLogin Login(int port = 22, string fingerprint = Pin) => new()
    { Host = "127.0.0.1", Port = port, Username = "fixture-user", Password = "fixture-password", Fingerprint = fingerprint, Columns = 80, Rows = 24 };

    internal static async Task RunAsync()
    {
        var good = Login();
        if (!good.IsValid) throw new Exception("Valid SSH connection rejected");
        foreach (var bad in new[] { good with { Host = "" }, good with { Host = "bad/host" }, good with { Port = 0 },
            good with { Port = 65536 }, good with { Username = "user\nname" }, good with { Password = "" },
            good with { Fingerprint = Pin + "=" }, good with { Authentication = "unknown" }, good with { Rows = 1 },
            good with { Authentication = "privateKey", PrivateKeyPath = "" } })
            if (bad.IsValid) throw new Exception("Malformed SSH connection accepted");
        if (!(good with { Authentication = "privateKey", Password = "", PrivateKeyPath = "~/.ssh/id_ed25519" }).IsValid)
            throw new Exception("Device private-key authentication rejected");
        if (!Path.IsPathFullyQualified(AgentSshLogin.KeyPath("~/.ssh/id_ed25519"))) throw new Exception("Device key path not resolved");
        var metadata = Encoding.UTF8.GetBytes("{\"serverVersion\":\"0.12.0\",\"minimumAgentVersion\":\"1.6.10\",\"terminalTransportProtocol\":\"2\"}");
        if (ServerCompatibility.InstallationWarningFor(metadata, "1.7.0") is not null ||
            ServerCompatibility.InstallationWarningFor(Encoding.UTF8.GetBytes("{\"serverVersion\":\"0.11.2\",\"minimumAgentVersion\":\"1.6.10\"}"), "1.7.0") is null)
            throw new Exception("Candidate installation did not verify the terminal transport");
        await using var first = new StreamProbe("one");
        await using var second = new StreamProbe("two");
        if (first.Tunnel.TryWrite(3, [1]) || first.Tunnel.TryWrite(2, new byte[AgentSshTunnel.MaxFrame + 1]))
            throw new Exception("Invalid terminal transport frame accepted");
        second.Tunnel.TryWrite(1, Encoding.UTF8.GetBytes("not-json"));
        await second.WaitAsync(() => second.HasText("ssh_failed") && second.Closed);
        if (!first.Tunnel.TryWrite(1, Encoding.UTF8.GetBytes("{}"))) throw new Exception("Another session was closed");
        await first.WaitAsync(() => first.HasText("ssh_invalid_login") && first.Closed);
        await PowerShellAsync();
        Console.WriteLine("PASS: SSH settings, device key paths, candidate transport checks and independent terminal lifetimes.");
    }

    private static async Task PowerShellAsync()
    {
        static byte[] Request() => JsonSerializer.SerializeToUtf8Bytes(new { shell = "powershell", columns = 100, rows = 32 });
        await using var denied = new StreamProbe("native");
        denied.Tunnel.TryWrite(1, Request());
        await denied.WaitAsync(() => denied.HasText("powershell_denied") && denied.Closed);
        await using var bad = new StreamProbe("invalid", true);
        bad.Tunnel.TryWrite(1, JsonSerializer.SerializeToUtf8Bytes(new { shell = "powershell", columns = 80, rows = 25, command = "exit" }));
        await bad.WaitAsync(() => bad.HasText("powershell_denied") && bad.Closed);
        await using var local = new StreamProbe("local", true);
        local.Tunnel.TryWrite(1, Request());
        await local.WaitAsync(() => local.HasText("powershell_ready") && local.Output.Contains("PS "));
        local.Tunnel.TryWrite(1, JsonSerializer.SerializeToUtf8Bytes(new { columns = 112, rows = 34 }));
        local.Tunnel.TryWrite(2, Encoding.UTF8.GetBytes("Write-Output ('Kage' + (21 * 2) + '-' + [Console]::WindowWidth)\r"));
        await local.WaitAsync(() => local.Output.Contains("Kage42-112"));
        local.Tunnel.TryWrite(2, Encoding.UTF8.GetBytes("exit\r"));
        await local.WaitAsync(() => local.HasText("powershell_ended") && local.Closed);
        await using var active = new StreamProbe("disconnect", true);
        active.Tunnel.TryWrite(1, Request());
        await active.WaitAsync(() => active.HasText("powershell_ready"));
        await active.DisposeAsync().AsTask().WaitAsync(TimeSpan.FromSeconds(5));
        Console.WriteLine("PASS: PowerShell web-admin boundary, interactive ConPTY, resize, exit and disconnect.");
    }

    internal static async Task RunFixtureAsync(string executable)
    {
        await RunAsync();
        var profile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var registryPath = Path.Combine(profile, ".codex", "server.json");
        FileStream? registryLock = File.Exists(registryPath) ? File.Open(registryPath + ".lock", FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None) : null;
        using var fixture = new Process { StartInfo = new ProcessStartInfo(executable)
        { UseShellExecute = false, CreateNoWindow = true, WindowStyle = ProcessWindowStyle.Hidden,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true } };
        fixture.StartInfo.ArgumentList.Add(Path.GetDirectoryName(Path.GetFullPath(executable))!);
        fixture.Start();
        try
        {
            var header = await fixture.StandardOutput.ReadLineAsync().WaitAsync(TimeSpan.FromSeconds(10)) ?? throw new Exception("SSH fixture did not start");
            using var info = JsonDocument.Parse(header);
            var port = info.RootElement.GetProperty("port").GetInt32();
            var pin = info.RootElement.GetProperty("fingerprint").GetString()!;
            var keyPath = info.RootElement.GetProperty("keyPath").GetString()!;
            if (File.Exists(registryPath))
            {
                using var registry = JsonDocument.Parse(File.ReadAllText(registryPath));
                if (registry.RootElement.GetProperty("services").EnumerateArray().Any(s => s.GetProperty("port").GetInt32() == port))
                    throw new Exception("Fixture used a reserved service port");
            }
            registryLock?.Dispose(); registryLock = null;
            async Task<int> PasswordCalls()
            {
                await fixture.StandardInput.WriteLineAsync("stats"); await fixture.StandardInput.FlushAsync();
                using var stats = JsonDocument.Parse((await fixture.StandardOutput.ReadLineAsync().WaitAsync(TimeSpan.FromSeconds(5)))!);
                return stats.RootElement.GetProperty("passwordCalls").GetInt32();
            }
            await AgentLanChecks.CheckTerminalFixtureAsync(Login(port, pin));
            await AgentLanChecks.CheckTerminalFixtureAsync(Login(port, pin) with
                { Authentication = "privateKey", Password = "", PrivateKeyPath = keyPath });
            var before = await PasswordCalls();
            await using (var discovery = new StreamProbe("discovery"))
            {
                discovery.Start(Login(port, ""));
                await discovery.WaitAsync(() => discovery.Texts.Any(t => t.Contains("ssh_host_key", StringComparison.Ordinal)) && discovery.Closed);
                if (await PasswordCalls() != before) throw new Exception("SSH authenticated before host-key confirmation");
            }
            await using (var mismatch = new StreamProbe("mismatch"))
            {
                mismatch.Start(Login(port));
                await mismatch.WaitAsync(() => mismatch.HasText("ssh_host_key_mismatch") && mismatch.Closed);
                if (await PasswordCalls() != before) throw new Exception("SSH password sent to a mismatched host");
            }
            await using var one = new StreamProbe("live-one");
            await using var two = new StreamProbe("live-two");
            one.Start(Login(port, pin)); two.Start(Login(port, pin));
            await one.WaitAsync(() => one.HasText("ssh_ready") && one.Output.Contains("fixture$ ", StringComparison.Ordinal));
            await two.WaitAsync(() => two.HasText("ssh_ready"));
            one.Tunnel.TryWrite(2, Encoding.UTF8.GetBytes("one-session\r")); two.Tunnel.TryWrite(2, Encoding.UTF8.GetBytes("two-session\r"));
            await one.WaitAsync(() => one.Output.Contains("one-session", StringComparison.Ordinal));
            await two.WaitAsync(() => two.Output.Contains("two-session", StringComparison.Ordinal));
            if (one.Output.Contains("two-session", StringComparison.Ordinal) || two.Output.Contains("one-session", StringComparison.Ordinal))
                throw new Exception("SSH session output crossed stream boundaries");
            await one.DisposeAsync();
            two.Tunnel.TryWrite(2, Encoding.UTF8.GetBytes("still-alive\r"));
            await two.WaitAsync(() => two.Output.Contains("still-alive", StringComparison.Ordinal));
            await using (var key = new StreamProbe("private-key"))
            {
                key.Start(Login(port, pin) with { Authentication = "privateKey", Password = "", PrivateKeyPath = keyPath });
                await key.WaitAsync(() => key.HasText("ssh_ready") && key.Output.Contains("fixture$ ", StringComparison.Ordinal));
                if (key.Output.Contains("PRIVATE KEY", StringComparison.Ordinal)) throw new Exception("Device private key reached terminal output");
            }
            await using (var probe = new StreamProbe("probe"))
            {
                probe.Start(Login(port, pin) with { Probe = true });
                await probe.WaitAsync(() => probe.HasText("ssh_tested") && probe.Closed);
                if (probe.Output.Length > 0) throw new Exception("Connection test opened a shell");
            }
            Console.WriteLine("PASS: real SSH host-key-before-auth, wrong-key refusal, password/device-key login, concurrent shells, isolated close and shell-free probes.");
        }
        finally
        {
            registryLock?.Dispose();
            try { await fixture.StandardInput.WriteLineAsync("exit"); await fixture.StandardInput.FlushAsync(); }
            catch (IOException) { }
            if (!fixture.WaitForExit(3000)) fixture.Kill(entireProcessTree: true);
        }
    }

    private sealed class StreamProbe : IAsyncDisposable
    {
        internal AgentSshTunnel Tunnel { get; }
        private readonly ConcurrentQueue<(int Kind, byte[] Data)> frames = new();
        private volatile bool closed;
        internal bool Closed => closed;
        internal string[] Texts => frames.Where(f => f.Kind == 1).Select(f => Encoding.UTF8.GetString(f.Data)).ToArray();
        internal string Output => string.Concat(frames.Where(f => f.Kind == 2).Select(f => Encoding.UTF8.GetString(f.Data)));
        internal bool HasText(string value) => Texts.Contains(value);
        internal StreamProbe(string id, bool webAdmin = false)
        {
            Tunnel = new AgentSshTunnel(id, (frame, _) =>
            {
                var data = JsonSerializer.SerializeToElement(frame, AgentConnection.Json);
                if (data.GetProperty("id").GetString() != id) throw new Exception("Terminal stream ID changed");
                if (data.GetProperty("type").GetString() == "ssh_closed") closed = true;
                else frames.Enqueue((data.GetProperty("kind").GetInt32(), data.GetProperty("data").GetBytesFromBase64()));
                return Task.CompletedTask;
            }, CancellationToken.None, webAdmin);
        }
        internal void Start(AgentSshLogin login) { if (!Tunnel.TryWrite(1, JsonSerializer.SerializeToUtf8Bytes(login, AgentConnection.Json))) throw new Exception("Login could not be queued"); }
        internal async Task WaitAsync(Func<bool> condition)
        {
            var deadline = DateTime.UtcNow.AddSeconds(20);
            while (!condition()) { if (DateTime.UtcNow > deadline) throw new TimeoutException("SSH fixture condition not reached; statuses=" + string.Join(',', Texts)); await Task.Delay(20); }
        }
        public ValueTask DisposeAsync() => Tunnel.DisposeAsync();
    }
}
