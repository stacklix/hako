import SwiftUI
import UIKit

/// A single editable text row: labels/empty space extend focus without
/// replacing the text field's native cursor, selection or editing gestures.
struct HakoFormTextInput: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .default
    var lineLimit: ClosedRange<Int> = 1...5
    var secure = false
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Group {
                if secure { SecureField(placeholder, text: $text).focused($focused).privacySensitive() }
                else { TextField(placeholder, text: $text, axis: .vertical).lineLimit(lineLimit).focused($focused) }
            }
            .keyboardType(keyboard)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .accessibilityLabel(title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background { HakoFormInputFocusRegion(enabled: enabled) }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { if enabled { focused = true } })
        .listRowInsets(EdgeInsets())
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
        .onChange(of: enabled) { _, value in if !value { focused = false } }
    }
}

// Geometry-only markers keep the entire editable row outside background dismissal.
// They do not receive touches or replace native cursor/selection gestures.
private struct HakoFormInputFocusRegion: UIViewRepresentable {
    let enabled: Bool
    func makeUIView(context: Context) -> HakoFormInputFocusRegionView { HakoFormInputFocusRegionView() }
    func updateUIView(_ view: HakoFormInputFocusRegionView, context: Context) { view.editable = enabled }
}

extension View {
    func hakoFormInputFocusRegion(enabled: Bool) -> some View {
        background { HakoFormInputFocusRegion(enabled: enabled) }
    }
}

private final class HakoFormInputFocusRegionView: UIView {
    static let regions = NSHashTable<HakoFormInputFocusRegionView>.weakObjects()
    var editable = true
    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        Self.regions.add(self)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Opt in per form. A non-cancelling recognizer observes only taps outside editable rows.
struct HakoFormKeyboardDismissal: UIViewRepresentable {
    func makeUIView(context: Context) -> Region { Region() }
    func updateUIView(_ view: Region, context: Context) { }
    static func dismantleUIView(_ view: Region, coordinator: ()) { view.detach() }

    final class Region: UIView, UIGestureRecognizerDelegate {
        private weak var attachedWindow: UIWindow?
        private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            tap.cancelsTouchesInView = false
            tap.delegate = self
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            attachedWindow = window
            window?.addGestureRecognizer(tap)
        }
        func detach() { attachedWindow?.removeGestureRecognizer(tap); attachedWindow = nil }
        @objc private func dismissKeyboard() { window?.endEditing(true) }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window, bounds.contains(touch.location(in: self)) else { return false }
            var target = touch.view
            while let view = target {
                if view is UITextField || view is UITextView { return false }
                target = view.superview
            }
            return !HakoFormInputFocusRegionView.regions.allObjects.contains { region in
                region.editable && region.window === window && !region.isHidden && region.alpha > 0
                    && region.bounds.contains(touch.location(in: region))
            }
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
    }
}
