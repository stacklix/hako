using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Kage.Core;

internal static class CliChecks
{
    private static AgentCommand Command(string command, params string[] options)
    {
        var values = new Dictionary<string, string>();
        for (int i = 0; i < options.Length; i += 2) values.Add(options[i], options[i + 1]);
        return new AgentCommand(command, values);
    }
    private static void Check(bool condition, string message) { if (!condition) throw new Exception(message); }
    private static async Task CheckClipboardAsync()
    {
        foreach (var arguments in new[] { new[] { "pbcopy" }, new[] { "pbcopy", "--trim" }, new[] { "pbcopy", "--encoding", "gbk" } })
            Check(CliParser.Parse(arguments).Request?.Command == "pbcopy", "Clipboard command options were rejected");
        foreach (var arguments in new[] { new[] { "pbcopy", "--json" }, new[] { "pbcopy", "--trim", "false" },
            new[] { "pbcopy", "--trim", "--trim" }, new[] { "status", "--trim" } })
        {
            try { CliParser.Parse(arguments); throw new Exception("Invalid clipboard options were accepted"); }
            catch (CliUsageException) { }
        }
        async Task Verify(byte[] inputBytes, string expected, params string[] options)
        {
            using var input = new MemoryStream(inputBytes);
            using var output = new MemoryStream();
            var result = await ClipboardPipe.CopyAsync(Command("pbcopy", options), input, output, true);
            var sequence = "\u001b]52;c;" + Convert.ToBase64String(Encoding.UTF8.GetBytes(expected)) + "\u0007";
            Check(result.ExitCode == 0 && Encoding.ASCII.GetString(output.ToArray()) == sequence,
                "Clipboard text, whitespace, encoding or raw framing changed");
            Check(!result.ToJson().Contains("clipboard-test", StringComparison.Ordinal), "Clipboard content leaked into a command reply");
        }
        await Verify(Encoding.UTF8.GetBytes("clipboard-test\r\n"), "clipboard-test\r\n");
        await Verify(Encoding.UTF8.GetBytes("  clipboard-test\r\n"), "clipboard-test", "trim", "true");
        await Verify(Encoding.UTF8.GetBytes("中文\n第二行\n"), "中文\n第二行\n");
        await Verify([], "");
        await Verify(Encoding.UTF8.GetBytes("\u001b]52;c;embedded\u0007"), "\u001b]52;c;embedded\u0007");
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
        await Verify(Encoding.GetEncoding("gbk").GetBytes("中文"), "中文", "encoding", "gbk");
        foreach (var (bytes, options, redirected, expectedCode) in new[] {
            (new byte[] { 255 }, Array.Empty<string>(), true, 1),
            (Array.Empty<byte>(), new[] { "encoding", "not-a-codec" }, true, 2),
            (Array.Empty<byte>(), Array.Empty<string>(), false, 2) })
        {
            using var input = new MemoryStream(bytes);
            using var output = new MemoryStream();
            var result = await ClipboardPipe.CopyAsync(Command("pbcopy", options), input, output, redirected);
            Check(result.ExitCode == expectedCode && output.Length == 0, "Invalid clipboard input produced terminal output");
        }
        Check(CliHelp.Get("pbcopy").Length == 1, "Clipboard command help is missing");
        Console.WriteLine("PASS: pbcopy raw OSC 52, pipe-only input, Unicode, trim, encodings, safe errors and CLI validation");
    }
    public static async Task RunAsync()
    {
        foreach (var retired in new[] { new[] { "server", "schema", "--json" }, new[] { "server", "query", "--database", "finance", "--sql", "SELECT 1" } })
        {
            try { CliParser.Parse(retired); throw new Exception("Retired database query command accepted"); }
            catch (CliUsageException) { }
        }
        await CheckClipboardAsync();
        foreach (var args in new[] { new[] { "help" }, new[] { "--help" }, new[] { "-h" }, new[] { "config", "set", "--help" }, new[] { "help", "key" } })
            Check(CliParser.Parse(args).Request?.Command == "help", "Help aliases or subcommand help failed");
        try { CliParser.Parse(["status", "--wrong", "value"]); throw new Exception("Unknown CLI option accepted"); }
        catch (CliUsageException) { }
        foreach (var retired in new[] { "queue", "build", "builds" })
        {
            try { CliParser.Parse(["workshop", retired]); throw new Exception("Retired build scheduling command accepted"); }
            catch (CliUsageException) { }
        }
        Check(Array.TrueForAll(CliHelp.Entries, entry => !entry.Command.StartsWith("workshop ", StringComparison.Ordinal)),
            "Build scheduling commands remain in CLI help");
        var root = Path.Combine(Path.GetTempPath(), "hako-cli-check-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            var profile = new AgentProfile(root);
            Check(profile.PipeName != new AgentProfile().PipeName, "Independent profile shares the default pipe");
            await using var runtime = new AgentRuntime(profile.Store, true);
            await runtime.InitializeAsync(false);
            var configured = await runtime.ExecuteAsync(Command("config set", "url", "http://127.0.0.1:1", "account", "owner"));
            Check(configured.ExitCode == 0 && profile.Store.Load().PrivateKey.Length == 0, "Configuration before key generation failed");
            var created = await runtime.ExecuteAsync(Command("key generate"));
            Check(created.ExitCode == 0 && File.Exists(profile.Store.SettingsPath), "Generated key was not persisted");
            var key = profile.Store.Load().PrivateKey;
            var disk = Encoding.UTF8.GetString(File.ReadAllBytes(profile.Store.SettingsPath));
            Check(!disk.Contains("PRIVATE KEY", StringComparison.Ordinal), "Private key stored without encryption");
            Check(!created.ToJson().Contains("PRIVATE KEY", StringComparison.Ordinal), "CLI response leaks generated private key");
            Check((await runtime.ExecuteAsync(Command("key generate"))).ExitCode != 0 && profile.Store.Load().PrivateKey == key, "Existing key replaced without --force");
            var publicOutput = Path.Combine(root, "public key.pem");
            var exported = await runtime.ExecuteAsync(Command("key export-public", "output", publicOutput));
            Check(exported.ExitCode == 0 && File.ReadAllText(publicOutput).Contains("PUBLIC KEY", StringComparison.Ordinal), "Public key export failed");
            Check((await runtime.ExecuteAsync(Command("key export-public", "output", publicOutput))).ExitCode != 0, "Export overwrote an existing file without --force");
            using var privateRsa = RSA.Create(); privateRsa.ImportFromPem(key);
            using var publicRsa = RSA.Create(); publicRsa.ImportFromPem(File.ReadAllText(publicOutput));
            var data = RandomNumberGenerator.GetBytes(32);
            Check(publicRsa.VerifyData(data, privateRsa.SignData(data, HashAlgorithmName.SHA256, RSASignaturePadding.Pss), HashAlgorithmName.SHA256, RSASignaturePadding.Pss), "CLI public export does not match persisted private key");
            var invalidConfig = await runtime.ExecuteAsync(Command("config set", "url", "http://example.com"));
            Check(invalidConfig.ExitCode != 0 && profile.Store.Load().Url == "http://127.0.0.1:1", "Invalid configuration changed saved settings");

            bool exitRequested = false;
            await using (var server = new AgentPipeServer(profile, runtime, () => exitRequested = true))
            {
                CommandReply? response = null;
                for (int i = 0; i < 20 && response is null; i++) response = await AgentPipeClient.TrySendAsync(profile, Command("status"), 150);
                Check(response?.ExitCode == 0 && response.Data!.Value.GetProperty("running").GetBoolean(), "Shared runtime status via named pipe failed");
                response = await AgentPipeClient.TrySendAsync(profile, Command("config set", "account", "newowner"), 1000);
                Check(response?.ExitCode == 0 && profile.Store.Load().Username == "newowner", "IPC settings update not shared with runtime");
                response = await AgentPipeClient.TrySendAsync(profile, Command("metrics"), 1000);
                Check(response?.ExitCode == 0 && response.Data!.Value.GetProperty("memoryTotalBytes").GetUInt64() > 0, "IPC live metrics failed");
                response = await AgentPipeClient.TrySendAsync(profile, Command("exit"), 1000);
                Check(response?.ExitCode == 0, "IPC exit reply failed");
                for (int i = 0; i < 20 && !exitRequested; i++) await Task.Delay(10);
                Check(exitRequested, "IPC exit was not dispatched after the response");
            }
            using var oversized = new MemoryStream(new byte[] { 255, 255, 255, 127 });
            try { await CliWire.ReadAsync<AgentCommand>(oversized, CancellationToken.None); throw new Exception("Oversized IPC frame accepted"); }
            catch (InvalidDataException) { }
        }
        finally
        {
            if (!Path.GetFullPath(root).StartsWith(Path.GetFullPath(Path.GetTempPath()), StringComparison.OrdinalIgnoreCase)) throw new Exception("Unsafe test cleanup path");
            Directory.Delete(root, true);
        }
        Console.WriteLine("PASS: CLI help/parser, protected key persistence, safe export, profile isolation, IPC control and live metrics");
    }
}
