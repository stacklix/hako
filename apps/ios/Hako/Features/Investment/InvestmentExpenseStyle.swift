import SwiftUI

extension ExpenseColor {
    var pickerColor: CGColor {
        CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    init?(pickerColor: CGColor) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let channels = pickerColor.converted(to: space, intent: .defaultIntent, options: nil)?.components,
              channels.count >= 3 else { return nil }
        func byte(_ component: CGFloat) -> UInt32 {
            UInt32((min(1, max(0, component)) * 255).rounded())
        }
        self.init(byte(channels[0]) << 16 | byte(channels[1]) << 8 | byte(channels[2]))
    }

    // Keep the chosen sRGB fill even for pure white or black.
    var contrastingInk: Color {
        func linear(_ channel: UInt32) -> Double {
            let x = Double(channel & 255) / 255
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb >> 16) + 0.7152 * linear(rgb >> 8) + 0.0722 * linear(rgb)
        return luminance > 0.179 ? .black : .white
    }
}

extension ExpenseLabel {
    struct Swatch: Identifiable {
        let name: String
        let value: ExpenseColor
        let tint: Color
        var id: ExpenseColor { value }

        init(_ name: String, _ value: ExpenseColor, _ tint: Color) {
            self.name = name
            self.value = value
            self.tint = tint
        }

        init(_ name: String, light: UInt32, dark: UInt32) {
            self.init(name, ExpenseColor(light), HakoStyle.adaptive(light, dark))
        }
    }

    static let colors: [Swatch] = [
        Swatch("橙色", .orange, .orange),
        Swatch("蓝色", .blue, .blue),
        Swatch("紫色", .purple, .purple),
        Swatch("棕色", .brown, .brown),
        Swatch("青色", .teal, .teal),
        Swatch("粉色", .pink, .pink),
        Swatch("红色", .red, .red),
        Swatch("灰色", .gray, .gray),
        Swatch("靛蓝色", .indigo, .indigo),
        Swatch("天蓝色", .cyan, .cyan),
        Swatch("金黄色", light: 0x966300, dark: 0xFFD43B),
        Swatch("黄绿色", light: 0x587000, dark: 0xBAE34F),
        Swatch("草绿色", light: 0x167438, dark: 0x52D66A),
        Swatch("薄荷绿", light: 0x00745B, dark: 0x53E6B3),
        Swatch("孔雀蓝", light: 0x00667C, dark: 0x4AA7BB),
        Swatch("珊瑚色", light: 0xB5412B, dark: 0xFF896C),
        Swatch("玫瑰色", light: 0xA5286D, dark: 0xF589BF),
        Swatch("薰衣草紫", light: 0x7541BE, dark: 0xBF99FF),
        Swatch("沙色", light: 0x816542, dark: 0xE6CA97),
        Swatch("蓝灰色", light: 0x4E607C, dark: 0x9CB4D9)
    ]
    static let icons: [(id: String, title: String, symbol: String)] = [
        ("meal", "日常餐饮", "fork.knife"), ("transit", "日常交通", "tram"),
        ("household", "居家生活", "cart"), ("housing", "住房物业", "house.fill"),
        ("vehicle", "车辆支出", "car"), ("shopping", "个人购物", "bag"),
        ("child", "子女养育", "figure.child"), ("health", "医疗健康", "cross"),
        ("study", "教育培训", "book"), ("software", "软件服务", "laptopcomputer"),
        ("game", "休闲娱乐", "gamecontroller"), ("vacation", "旅行度假", "beach.umbrella"),
        ("homecoming", "探亲返乡", "airplane.departure"), ("gift", "人情往来", "gift"),
        ("work", "工作支出", "briefcase"), ("parcel", "其他支出", "shippingbox"),
        ("clothing", "服饰", "tshirt"), ("drink", "饮品", "cup.and.saucer"),
        ("home", "居家", "house"), ("movie", "电影", "movieclapper"),
        ("device", "数码设备", "iphone"), ("travel", "旅行", "suitcase"),
        ("sport", "运动", "dumbbell"), ("other", "其他", "ellipsis.circle")
    ]
    private var preset: Swatch? { Self.colors.first { $0.value == color } }
    var tint: Color { preset?.tint ?? Color(cgColor: color.pickerColor) }
    var badgeInk: Color { preset?.tint ?? color.contrastingInk }
    var badgeFill: Color { preset?.tint.opacity(0.12) ?? Color(cgColor: color.pickerColor) }
    var symbol: String {
        Self.icons.first { $0.id == icon }?.symbol ?? "tag"
    }
}

struct ExpenseBadge: View {
    let label: ExpenseLabel
    var body: some View {
        Image(systemName: label.symbol).font(.system(size: 17, weight: .medium))
            .foregroundStyle(label.badgeInk).frame(width: 38, height: 38)
            .background(label.badgeFill, in: Circle()).accessibilityHidden(true)
    }
}

struct ExpenseChips: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        return CGSize(width: width, height: positions(width, subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, positions(bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       proposal: ProposedViewSize(frame.size))
        }
    }

    private func positions(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        return subviews.map { item in
            let size = item.sizeThatFits(.init(width: min(width, item.sizeThatFits(.unspecified).width), height: nil))
            if x > 0, x + size.width > width { x = 0; y += height + 5; height = 0 }
            let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            x += size.width + 6; height = max(height, size.height)
            return frame
        }
    }
}

struct ExpenseSummary: View {
    let data: ExpenseMonth
    let editBudget: () -> Void
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let current = data.month == ExpenseMonth.key()
        let today = ExpenseMonth.dateKey(.now)
        let subtotal = data.entries.filter { $0.day == today }.reduce(0) { $0 + $1.cents }
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(current ? "本月支出" : data.monthTitle + "支出").font(.subheadline)
                Spacer(minLength: 4)
                Button(action: editBudget) {
                    HStack(spacing: 4) {
                        Text(data.budget?.configured == true ? "预算设置" : "设置预算")
                        Image(systemName: "chevron.right").font(.caption2)
                    }.font(.subheadline.weight(.medium)).padding(.horizontal, 11).padding(.vertical, 6)
                        .background(HakoStyle.card.opacity(0.82), in: Capsule())
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Text(ExpenseEntry.amount(data.total)).font(.system(size: 34, weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.6)
            if data.month > ExpenseMonth.key() {
                Text(data.budgetSource == data.month ? "已单独设置下月预算" :
                     (data.budget?.configured == true ? "自动沿用本月预算" : "下月尚未设置预算"))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(alignment: .top, spacing: 22) {
                    metric(current ? "今天" : "当月笔数", current ? ExpenseEntry.amount(subtotal) : "\(data.entries.count) 笔")
                    metric("日均", ExpenseEntry.amount(data.dailyAverage()))
                }.padding(.top, 9)
            }
            if let usage = data.monthlyUsage {
                Divider().padding(.vertical, 7)
                ExpenseMonthlyProgress(usage: usage)
                HStack {
                    Text("月总预算 " + ExpenseEntry.amount(usage.limit))
                    Spacer()
                    if let allowance = data.dailyAllowance() {
                        Text("每天可用 " + ExpenseEntry.amount(allowance))
                    } else { Text("已结束") }
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit().foregroundStyle(HakoStyle.text)
        .frame(maxWidth: .infinity, alignment: .leading).padding(19)
        .background(alignment: .trailing) {
            GeometryReader { proxy in
                landscape.frame(width: proxy.size.width * 0.55, height: min(165, proxy.size.height))
                    .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .background(HakoStyle.adaptive(0xe5f3ed, 0x183830))
        .clipShape(RoundedRectangle(cornerRadius: 17))
    }

    private func metric(_ title: String, _ amount: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(amount).font(.subheadline.weight(.semibold))
        }
    }

    private var landscape: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 200, y: size.height / 166)
            context.fill(Path(ellipseIn: CGRect(x: 102, y: 29, width: 40, height: 40)), with: .color(Color.orange.opacity(0.62)))
            func hill(_ left: CGFloat, _ right: CGFloat, _ bend: CGFloat, _ color: Color) {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: left))
                path.addCurve(to: CGPoint(x: 200, y: right), control1: CGPoint(x: 72, y: left - bend),
                              control2: CGPoint(x: 120, y: right + bend))
                path.addLine(to: CGPoint(x: 200, y: 166))
                path.addLine(to: CGPoint(x: 0, y: 166))
                path.closeSubpath()
                context.fill(path, with: .color(color))
            }
            hill(85, 43, 69, Color(red: 0.72, green: 0.86, blue: 0.80))
            hill(91, 63, 45, Color(red: 0.56, green: 0.79, blue: 0.72))
            hill(110, 76, 52, Color(red: 0.37, green: 0.68, blue: 0.61))
            hill(146, 85, 35, Color(red: 0.20, green: 0.53, blue: 0.47))
            let pine = Color(red: 0.13, green: 0.42, blue: 0.39)
            hill(184, 117, 46, pine)
            for (x,h) in [(181,54),(164,37),(151,27),(60,20)] {
                var tree = Path()
                for i in 0...2 {
                    let top = 130 - h + i * h / 4, radius = h / 9 + i * 2
                    tree.move(to: CGPoint(x: x, y: top))
                    tree.addLine(to: CGPoint(x: x - radius, y: top + h / 2))
                    tree.addLine(to: CGPoint(x: x + radius, y: top + h / 2))
                    tree.closeSubpath()
                }
                context.fill(tree, with: .color(pine))
            }
            var road = Path()
            road.move(to: CGPoint(x: 78, y: 166))
            road.addCurve(to: CGPoint(x: 144, y: 110), control1: CGPoint(x: 185, y: 131), control2: CGPoint(x: 64, y: 130))
            road.addCurve(to: CGPoint(x: 106, y: 166), control1: CGPoint(x: 88, y: 130), control2: CGPoint(x: 193, y: 129))
            context.fill(road, with: .color(Color(red: 0.83, green: 0.9, blue: 0.79)))
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.62)],
                             startPoint: .leading, endPoint: .trailing))
        .opacity(scheme == .dark ? 0.65 : 1).accessibilityHidden(true)
    }
}
