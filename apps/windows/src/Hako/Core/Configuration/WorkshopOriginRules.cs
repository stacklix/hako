using System;
using System.Net;

namespace Hako.Core;

internal static class WorkshopOriginRules
{
    private static bool Parse(string rule, out Uri? uri, out bool wildcard)
    {
        wildcard = rule.StartsWith("https://*.", StringComparison.OrdinalIgnoreCase);
        var candidate = wildcard ? "https://" + rule[10..] : rule;
        if (!Uri.TryCreate(candidate, UriKind.Absolute, out uri) || uri.Scheme != Uri.UriSchemeHttps ||
            uri.UserInfo.Length != 0 || uri.Query.Length != 0 || uri.Fragment.Length != 0 || uri.AbsolutePath != "/" ||
            !string.Equals(candidate.TrimEnd('/'), uri.GetLeftPart(UriPartial.Authority), StringComparison.OrdinalIgnoreCase)) return false;
        if (wildcard && (IPAddress.TryParse(uri.Host, out _) || !uri.Host.Contains('.'))) return false;
        return true;
    }
    internal static void Validate(string rules)
    {
        foreach (var item in rules.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
            if (!Parse(item, out _, out _)) throw new ArgumentException("工坊网页来源须为 HTTPS 根地址或 HTTPS 通配子域名，多个来源用逗号分隔。");
    }
    internal static bool Allows(string origin, string? configured)
    {
        if (!Parse(origin, out var actual, out var wildcardOrigin) || wildcardOrigin || actual is null) return false;
        foreach (var raw in (configured ?? "").Split(new[] {',', '\n'}, StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
        {
            if (!Parse(raw, out var rule, out var wildcard) || rule is null || actual.Port != rule.Port) continue;
            if (!wildcard && string.Equals(actual.Host, rule.Host, StringComparison.OrdinalIgnoreCase)) return true;
            if (wildcard && actual.Host.Length > rule.Host.Length + 1 && actual.Host.EndsWith("." + rule.Host, StringComparison.OrdinalIgnoreCase)) return true;
        }
        return false;
    }
}
