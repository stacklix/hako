import Foundation

@MainActor private final class ClipboardRenderer: HakoTerminalRendering {
    var output = Data()
    func reset() { output.removeAll() }
    func feed(_ bytes: Data) { output.append(bytes) }
    func focus() { }
    func blur() { }
    func key(_ key: String) { }
}

@main struct HakoTerminalClipboardTests {
    @MainActor static func main() {
        let copy = "\u{1b}]52;c;\(Data("复制测试".utf8).base64EncodedString())"
        // Every byte boundary is a possible SSH frame boundary, including the
        // selector, Base64, BEL and the two-byte string terminator.
        for terminator in ["\u{07}", "\u{1b}\\"] {
            let command = Data((copy + terminator).utf8)
            for boundary in 0...command.count {
                let display = HakoTerminalDisplay()
                let live = ClipboardRenderer()
                display.attach(live)
                display.append(Data("before".utf8))
                display.append(command.prefix(boundary))
                display.append(command.dropFirst(boundary))
                display.append(Data("after".utf8))
                precondition(live.output == Data("before".utf8) + command + Data("after".utf8),
                    "Live copy requests must reach the terminal unchanged")
                precondition(display.bytes == Data("beforeafter".utf8), "Copy payloads must not enter replay history")
                let reopened = ClipboardRenderer()
                display.attach(reopened)
                precondition(reopened.output == Data("beforeafter".utf8), "Reopening must not replay clipboard writes")
            }
        }
        let display = HakoTerminalDisplay(limit: 32)
        let live = ClipboardRenderer()
        display.attach(live)
        let ordinary = Data("\u{1b}[31m中文\u{1b}[0m\u{1b}]0;title\u{07}\u{1b}]8;;https://example.com\u{1b}\\link\u{1b}]8;;\u{1b}\\".utf8)
        for byte in ordinary { display.append(Data([byte])) }
        precondition(live.output == ordinary && display.bytes == ordinary.suffix(32),
            "Colors, Unicode, window titles and hyperlinks must survive chunked output")
        display.append(Data((copy + "\u{07}" + copy + "\u{1b}\\").utf8))
        precondition(display.bytes == ordinary.suffix(32), "Consecutive writes must not enter the bounded buffer")
        display.append(Data("\u{1b}]52;c;unfinished".utf8))
        display.beginSession()
        display.append(Data("new session".utf8))
        precondition(display.bytes == Data("new session".utf8), "A new SSH session must clear partial clipboard commands")
        print("PASS: live clipboard delivery, split OSC 52 frames, replay isolation, terminal escapes and session reset")
    }
}
