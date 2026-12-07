using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;

namespace Hako.Core;

public sealed class CliUsageException : Exception { public CliUsageException(string message) : base(message) { } }
public sealed record CliInvocation(AgentProfile Profile, AgentCommand? Request, bool Json, bool Background);

public static class CliParser
{
    private static readonly Dictionary<string, string[]> Allowed = new(StringComparer.Ordinal)
    {
        ["status"] = [], ["config show"] = [], ["config set"] = ["url", "account", "direct-port", "device-port"],
        ["key generate"] = ["force"], ["key import"] = ["input", "force"],
        ["key export-public"] = ["output", "force"], ["connect"] = [], ["disconnect"] = [],
        ["notifications import"] = ["config"],
        ["metrics"] = [], ["exit"] = [], ["show"] = [], ["pbcopy"] = ["trim", "encoding"],
        ["install"] = ["directory"], ["install-status"] = ["id"],
        ["server schema"] = [], ["server query"] = ["sql", "sql-file", "limit", "offset"],
        ["workshop queue"] = ["project", "thread", "include-current"],
        ["workshop build"] = ["request"], ["workshop builds"] = ["id"]
    };
    public static CliInvocation Parse(string[] args)
    {
        string? directory = null;
        bool json = false;
        var tokens = new List<string>();
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--json") { if (json) throw new CliUsageException("--json 不能重复。"); json = true; }
            else if (args[i] == "--data-dir")
            {
                if (directory is not null || i + 1 == args.Length || args[i + 1].StartsWith('-')) throw new CliUsageException("--data-dir 需要一个目录且不能重复。");
                directory = Path.GetFullPath(args[++i]);
            }
            else tokens.Add(args[i]);
        }
        var profile = new AgentProfile(directory);
        if (tokens.Count == 0) return new CliInvocation(profile, json ? new AgentCommand("help", new()) : null, json, false);
        if (tokens[0] == "--background")
        {
            if (tokens.Count != 1 || json) throw new CliUsageException("后台启动参数无效。");
            return new CliInvocation(profile, null, false, true);
        }
        if (tokens[0] == "help" || tokens.Any(t => t is "--help" or "-h"))
        {
            var words = tokens.Where(t => t is not "--help" and not "-h").ToList();
            if (words.Count > 0 && words[0] == "help") words.RemoveAt(0);
            var topic = string.Join(" ", words.TakeWhile(t => !t.StartsWith('-')));
            CliHelp.Get(topic);
            return new CliInvocation(profile, new AgentCommand("help", new() { ["topic"] = topic }), json, false);
        }
        int wordCount = tokens[0] is "key" or "config" or "server" or "notifications" or "workshop" ? 2 : 1;
        if (tokens.Count < wordCount) throw new CliUsageException("子命令不完整，请运行 Kage.exe help。");
        var command = string.Join(" ", tokens.Take(wordCount));
        var options = new Dictionary<string, string>(StringComparer.Ordinal);
        for (int i = wordCount; i < tokens.Count; i++)
        {
            var option = tokens[i];
            if (!option.StartsWith("--", StringComparison.Ordinal)) throw new CliUsageException("存在多余参数，请查看该命令的 --help。");
            var name = option[2..];
            if (options.ContainsKey(name)) throw new CliUsageException("选项不能重复。");
            if (name is "force" or "include-current" or "trim") options[name] = "true";
            else
            {
                if (i + 1 == tokens.Count || tokens[i + 1].StartsWith("--", StringComparison.Ordinal)) throw new CliUsageException("选项缺少值，请查看该命令的 --help。");
                options[name] = tokens[++i];
            }
        }
        var request = new AgentCommand(command, options);
        Validate(request);
        if (command == "pbcopy" && json) throw new CliUsageException("pbcopy 输出 OSC 52 剪贴板指令，不能使用 --json。");
        foreach (var path in new[] { "input", "output", "sql-file", "directory", "config", "project", "request" }) if (options.TryGetValue(path, out var value)) options[path] = Path.GetFullPath(value);
        return new CliInvocation(profile, request, json, false);
    }
    public static void Validate(AgentCommand request)
    {
        if (request.Command == "help") { CliHelp.Get(request.Options.GetValueOrDefault("topic", "")); return; }
        if (!Allowed.TryGetValue(request.Command, out var allowed) || request.Options.Keys.Any(k => !allowed.Contains(k)))
            throw new CliUsageException("未知命令或选项，请运行 Kage.exe help。");
        if (request.Command == "config set" && request.Options.Count == 0) throw new CliUsageException("config set 至少需要 --url、--account、--direct-port 或 --device-port。");
        if (request.Options.TryGetValue("direct-port", out var port) && (!int.TryParse(port, out var number) || number < 0 || number > 65535))
            throw new CliUsageException("--direct-port 必须为 0–65535 的整数，0 表示关闭。");
        if (request.Options.TryGetValue("device-port", out var devicePort) && (!int.TryParse(devicePort, out var deviceNumber) || deviceNumber < 0 || deviceNumber > 65535))
            throw new CliUsageException("--device-port 必须为 0–65535 的整数，0 表示关闭。");
        if (request.Command == "notifications import" && !request.Options.ContainsKey("config")) throw new CliUsageException("notifications import 需要 --config APNs配置文件。");
        if (request.Command == "key import" && !request.Options.ContainsKey("input")) throw new CliUsageException("key import 需要 --input 私钥文件。");
        if (request.Command == "install-status" && (!request.Options.TryGetValue("id", out var id) || !Guid.TryParseExact(id, "N", out _)))
            throw new CliUsageException("install-status 需要 --id <升级任务标识>。");
        if (request.Command == "server query")
        {
            if (request.Options.ContainsKey("sql") == request.Options.ContainsKey("sql-file"))
                throw new CliUsageException("server query 必须且只能指定 --sql 或 --sql-file。");
            if (request.Options.TryGetValue("limit", out var limit) && (!int.TryParse(limit, out var rows) || rows < 1 || rows > 200))
                throw new CliUsageException("--limit 必须为 1–200 的整数。");
            if (request.Options.TryGetValue("offset", out var offset) && (!int.TryParse(offset, out var skip) || skip < 0 || skip > 1000000))
                throw new CliUsageException("--offset 必须为 0–1000000 的整数。");
        }
        if (request.Command == "workshop queue" && (!request.Options.ContainsKey("project") || !request.Options.ContainsKey("thread")))
            throw new CliUsageException("workshop queue 需要 --project <项目目录> 和 --thread <会话UUID>。");
        if (request.Command == "workshop build" && !request.Options.ContainsKey("request"))
            throw new CliUsageException("workshop build 需要 --request <构建请求JSON>。");
        foreach (var name in new[] { "thread", "id" })
            if (request.Command.StartsWith("workshop ", StringComparison.Ordinal) && request.Options.TryGetValue(name, out var value) &&
                !Guid.TryParseExact(value, "D", out _)) throw new CliUsageException("--" + name + " 需要完整 UUID。");
        if (request.Options.Any(p => string.IsNullOrWhiteSpace(p.Value))) throw new CliUsageException("选项值不能为空。");
        if (request.Options.TryGetValue("include-current", out var include) && include != "true") throw new CliUsageException("--include-current 不接受参数值。");
        if (request.Options.TryGetValue("force", out var force) && force != "true") throw new CliUsageException("--force 不接受参数值。");
        if (request.Options.TryGetValue("trim", out var trim) && trim != "true") throw new CliUsageException("--trim 不接受参数值。");
    }
}
