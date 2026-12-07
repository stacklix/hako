import Foundation

enum CaddyProxyApply {
    static let configPath = "/etc/caddy/Caddyfile"
    static let backupRoot = "/data/hako-caddy-backups"

    // Only a known bind mapping from the selected Compose project's root is
    // supported. Container-local configs and unrelated mounts are not writable.
    static func checkMounts(_ details: ArcaneContainerDetails, workingDirectory: String) throws {
        guard workingDirectory.hasPrefix("/"), !workingDirectory.split(separator: "/").contains(".."),
              let mounts = details.mounts, mounts.contains(where: { mount in
                  mount.type == "bind" && mount.rw == true && (
                    (mount.destination == configPath && mount.source == workingDirectory + "/Caddyfile") ||
                    (mount.destination == "/etc/caddy" && mount.source == workingDirectory))
              }) else { throw CaddyProxyError("应用需要项目根目录 Caddyfile 以可写方式挂载到 /etc/caddy/Caddyfile，或项目目录挂载到 /etc/caddy。") }
        guard let data = mounts.first(where: { $0.destination == "/data" }), data.rw == true else {
            throw CaddyProxyError("应用需要可写的 /data 挂载，用于保留配置备份与日志。")
        }
        if let cmd = details.config?.cmd, let index = cmd.firstIndex(of: "--config"), index + 1 < cmd.count,
           cmd[index + 1] != configPath { throw CaddyProxyError("容器使用了其他 Caddy 配置路径，请先核对挂载和启动参数。") }
    }

    static func script(baseline: String, proposed: String, token: String,
                       config: String = configPath, backups: String = backupRoot,
                       lock: String = "/data/.hako-caddy-apply.lock") throws -> String {
        try CaddyProxyValidation.identifier(token)
        guard baseline.utf8.count <= 131_072, proposed.utf8.count <= 131_072 else { throw CaddyProxyError("配置过大，尚未执行应用。") }
        _ = try CaddyProxyDocument(source: proposed)
        let q = ArcaneCommandDefinition.quote
        func write(_ value: String, name: String) -> String {
            let bytes = Array(Data(value.utf8).base64EncodedString())
            let chunks = stride(from: 0, to: bytes.count, by: 1024).map { q(String(bytes[$0..<min($0 + 1024, bytes.count)])) }
            let target = name == "candidate" ? "\"$candidate\"" : "\"$work/\(name)\""
            return "printf '%s' \\\n" + (chunks.isEmpty ? ["''"] : chunks).joined(separator: " \\\n") + " | base64 -d > " + target + " || exit 44"
        }
        return """
        umask 077
        cfg=\(q(config))
        backups=\(q(backups))
        lock=\(q(lock))
        [ -f "$cfg" ] && [ ! -L "$cfg" ] && [ -w "$cfg" ] || exit 44
        mkdir "$lock" 2>/dev/null || exit 49
        work=$(mktemp -d /tmp/hako-caddy.XXXXXX) || { rmdir "$lock"; exit 44; }
        candidate=
        trap 'rm -rf "$work"; [ -z "$candidate" ] || rm -f "$candidate"; rmdir "$lock" 2>/dev/null' EXIT
        candidate=$(mktemp "${cfg}.hako-XXXXXX") || exit 44
        \(write(baseline, name: "baseline"))
        \(write(proposed, name: "candidate"))
        cmp -s "$cfg" "$work/baseline" || exit 41
        caddy adapt --config "$candidate" --adapter caddyfile > "$work/adapted.json" 2>/dev/null || exit 43
        caddy validate --config "$candidate" --adapter caddyfile >/dev/null 2>&1 || exit 43
        cmp -s "$cfg" "$work/baseline" || exit 41
        mkdir -p "$backups" && chmod 700 "$backups" || exit 45
        backup="$backups/\(token).Caddyfile"
        [ ! -e "$backup" ] || exit 45
        cp "$cfg" "$backup" && chmod 600 "$backup" || exit 45
        cmp -s "$cfg" "$work/baseline" || exit 41
        cat "$candidate" > "$cfg" || exit 46
        cmp -s "$cfg" "$candidate" || exit 46
        caddy reload --config "$cfg" --adapter caddyfile >/dev/null 2>&1 || exit 47
        exit 0
        """
    }

    static func failure(_ code: Int, token: String) -> ArcaneFailure {
        let message: String
        switch code {
        case 41: message = "Caddyfile 已被外部修改，尚未写入。草稿已保留，请重新读取并核对差异。"
        case 42: message = "Caddy 格式化失败，或格式化前后配置不等价，尚未写入。请检查 Caddy 版本和文件语法。"
        case 43: message = "Caddy 配置校验失败，尚未写入。请检查规则及 Caddy 版本支持的模块。"
        case 44: message = "无法准备临时配置，请检查 /tmp、Caddyfile 和容器用户的读写权限。尚未写入。"
        case 45: message = "备份失败，尚未写入。请检查 /data 的空间及权限。"
        case 46: message = "写入或写入后核对失败，磁盘文件状态待确认。请先核查，勿直接重试。"
        case 47: message = "配置已写入，但 Caddy reload 失败，运行配置待确认。请检查 Caddy 管理接口；勿直接重复应用。"
        case 49: message = "另一项 Caddy 应用正在执行，或之前的锁仍存在。尚未写入，请核对 /data/.hako-caddy-apply.lock。"
        default: message = "未能确认配置应用阶段，请先核查 Caddyfile、备份和 Caddy 运行状态，勿直接重试。"
        }
        let suffix = [46, 47].contains(code) ? "备份：\(backupRoot)/\(token).Caddyfile" : ""
        return ArcaneFailure(message: message + (suffix.isEmpty ? "" : "\n" + suffix), status: code == 41 ? 409 : nil,
            outcomeUnknown: ![41, 42, 43, 44, 45, 49].contains(code))
    }
}

// Only temporary files are written. No reload, backup, or live config write is
// performed while preparing a preview. The same container binary formats both sides.
enum CaddyProxyFormatting {
    static let maximumOutput = 400_000
    private static let begin = "HAKO_CADDY_FORMAT_BEGIN:"
    private static let middle = "HAKO_CADDY_FORMAT_NEXT:"
    private static let end = "HAKO_CADDY_FORMAT_END:"

    static func script(original: String, proposed: String) throws -> String {
        guard original.utf8.count <= 131_072, proposed.utf8.count <= 131_072 else {
            throw CaddyProxyError("配置过大，无法生成格式化预览。")
        }
        let q = ArcaneCommandDefinition.quote
        func write(_ value: String, name: String) -> String {
            let bytes = Array(Data(value.utf8).base64EncodedString())
            let chunks = stride(from: 0, to: bytes.count, by: 1024).map { q(String(bytes[$0..<min($0 + 1024, bytes.count)])) }
            let target = "\"$work/\(name)\""
            return "printf '%s' \\\n" + (chunks.isEmpty ? ["''"] : chunks).joined(separator: " \\\n") + " | base64 -d > " + target + " || exit 44"
        }
        return """
        umask 077
        work=$(mktemp -d /tmp/hako-caddy-preview.XXXXXX) || exit 44
        trap 'rm -rf "$work"' EXIT
        \(write(original, name: "before"))
        \(write(proposed, name: "after"))
        for name in before after; do
            [ ! -s "$work/$name" ] || caddy fmt --overwrite "$work/$name" >/dev/null 2>&1 || exit 42
            [ "$(wc -c < "$work/$name")" -le 131072 ] || exit 44
        done
        printf '\\n\(begin)\\n'
        base64 < "$work/before" || exit 44
        printf '\\n\(middle)\\n'
        base64 < "$work/after" || exit 44
        printf '\\n\(end)\\n'
        """
    }

    static func decode(_ data: Data) throws -> (original: String, proposed: String) {
        guard data.count <= maximumOutput, let text = String(data: data, encoding: .utf8),
              let start = text.range(of: begin), let split = text.range(of: middle, range: start.upperBound..<text.endIndex),
              let finish = text.range(of: end, range: split.upperBound..<text.endIndex) else {
            throw CaddyProxyError("未取得完整格式化结果，请重新生成预览。")
        }
        func value(_ range: Range<String.Index>) throws -> String {
            let encoded = text[range].filter { !$0.isWhitespace }
            guard let bytes = Data(base64Encoded: encoded), bytes.count <= 131_072,
                  let value = String(data: bytes, encoding: .utf8) else {
                throw CaddyProxyError("格式化结果无效，请重新生成预览。")
            }
            return value
        }
        return try (value(start.upperBound..<split.lowerBound), value(split.upperBound..<finish.lowerBound))
    }
}

actor CaddyProxyFormattingOutput {
    private var data = Data()
    private var overflow = false
    func append(_ bytes: Data) {
        guard !overflow, data.count + bytes.count <= CaddyProxyFormatting.maximumOutput else {
            overflow = true; data.removeAll(); return
        }
        data.append(bytes)
    }
    func result() throws -> Data {
        guard !overflow else { throw CaddyProxyError("格式化结果过大，请减少规则后重试。") }
        return data
    }
}
