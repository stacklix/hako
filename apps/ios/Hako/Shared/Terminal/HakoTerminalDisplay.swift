import Foundation

@MainActor protocol HakoTerminalRendering: AnyObject {
    func reset()
    func feed(_ bytes: Data)
    func focus()
    func blur()
    func key(_ key: String)
}

// Own output independently of SwiftUI's UIKit view lifetime. Nothing here is
// persisted or logged, and output replay never sends input back to the server.
@MainActor final class HakoTerminalDisplay {
    private weak var renderer: (any HakoTerminalRendering)?
    private(set) var bytes = Data()
    private let limit: Int
    private var replay = HakoTerminalReplay()
    init(limit: Int = 1_048_576) { self.limit = max(1, limit) }
    func isAttached(_ renderer: any HakoTerminalRendering) -> Bool { self.renderer === renderer }
    func attach(_ renderer: any HakoTerminalRendering) {
        self.renderer = renderer
        renderer.reset()
        if !bytes.isEmpty { renderer.feed(bytes) }
    }
    func detach(_ renderer: any HakoTerminalRendering) {
        guard isAttached(renderer) else { return }
        renderer.blur(); self.renderer = nil
    }
    func beginSession() { bytes.removeAll(); replay = HakoTerminalReplay(); renderer?.reset() }
    func append(_ value: Data) {
        // Live OSC 52 reaches the terminal delegate, but must never be retained
        // and executed again when SwiftUI recreates the terminal view.
        bytes.append(replay.append(value))
        if bytes.count > limit { bytes.removeFirst(bytes.count - limit) }
        renderer?.feed(value)
    }
    func focus() { renderer?.focus() }
    func blur() { renderer?.blur() }
    func key(_ key: String) { renderer?.key(key) }
}

private struct HakoTerminalReplay {
    private enum State {
        case text, escape, clipboardPrefix(Int), osc(discard: Bool), oscEscape(discard: Bool)
    }
    private var state = State.text
    private let clipboardPrefix: [UInt8] = [0x35, 0x32, 0x3b] // 52;

    mutating func append(_ bytes: Data) -> Data {
        var output = Data()
        for byte in bytes {
            switch state {
            case .text:
                if byte == 0x1b { state = .escape }
                else { output.append(byte) }
            case .escape:
                if byte == 0x5d { state = .clipboardPrefix(0) } // ESC ]
                else {
                    output.append(0x1b)
                    if byte != 0x1b { output.append(byte); state = .text }
                }
            case .clipboardPrefix(let count):
                if byte == clipboardPrefix[count] {
                    state = count == 2 ? .osc(discard: true) : .clipboardPrefix(count + 1)
                } else {
                    output.append(contentsOf: [0x1b, 0x5d])
                    output.append(contentsOf: clipboardPrefix.prefix(count))
                    output.append(byte)
                    state = nextOSCState(byte, discard: false)
                }
            case .osc(let discard):
                if !discard { output.append(byte) }
                state = nextOSCState(byte, discard: discard)
            case .oscEscape(let discard):
                if !discard { output.append(byte) }
                state = byte == 0x5c ? .text : nextOSCState(byte, discard: discard) // ESC \
            }
        }
        return output
    }

    private func nextOSCState(_ byte: UInt8, discard: Bool) -> State {
        if byte == 0x07 { return .text } // BEL
        return byte == 0x1b ? .oscEscape(discard: discard) : .osc(discard: discard)
    }
}
