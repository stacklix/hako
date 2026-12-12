using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Kage.Core;

internal static class SecretCli
{
    internal static async Task<string> ReadInputAsync(Stream input, bool redirected, CancellationToken token)
    {
        if (!redirected)
            throw new AgentActionException("secret_stdin_required", "请通过标准输入管道提供 UTF-8 密钥值。");
        var bytes = new byte[SecretStore.MaximumValueBytes + 1];
        try
        {
            var length = await input.ReadAtLeastAsync(bytes, bytes.Length, false, token);
            if (length == 0 || length > SecretStore.MaximumValueBytes)
                throw new AgentActionException("invalid_secret_value", "密钥值须为 1 到 4096 字节的 UTF-8 文本。");
            return new UTF8Encoding(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true).GetString(bytes, 0, length);
        }
        catch (DecoderFallbackException)
        { throw new AgentActionException("invalid_secret_value", "标准输入不是有效的 UTF-8 文本。"); }
        catch (IOException)
        { throw new AgentActionException("secret_stdin_failed", "无法读取密钥的标准输入。"); }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }

    internal static async Task<CommandReply> ExecuteAsync(SecretStore store, AgentCommand request, CancellationToken token)
    {
        switch (request.Command)
        {
            case "secret add":
                var added = await store.AddAsync(request.Options["key"], request.Options.GetValueOrDefault("description", ""),
                    request.SecretInput ?? throw new AgentActionException("secret_stdin_required", "请通过标准输入提供密钥值。"), token);
                return CommandReply.Success(added, "密钥已加密保存。");
            case "secret get":
                var secret = await store.GetAsync(request.Options["key"], token);
                return CommandReply.Success(secret, secret.Value);
            case "secret list":
                var entries = await store.ListAsync(token);
                return CommandReply.Success(entries, JsonSerializer.Serialize(entries, CliWire.Json));
            default: throw new CliUsageException("未知密钥命令。");
        }
    }
}
