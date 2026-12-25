using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Kage.Platform;

internal sealed record WorkshopQuotaWindow(double UsedPercent, int? WindowDurationMins, long? ResetsAt);
internal sealed record WorkshopQuotaCredits(bool HasCredits, bool Unlimited, string? Balance);
internal sealed record WorkshopAccountDay(string Date, long? Tokens);
internal sealed record WorkshopQuotaBucket(string Id, string Name, string Model,
    WorkshopQuotaWindow? Primary, WorkshopQuotaWindow? Secondary, WorkshopQuotaCredits? Credits = null);

internal sealed partial class CodeWorkshop
{
    public async Task<object?> QuotaAsync(JsonElement parameters, CancellationToken token)
    {
        CodexJson.Keys(parameters);
        var result = await ReadAccountAsync("account/rateLimits/read", token);
        // Return only displayable quota/credit metadata, never account IDs or auth tokens.
        return new { buckets = QuotaBuckets(result), checkedAt = DateTimeOffset.UtcNow.ToUnixTimeSeconds() };
    }

    private async Task<JsonElement> ReadAccountAsync(string method, CancellationToken token)
    {
        try { return await ReadAsync(method, new { }, token); }
        catch (CodexRpcException)
        {
            // The raw upstream message may contain account or request details.
            throw new WorkshopException("account_read_failed", "Codex 账号数据读取失败，请检查电脑上的 Codex 登录状态和网络。");
        }
        catch (WorkshopException error) when (error.Code is "query_timeout" or "codex_connection_closed")
        {
            throw new WorkshopException(error.Code, error.Code == "query_timeout"
                ? "读取 Codex 账号数据超时，请重试。" : "电脑上的 Codex 连接已中断，请重试。");
        }
    }

    public async Task<object?> AccountTokensAsync(JsonElement parameters, CancellationToken token)
    {
        CodexJson.Keys(parameters);
        var result = await ReadAccountAsync("account/usage/read", token);
        return new { days = AccountDays(result, DateOnly.FromDateTime(DateTime.Today)) };
    }

    internal static WorkshopAccountDay[] AccountDays(JsonElement result, DateOnly today)
    {
        // Match the computer's seven calendar labels. Keep the service's dates as
        // reported, without shifting date-only values through a time zone.
        var first = today.AddDays(-6);
        var totals = new Dictionary<DateOnly, long>();
        foreach (var row in CodexJson.Items(CodexJson.Field(result, "dailyUsageBuckets")))
        {
            if (!DateOnly.TryParseExact(CodexJson.Text(row, "startDate"), "yyyy-MM-dd",
                    CultureInfo.InvariantCulture, DateTimeStyles.None, out var day) || day < first || day > today) continue;
            var value = CodexJson.Field(row, "tokens");
            if (value.ValueKind == JsonValueKind.Null) continue;
            if (value.ValueKind != JsonValueKind.Number || !value.TryGetInt64(out var count) || count < 0 ||
                !totals.TryAdd(day, count))
                throw new WorkshopException("invalid_usage", "OpenAI 返回的每日用量无效，请稍后重试。");
        }
        if (totals.Count == 0)
            throw new WorkshopException("usage_unavailable", "OpenAI 暂未提供近 7 天的 Token 用量。");
        return Enumerable.Range(0, 7).Select(offset => first.AddDays(offset))
            .Select(day => new WorkshopAccountDay(day.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
                totals.TryGetValue(day, out var count) ? count : null)).ToArray();
    }

    internal static WorkshopQuotaBucket[] QuotaBuckets(JsonElement result)
    {
        var buckets = new List<WorkshopQuotaBucket>();
        var map = CodexJson.Field(result, "rateLimitsByLimitId");
        if (map.ValueKind == JsonValueKind.Object && map.EnumerateObject().Any())
        {
            foreach (var entry in map.EnumerateObject()) Add(entry.Name, entry.Value);
        }
        else Add(CodexJson.Text(CodexJson.Field(result, "rateLimits"), "limitId"), CodexJson.Field(result, "rateLimits"));
        return buckets.OrderBy(bucket => bucket.Id == "codex" ? 0 : 1).ThenBy(bucket => bucket.Id, StringComparer.Ordinal).ToArray();

        void Add(string id, JsonElement value)
        {
            var primary = Window(CodexJson.Field(value, "primary"));
            var secondary = Window(CodexJson.Field(value, "secondary"));
            var credits = Credits(CodexJson.Field(value, "credits"));
            if (primary is null && secondary is null && credits is null) return;
            buckets.Add(new(CodexJson.Clip(id, 100), CodexJson.Clip(CodexJson.Text(value, "limitName"), 100),
                CodexJson.Clip(CodexJson.Text(value, "normalModelSlug"), 100), primary, secondary, credits));
        }
    }

    private static WorkshopQuotaCredits? Credits(JsonElement value)
    {
        var available = CodexJson.Field(value, "hasCredits");
        var unlimited = CodexJson.Field(value, "unlimited");
        if (available.ValueKind is not (JsonValueKind.True or JsonValueKind.False) ||
            unlimited.ValueKind is not (JsonValueKind.True or JsonValueKind.False)) return null;
        var balance = CodexJson.Text(value, "balance").Trim();
        var valid = balance.Length is > 0 and <= 100 &&
            decimal.TryParse(balance, NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out var amount) && amount >= 0;
        return new(available.GetBoolean(), unlimited.GetBoolean(), valid ? balance : null);
    }

    private static WorkshopQuotaWindow? Window(JsonElement value)
    {
        var used = CodexJson.Field(value, "usedPercent");
        if (used.ValueKind != JsonValueKind.Number || !used.TryGetDouble(out var percent) || !double.IsFinite(percent) || percent < 0) return null;
        var duration = CodexJson.Field(value, "windowDurationMins");
        var reset = CodexJson.Field(value, "resetsAt");
        return new(percent,
            duration.ValueKind == JsonValueKind.Number && duration.TryGetInt32(out var minutes) && minutes > 0 ? minutes : null,
            reset.ValueKind == JsonValueKind.Number && reset.TryGetInt64(out var seconds) && seconds > 0 ? seconds : null);
    }
}
