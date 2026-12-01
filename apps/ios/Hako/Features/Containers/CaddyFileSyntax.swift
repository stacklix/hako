import Foundation

// Closed syntax shared by direct map editing and the explicit import workflow.
enum CaddyFileSyntax {
    struct Token {
        let value: String
        let start: Int
        let end: Int
        let line: Int
        let kind: Kind
        enum Kind { case word, open, close, newline }
    }
    struct Node {
        let words: [String]
        let children: [Node]?
        let start: Int
        let end: Int
        let line: Int
    }
    static func lex(_ source: String) throws -> [Token] {
        let bytes = Array(source.utf8)
        var i = 0, line = 1, tokens: [Token] = []
        while i < bytes.count {
            let c = bytes[i]
            if c == 10 || c == 13 {
                let start = i; if c == 13 && i + 1 < bytes.count && bytes[i+1] == 10 { i += 1 }; i += 1
                tokens.append(.init(value: "", start: start, end: i, line: line, kind: .newline)); line += 1; continue
            }
            if c == 32 || c == 9 { i += 1; continue }
            if c == 35 { while i < bytes.count && bytes[i] != 10 && bytes[i] != 13 { i += 1 }; continue }
            let start = i, startLine = line
            if (c == 123 || c == 125) && (i+1 == bytes.count || [UInt8(32),9,10,13,125].contains(bytes[i+1])) {
                i += 1; tokens.append(.init(value: c == 123 ? "{" : "}", start: start, end: i, line: line, kind: c == 123 ? .open : .close)); continue
            }
            var value: [UInt8] = []
            if c == 34 || c == 96 {
                i += 1; var closed = false
                while i < bytes.count {
                    if bytes[i] == c { i += 1; closed = true; break }
                    if bytes[i] == 10 || bytes[i] == 13 { throw CaddyProxyError("第 \(startLine) 行包含多行字符串，无法可靠导入。") }
                    if bytes[i] == 92 && c == 34 {
                        i += 1
                        guard i < bytes.count, bytes[i] == 34 || bytes[i] == 92 else { throw CaddyProxyError("第 \(startLine) 行包含不支持的字符串转义，文件未修改。") }
                    }
                    value.append(bytes[i]); i += 1
                }
                guard closed else { throw CaddyProxyError("第 \(startLine) 行字符串未闭合，文件未修改。") }
            } else {
                while i < bytes.count && ![UInt8(32),9,10,13].contains(bytes[i]) { value.append(bytes[i]); i += 1 }
                guard !value.starts(with: [60,60]), !value.contains(92) else { throw CaddyProxyError("第 \(startLine) 行包含 heredoc 或转义语法，无法可靠导入。") }
            }
            tokens.append(.init(value: String(decoding: value, as: UTF8.self), start: start, end: i, line: startLine, kind: .word))
        }
        return tokens
    }

    struct Parser {
        let tokens: [Token]
        var index = 0
        mutating func nodes(nested: Bool, depth: Int = 0) throws -> [Node] {
            guard depth < 32 else { throw CaddyProxyError("配置嵌套过深，无法导入。") }
            var result: [Node] = []
            while index < tokens.count {
                if tokens[index].kind == .newline { index += 1; continue }
                if tokens[index].kind == .close {
                    guard nested else { throw CaddyProxyError("配置存在多余的右括号，文件未修改。") }; index += 1; return result
                }
                let start = tokens[index]
                var words: [String] = [], end = start.end, children: [Node]?
                while index < tokens.count, tokens[index].kind == .word { words.append(tokens[index].value); end = tokens[index].end; index += 1 }
                if index < tokens.count && tokens[index].kind == .open {
                    index += 1; children = try nodes(nested: true, depth: depth+1); end = tokens[index-1].end
                }
                guard index == tokens.count || tokens[index].kind == .newline || tokens[index].kind == .close else { throw CaddyProxyError("第 \(start.line) 行指令格式无法识别。") }
                guard !words.isEmpty || children != nil else { throw CaddyProxyError("第 \(start.line) 行格式无效。") }
                result.append(.init(words: words, children: children, start: start.start, end: end, line: start.line))
            }
            guard !nested else { throw CaddyProxyError("配置块未闭合，文件未修改。") }
            return result
        }
    }
}
