import SwiftUI

/// Loading placeholders keep the same geometry as the values they replace.
struct InvestmentSkeletonLine: View {
    var width: CGFloat? = nil
    var height: CGFloat = 12
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: min(6, height / 3))
            .fill(Color.primary.opacity(0.07))
            .overlay {
                if animated && !reduceMotion {
                    GeometryReader { geometry in
                        LinearGradient(colors: [.clear, Color.primary.opacity(0.045), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .phaseAnimator([false, true]) { content, phase in
                                content.offset(x: phase ? geometry.size.width : -geometry.size.width)
                            } animation: { _ in .easeInOut(duration: 1.3) }
                    }
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: min(6, height / 3)))
            .accessibilityHidden(true)
    }
}

struct InvestmentLoadingPlaceholder: ViewModifier {
    let isLoading: Bool
    var width: CGFloat = 120
    var height: CGFloat = 18
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(isLoading ? 0 : 1)
            .overlay(alignment: .leading) {
                if isLoading {
                    InvestmentSkeletonLine(width: width, height: height, animated: animated)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isLoading)
            .accessibilityHidden(isLoading)
    }
}

struct InvestmentLoadingStatus: View {
    let status: InvestmentRefreshStatus?
    var isUpdating = false
    var failed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var text: AttributedString {
        var text = AttributedString(InvestmentRefreshStatus.displayText(status, isUpdating: isUpdating, failed: failed))
        if let detail = status?.detail, let range = text.range(of: detail) {
            text[range].foregroundColor = .accentColor
        }
        return text
    }

    var body: some View {
        HStack(alignment: .top, spacing: 5) {
            Group {
                if failed {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary)
                } else if status != nil || isUpdating {
                    if reduceMotion {
                        Image(systemName: "circle.dotted").foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.mini).tint(.accentColor)
                    }
                } else {
                    Circle().fill(InvestmentTrendStyle.tint(Decimal(1))).frame(width: 5, height: 5)
                }
            }
            .frame(width: 12, height: 12).padding(.top, 2).accessibilityHidden(true)
            Text(text).foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true).minimumScaleFactor(0.8)
                .multilineTextAlignment(.trailing)
        }
        .font(.caption2)
        .accessibilityElement(children: .combine)
    }
}

struct InvestmentTrendPlaceholder: View {
    var animated = true

    var body: some View {
        ZStack {
            HStack(spacing: 10) {
                VStack {
                    ForEach(0..<4) { index in
                        InvestmentSkeletonLine(width: 24, height: 8, animated: animated)
                        if index < 3 { Spacer(minLength: 0) }
                    }
                }.padding(.vertical, 10)
                ZStack {
                    VStack {
                        ForEach(0..<4) { index in
                            Rectangle().fill(HakoStyle.line).frame(height: 0.5)
                            if index < 3 { Spacer(minLength: 0) }
                        }
                    }.padding(.vertical, 10)
                    GeometryReader { geometry in
                        HStack(alignment: .bottom, spacing: 6) {
                            ForEach(0..<8) { index in
                                InvestmentSkeletonLine(height: geometry.size.height * (0.2 + CGFloat(index / 2) * 0.18), animated: animated)
                            }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }.padding(.top, 20).padding(.bottom, 14).opacity(0.65)
                }
            }
            Text("正在准备历史趋势").font(.caption2).foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(HakoStyle.card.opacity(0.95), in: Capsule())
        }
        .frame(height: 171)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在准备历史趋势")
    }
}

struct InvestmentLoadingReadout: View {
    var animated = true
    var body: some View {
        HStack {
            InvestmentSkeletonLine(width: 84, height: 9, animated: animated)
            Spacer(minLength: 12)
            InvestmentSkeletonLine(width: 132, height: 9, animated: animated)
        }.frame(height: 18)
    }
}

struct InvestmentCalendarPlaceholder: View {
    var animated = true
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            InvestmentSkeletonLine(width: 92, height: 11, animated: animated)
            InvestmentSkeletonLine(width: 155, height: 25, animated: animated)
            ForEach(0..<5) { _ in
                HStack(spacing: 6) {
                    ForEach(0..<7) { _ in
                        InvestmentSkeletonLine(height: 32, animated: animated)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在准备盈亏日历")
    }
}
