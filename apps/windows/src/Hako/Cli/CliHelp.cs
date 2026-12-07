using System;
using System.Linq;

namespace Hako.Core;

public static class CliHelp
{
    public sealed record Entry(string Command, string Description, string Usage);
    public static readonly Entry[] Entries =
    [
        new("help", "查看全部命令或指定命令帮助；支持 --help、-h。", "Kage.exe help [命令]"),
        new("status", "查看进程、连接状态与公开配置信息，不启动后台实例。", "Kage.exe status [--json]"),
        new("notifications import", "导入 APNs 配置和私钥，仅保存到当前用户加密存储。", "Kage.exe notifications import --config <APNs配置文件> [--json]"),
        new("config show", "查看 URL、账号、密钥指纹，不返回私钥。", "Kage.exe config show [--json]"),
        new("config set", "更新配置；直连端口为 0 时关闭，无需服务器登录即可使用局域网代码工坊。", "Kage.exe config set [--url https://monitor.example.com] [--account owner] [--direct-port 8005] [--device-port 8008] [--json]"),
        new("key generate", "生成并加密保存 RSA 3072 位密钥；替换现有密钥必须使用 --force。", "Kage.exe key generate [--force] [--json]"),
        new("key import", "从 PEM 文件导入私钥并加密保存；替换需要 --force。", "Kage.exe key import --input private.pem [--force] [--json]"),
        new("key export-public", "导出 SPKI PEM 公钥；省略 --output 则输出到终端；覆盖文件需要 --force。", "Kage.exe key export-public [--output desktop.public.pem] [--force] [--json]"),
        new("connect", "启动或复用后台实例并发起连接；使用 status 检查是否已通过身份验证。", "Kage.exe connect [--json]"),
        new("disconnect", "断开连接并停止重试，保留后台进程和配置。", "Kage.exe disconnect [--json]"),
        new("metrics", "按需采样本机 CPU、物理内存及网络上下行速度（约 1 秒），无需连接服务器。", "Kage.exe metrics [--json]"),
        new("pbcopy", "从管道读取文本并通过 OSC 52 复制到终端客户端剪贴板；默认 UTF-8，--trim 去除首尾空白。无需后台实例，不支持 --json。", "<文本命令> | Kage.exe pbcopy [--trim] [--encoding <编码>]"),
        new("install", "运行独立候选程序并等待守护进程完成安装；可指定首次安装目录，已有守护的目录保持固定。", "Kage.exe install [--directory <安装目录>] [--json]"),
        new("install-status", "查询持久化的候选升级状态，不启动或修改设备实例。", "Kage.exe install-status --id <升级任务标识> [--json]"),
        new("server schema", "读取线上投资账本表结构；需要管理员在后台为本 Agent 开启数据查询权限。", "Kage.exe server schema [--json]"),
        new("server query", "只读查询线上投资数据库，支持单条 SELECT/WITH；默认每页 100 行，最多 200 行。权限默认关闭。", "Kage.exe server query (--sql <SQL> | --sql-file <UTF-8文件>) [--limit 100] [--offset 0] [--json]"),
        new("workshop queue", "只读取指定会话的实时执行与消息队列；默认排除当前执行，--include-current 将其计入。其他会话不影响结果，需要正在运行的 Agent。", "Kage.exe workshop queue --project <项目目录> --thread <会话UUID> [--include-current] [--json]"),
        new("workshop build", "保存本机构建请求；队列未清空时暂缓，最后一轮结束后合并同一构建目标的变更摘要并提交。", "Kage.exe workshop build --request <构建请求JSON> [--json]"),
        new("workshop builds", "查询持久化构建请求、暂缓原因和提交日志；submitted 仅表示提交成功。", "Kage.exe workshop builds [--id <请求UUID>] [--json]"),
        new("exit", "退出当前配置对应的 Kage 实例，保留已保存的配置和密钥。", "Kage.exe exit [--json]")
    ];
    public static Entry[] Get(string topic)
    {
        var entries = Entries.Where(e => topic.Length == 0 || e.Command == topic || e.Command.StartsWith(topic + " ", StringComparison.Ordinal)).ToArray();
        if (entries.Length == 0) throw new CliUsageException("未知帮助主题，请运行 Kage.exe help。");
        return entries;
    }
    public static CommandReply Reply(string topic)
    {
        var commands = Get(topic);
        var globals = "全局选项：--json 输出 JSON；--data-dir <目录> 使用独立的加密配置和后台实例。";
        var exits = "退出码：0 成功；1 操作失败；2 参数错误；3 实例不可用；4 超时。";
        var examples = "示例：Kage.exe help key\n      Kage.exe key generate --json\n      Kage.exe key export-public --output desktop.public.pem\n      Kage.exe status --json | ConvertFrom-Json\nPowerShell 脚本可使用管道或 Start-Process -Wait 等待这个 GUI/CLI 共用 EXE 并读取退出码。";
        return CommandReply.Success(new { commands, globalOptions = new[] { "--json", "--data-dir <directory>" },
            exitCodes = new { success = 0, operationFailed = 1, invalidArguments = 2, instanceUnavailable = 3, timeout = 4 } },
            "Kage Windows Agent\n\n" + string.Join("\n\n", commands.Select(e => e.Usage + "\n  " + e.Description)) + "\n\n" + globals + "\n" + exits + "\n\n" + examples);
    }
}
