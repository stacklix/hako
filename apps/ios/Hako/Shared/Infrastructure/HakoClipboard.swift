import UIKit

@MainActor enum HakoClipboard {
    // Explicit copy actions write only to the system pasteboard.
    static func copy(_ text: String, localOnly: Bool = false, expirationDate: Date? = nil) {
        var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: localOnly]
        if let expirationDate { options[.expirationDate] = expirationDate }
        UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: options)
    }
}
