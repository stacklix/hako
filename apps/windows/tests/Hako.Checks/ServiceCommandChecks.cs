using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading.Tasks;
using Hako.Platform;

internal static class ServiceCommandChecks
{
    internal static string Quote(string argument)
    {
        var result = new StringBuilder("\"");
        var slashes = 0;
        foreach (var character in argument)
        {
            if (character == '\\') { slashes++; continue; }
            result.Append('\\', character == '"' ? slashes * 2 + 1 : slashes);
            result.Append(character); slashes = 0;
        }
        return result.Append('\\', slashes * 2).Append('"').ToString();
    }
    internal static string Command(params string[] arguments) => string.Join(" ",
        new[] { Environment.ProcessPath!, "--service-process-fixture" }.Concat(arguments).Select(Quote));

    internal static async Task<int> FixtureAsync(string[] args)
    {
        if (args[0] == "stop")
        {
            using var info = JsonDocument.Parse(await File.ReadAllTextAsync(args[1]));
            using var target = Process.GetProcessById(info.RootElement.GetProperty("processId").GetInt32());
            target.Kill(); await target.WaitForExitAsync(); return 0;
        }
        if (args[0] == "exit") { Console.WriteLine("direct stdout"); Console.Error.WriteLine("direct stderr"); return int.Parse(args[1]); }
        if (args[0] == "owner")
        {
            using var child = RegisteredServiceProcess.Start(Command("hold", args[1], args[2]), args[3], args[4]);
            await File.WriteAllTextAsync(args[5], child.Id.ToString());
            return 0;
        }
        Console.WriteLine("direct stdout"); Console.Error.WriteLine("direct stderr");
        await File.AppendAllTextAsync(args[1], JsonSerializer.Serialize(new { processId = Environment.ProcessId, cwd = Environment.CurrentDirectory, arguments = args.Skip(args[0] == "hold" ? 3 : 2).ToArray() }) + "\n");
        if (args[0] == "hold")
        {
            var deadline = DateTime.UtcNow.AddSeconds(30);
            while (!File.Exists(args[2]) && DateTime.UtcNow < deadline) await Task.Delay(50);
            if (!File.Exists(args[2])) return 8;
        }
        return 0;
    }

    internal static async Task RunAsync(string directory)
    {
        var marker = Path.Combine(directory, "direct arguments.txt");
        var log = Path.Combine(directory, "direct.log");
        var arguments = new[] { "", "a b", "a\"b", "trailing\\", "$HOME", "x; y | z & w", "中文" };
        using (var process = RegisteredServiceProcess.Start(Command(new[] { "emit", marker }.Concat(arguments).ToArray()), directory, log))
        {
            await process.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(10));
            if (process.ExitCode != 0) throw new Exception("Direct fixture exited unsuccessfully");
            using var data = JsonDocument.Parse(File.ReadAllText(marker));
            if (data.RootElement.GetProperty("processId").GetInt32() != process.Id
                || data.RootElement.GetProperty("cwd").GetString() != directory
                || !data.RootElement.GetProperty("arguments").EnumerateArray().Select(value => value.GetString()).SequenceEqual(arguments))
                throw new Exception("Service command quoting, PID, working directory or literal shell characters were changed");
        }
        var text = File.ReadAllText(log);
        if (!text.Contains("direct stdout") || !text.Contains("direct stderr")) throw new Exception("Direct output/error logging failed");
        var childMarker = Path.Combine(directory, "survivor.txt");
        var release = Path.Combine(directory, "release-survivor.txt");
        var childId = Path.Combine(directory, "child-pid.txt");
        using (var owner = RegisteredServiceProcess.Start(Command("owner", childMarker, release, directory, Path.Combine(directory, "survivor.log"), childId), directory, Path.Combine(directory, "owner.log")))
        {
            await owner.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(10));
            if (owner.ExitCode != 0) throw new Exception("Fixture owner failed");
        }
        using (var child = Process.GetProcessById(int.Parse(await File.ReadAllTextAsync(childId))))
        {
            if (child.HasExited) throw new Exception("Service exited with its launching process");
            await File.WriteAllTextAsync(release, "release");
            await child.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(10));
        }
        if (!File.Exists(childMarker) || !File.ReadAllText(Path.Combine(directory, "survivor.log")).Contains("direct stderr"))
            throw new Exception("Detached service output did not survive owner exit");
        Console.WriteLine("PASS: direct process PID, Unicode/quoted/literal arguments, working directory, stdout/stderr and survival after launcher exit");
    }
}
