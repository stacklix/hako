import Foundation

enum ShareInvestmentAssistant {
    @MainActor
    static func enqueue(item: HakoShareItem, images: [HakoSharedImage], inbox: HakoShareInbox) throws {
        try HakoShareAssistantTransfer.enqueue(item: item, images: images, inbox: inbox)
    }
}
