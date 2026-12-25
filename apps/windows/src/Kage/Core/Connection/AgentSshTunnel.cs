using System;
using System.IO;
using System.Collections.Generic;
using System.Linq;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Channels;
using System.Threading.Tasks;
using Renci.SshNet;
using Renci.SshNet.Common;

namespace Kage.Core;

internal sealed record AgentSshLogin
{
    public string Host { get; init; } = "";
    public int Port { get; init; }
    public string Username { get; init; } = "";
    public string Authentication { get; init; } = "password";
    public string Password { get; init; } = "";
    public string PrivateKeyPath { get; init; } = "";
    public string PrivateKeyPassphrase { get; init; } = "";
    public string Fingerprint { get; init; } = "";
    public int Columns { get; init; }
    public int Rows { get; init; }
    public bool Probe { get; init; }

    internal bool IsValid => Host is { Length: > 0 and <= 253 } &&
        Uri.CheckHostName(Host.Trim('[', ']')) != UriHostNameType.Unknown && Port is > 0 and <= 65535 &&
        Username is { Length: > 0 and <= 256 } && !Username.Any(char.IsControl) &&
        Password is not null && Encoding.UTF8.GetByteCount(Password) <= 4096 &&
        PrivateKeyPassphrase is not null && Encoding.UTF8.GetByteCount(PrivateKeyPassphrase) <= 4096 &&
        (Authentication == "password" ? Password.Length > 0 : Authentication == "privateKey" &&
            PrivateKeyPath is { Length: > 0 and <= 2048 } && !PrivateKeyPath.Any(char.IsControl)) &&
        ValidFingerprint(Fingerprint) && ValidSize(Columns, Rows);

    internal static bool ValidSize(int columns, int rows) => columns is >= 2 and <= 1000 && rows is >= 2 and <= 1000;
    internal static bool ValidFingerprint(string? value)
    {
        if (value == "") return true;
        if (value is null || !value.StartsWith("SHA256:", StringComparison.Ordinal)) return false;
        try { var bytes = Convert.FromBase64String(value[7..] + "="); return bytes.Length == 32 &&
            value == "SHA256:" + Convert.ToBase64String(bytes).TrimEnd('='); }
        catch (FormatException) { return false; }
    }

    internal static string KeyPath(string value)
    {
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        if (value.StartsWith("~/", StringComparison.Ordinal) || value.StartsWith("~\\", StringComparison.Ordinal))
            value = Path.Combine(home, value[2..]);
        return Path.GetFullPath(value, home);
    }
}

// Each instance owns one terminal. A server-authenticated administrator or
// trusted Console, or an authenticated paired terminal, may request a local shell.
internal sealed class AgentSshTunnel : IAsyncDisposable
{
    internal const int MaxSessions = 8;
    internal const int MaxFrame = 65536;
    private readonly CancellationTokenSource lifetime;
    private readonly Channel<(int Kind, byte[] Data)> input = Channel.CreateBounded<(int, byte[])>(64);
    private readonly Task running;
    private int disposed;
    public string Id { get; }
    public bool IsCompleted => running.IsCompleted;

    public AgentSshTunnel(string id, Func<object, CancellationToken, Task> send, CancellationToken connection, bool webAdmin = false)
        : this(id, (kind, data, token) => kind == 0
            ? send(new { type = "ssh_closed", id }, token)
            : send(new { type = "ssh_data", id, kind, data }, token), connection, webAdmin) { }

    internal AgentSshTunnel(string id, Func<int, byte[], CancellationToken, Task> send, CancellationToken connection, bool webAdmin = false)
    {
        Id = id;
        lifetime = CancellationTokenSource.CreateLinkedTokenSource(connection);
        running = Task.Run(() => RunAsync(send, lifetime.Token, webAdmin));
    }

    public bool TryWrite(int kind, byte[] data) => kind is 1 or 2 && data.Length <= MaxFrame && input.Writer.TryWrite((kind, data));
    public async ValueTask DisposeAsync()
    {
        if (Interlocked.Exchange(ref disposed, 1) != 0) return;
        await lifetime.CancelAsync();
        try { await running; }
        finally { lifetime.Dispose(); }
    }

    private async Task RunAsync(Func<int, byte[], CancellationToken, Task> send, CancellationToken token, bool webAdmin)
    {
        Task Text(string text) => send(1, Encoding.UTF8.GetBytes(text), token);
        SshClient? client = null;
        ShellStream? shell = null;
        using var cancellation = token.Register(() => { shell?.Dispose(); client?.Dispose(); });
        try
        {
            (int Kind, byte[] Data) first;
            using (var deadline = CancellationTokenSource.CreateLinkedTokenSource(token))
            {
                deadline.CancelAfter(TimeSpan.FromSeconds(10));
                first = await input.Reader.ReadAsync(deadline.Token);
            }
            if (first.Kind != 1) { Array.Clear(first.Data); await Text("ssh_invalid_login"); return; }
            AgentSshLogin? login;
            try
            {
                using var frame = JsonDocument.Parse(first.Data);
                var root = frame.RootElement;
                if (root.TryGetProperty("shell", out _))
                {
                    if (!webAdmin || !LocalPowerShell.TryParse(root, out var columns, out var rows))
                    { await Text("powershell_denied"); return; }
                    try
                    {
                        await LocalPowerShell.RunAsync(columns, rows, input.Reader, send, token);
                        if (!token.IsCancellationRequested) await Text("powershell_ended");
                    }
                    catch (Exception error) when (error is IOException or System.ComponentModel.Win32Exception or
                        System.Runtime.InteropServices.COMException or EntryPointNotFoundException or InvalidOperationException or
                        JsonException or ArgumentException or UnauthorizedAccessException)
                    { if (!token.IsCancellationRequested) await Text("powershell_failed"); }
                    return;
                }
                login = root.Deserialize<AgentSshLogin>(AgentConnection.Json);
            }
            finally { Array.Clear(first.Data); }
            if (login?.IsValid != true) { await Text("ssh_invalid_login"); return; }
            using var key = login.Authentication == "privateKey" ?
                (login.PrivateKeyPassphrase.Length == 0 ? new PrivateKeyFile(AgentSshLogin.KeyPath(login.PrivateKeyPath)) :
                    new PrivateKeyFile(AgentSshLogin.KeyPath(login.PrivateKeyPath), login.PrivateKeyPassphrase)) : null;
            AuthenticationMethod authentication = key is null ? new PasswordAuthenticationMethod(login.Username, login.Password) :
                new PrivateKeyAuthenticationMethod(login.Username, key);
            var info = new ConnectionInfo(login.Host.Trim('[', ']'), login.Port, login.Username, authentication)
                { Timeout = TimeSpan.FromSeconds(15) };
            client = new SshClient(info) { KeepAliveInterval = TimeSpan.FromSeconds(15) };
            string? offered = null;
            var mismatch = false;
            client.HostKeyReceived += (_, offer) =>
            {
                offered = "SHA256:" + offer.FingerPrintSHA256;
                offer.CanTrust = login.Fingerprint.Length > 0 && string.Equals(login.Fingerprint, offered, StringComparison.Ordinal);
                mismatch = login.Fingerprint.Length > 0 && !offer.CanTrust;
            };
            try { await client.ConnectAsync(token); }
            catch (SshConnectionException) when (offered is not null && login.Fingerprint.Length == 0)
            {
                await Text(JsonSerializer.Serialize(new { type = "ssh_host_key", fingerprint = offered }, AgentConnection.Json));
                return;
            }
            catch (SshConnectionException) when (mismatch) { await Text("ssh_host_key_mismatch"); return; }
            // The host key callback rejects unpinned hosts before SSH.NET starts authentication.
            if (login.Probe) { await Text("ssh_tested"); return; }
            shell = client.CreateShellStream("xterm-256color", (uint)login.Columns, (uint)login.Rows, 0, 0, 65536);
            await Text("ssh_ready");
            using var io = CancellationTokenSource.CreateLinkedTokenSource(token);
            var output = RelayOutputAsync(shell, send, io.Token);
            var incoming = RelayInputAsync(shell, io.Token);
            await Task.WhenAny(output, incoming);
            await io.CancelAsync();
            shell.Dispose();
            try { await Task.WhenAll(output, incoming); }
            catch (Exception error) when (error is IOException or ObjectDisposedException or OperationCanceledException) { }
            if (!token.IsCancellationRequested) await Text("ssh_ended");
        }
        catch (SshAuthenticationException) { if (!token.IsCancellationRequested) await Text("ssh_authentication_failed"); }
        catch (Exception error) when (error is IOException or SocketException or SshException or JsonException or
            ArgumentException or UnauthorizedAccessException or CryptographicException or OperationCanceledException or ObjectDisposedException or
            InvalidOperationException or KeyNotFoundException or WebSocketException)
        { if (!token.IsCancellationRequested) await Text("ssh_failed"); }
        finally
        {
            input.Writer.TryComplete();
            shell?.Dispose(); client?.Dispose();
            if (!token.IsCancellationRequested) await send(0, [], token);
        }
    }

    private async Task RelayOutputAsync(ShellStream shell, Func<int, byte[], CancellationToken, Task> send, CancellationToken token)
    {
        var buffer = new byte[4096];
        while (true)
        {
            var count = await shell.ReadAsync(buffer.AsMemory(), token);
            if (count == 0) return;
            await send(2, buffer.AsSpan(0, count).ToArray(), token);
        }
    }

    private async Task RelayInputAsync(ShellStream shell, CancellationToken token)
    {
        await foreach (var frame in input.Reader.ReadAllAsync(token))
        {
            if (frame.Kind == 2)
            {
                if (frame.Data.Length > 0) { await shell.WriteAsync(frame.Data.AsMemory(), token); await shell.FlushAsync(token); }
                Array.Clear(frame.Data);
            }
            else
            {
                using var message = JsonDocument.Parse(frame.Data);
                var root = message.RootElement;
                var columns = root.GetProperty("columns").GetInt32();
                var rows = root.GetProperty("rows").GetInt32();
                if (!AgentSshLogin.ValidSize(columns, rows)) throw new InvalidDataException("Invalid terminal size.");
                shell.ChangeWindowSize((uint)columns, (uint)rows, 0, 0);
            }
        }
    }
}
