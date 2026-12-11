using System;
using System.Net;
using System.Net.Http;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace Kage.Core;

internal static class ServerCompatibility
{
    private const string InvalidMetadata = "服务端返回的版本信息无效，请检查 Hako 服务端版本。";
    internal static readonly string AgentVersion = typeof(AgentConnection).Assembly.GetName().Version!.ToString(3);
    private static readonly HttpClient Client = new(new SocketsHttpHandler
    {
        AllowAutoRedirect = false,
        UseCookies = false
    })
    {
        Timeout = TimeSpan.FromSeconds(5),
        MaxResponseContentBufferSize = 8192
    };

    private sealed record Versions(string? ServerVersion, string? MinimumAgentVersion);

    internal static Task CheckAndNotifyAsync(Uri origin, Action<string?> changed, CancellationToken token) =>
        CheckAndNotifyAsync(() => CheckAsync(origin, token), changed, token);

    internal static async Task CheckAndNotifyAsync(Func<Task<string?>> check, Action<string?> changed, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        string? warning;
        try { warning = await check(); }
        catch (Exception error) when (!token.IsCancellationRequested && error is HttpRequestException or TaskCanceledException)
        {
            warning = "暂时无法检查客户端最低版本，将继续连接。";
        }
        token.ThrowIfCancellationRequested();
        changed(warning);
    }

    public static async Task<string?> CheckAsync(Uri origin, CancellationToken token, bool forInstallation = false)
    {
        using var response = await Client.GetAsync(new Uri(origin, "/api/v1/version"), token);
        if (response.StatusCode is HttpStatusCode.NotFound or HttpStatusCode.MethodNotAllowed)
            return "服务端未提供客户端最低版本信息，请确认服务器地址并升级 Hako 服务端。";
        if (response.StatusCode != HttpStatusCode.OK)
            throw new HttpRequestException("无法获取 Hako 服务端版本信息。", null, response.StatusCode);
        var body = await response.Content.ReadAsByteArrayAsync(token);
        return forInstallation ? InstallationWarningFor(body, AgentVersion) : WarningFor(body, AgentVersion);
    }

    internal static string? InstallationWarningFor(ReadOnlySpan<byte> json, string agentVersion)
    {
        if (WarningFor(json, agentVersion) is string warning) return warning;
        using var document = JsonDocument.Parse(json.ToArray());
        return document.RootElement.TryGetProperty("terminalTransportProtocol", out var protocol) &&
            protocol.ValueKind == JsonValueKind.String && protocol.GetString() == "2" ? null :
            "服务端尚未启用多会话终端通道，保留当前 Kage，等待服务端更新。";
    }

    internal static string? WarningFor(ReadOnlySpan<byte> json, string agentVersion)
    {
        Versions? versions;
        try { versions = JsonSerializer.Deserialize<Versions>(json, JsonSerializerOptions.Web); }
        catch (JsonException) { return InvalidMetadata; }
        if (versions is null || Parse(versions.ServerVersion) is null ||
            Parse(versions.MinimumAgentVersion) is not Version minimumAgent)
            return InvalidMetadata;
        if (Parse(agentVersion) is not Version agent)
            return "无法读取 Kage 版本，请重新安装 Kage。";

        return agent < minimumAgent
            ? $"Kage 当前为 {agent}，服务端要求最低版本 {minimumAgent}。请升级 Kage。" : null;
    }

    private static Version? Parse(string? text) =>
        text is not null && Regex.IsMatch(text, @"\A(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\z") &&
        Version.TryParse(text, out var version) ? version : null;
}
