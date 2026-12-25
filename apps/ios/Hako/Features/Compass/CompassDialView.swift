import SwiftUI

struct CompassDialView: View, Animatable {
    var rotation: Double
    var available: Bool
    var animatableData: Double {
        get { rotation }
        set { rotation = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 320
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            func point(_ degrees: Double, _ radius: Double) -> CGPoint {
                let radians = (degrees - 90) * .pi / 180
                return CGPoint(x: center.x + radius * scale * cos(radians),
                               y: center.y + radius * scale * sin(radians))
            }
            func line(_ start: CGPoint, _ end: CGPoint, color: Color, width: Double) {
                var path = Path(); path.move(to: start); path.addLine(to: end)
                context.stroke(path, with: .color(color), lineWidth: width * scale)
            }
            let rotation = available ? self.rotation : 0
            line(point(0, 106), point(180, 106), color: .secondary.opacity(0.14), width: 1)
            line(point(90, 106), point(270, 106), color: .secondary.opacity(0.14), width: 1)
            for degrees in stride(from: 0, to: 360, by: 3) {
                let major = degrees % 30 == 0, middle = degrees % 15 == 0
                line(point(Double(degrees) - rotation, major ? 129 : middle ? 133 : 138),
                     point(Double(degrees) - rotation, 148),
                     color: major ? .primary.opacity(available ? 0.9 : 0.25) : .secondary.opacity(available ? 0.55 : 0.2),
                     width: major ? 1.6 : 1)
                if major {
                    let cardinal = degrees % 90 == 0
                    let label = cardinal ? ["北", "东", "南", "西"][degrees / 90] : String(degrees)
                    context.draw(Text(label)
                        .font(.system(size: (cardinal ? 22 : 14) * scale, weight: cardinal ? .medium : .regular))
                        .foregroundColor((degrees == 0 && available ? Color.red : cardinal ? Color.primary : Color.secondary)
                            .opacity(available ? 1 : 0.35)), at: point(Double(degrees) - rotation, cardinal ? 99 : 112))
                }
            }
            var marker = Path()
            marker.move(to: CGPoint(x: center.x - 5 * scale, y: center.y - 155 * scale))
            marker.addLine(to: CGPoint(x: center.x, y: center.y - 142 * scale))
            marker.addLine(to: CGPoint(x: center.x + 5 * scale, y: center.y - 155 * scale))
            marker.closeSubpath()
            context.fill(marker, with: .color(.primary))
            if available {
                for north in [true, false] {
                    var needle = Path()
                    needle.move(to: point((north ? 0 : 180) - rotation, 76))
                    needle.addLine(to: point(90 - rotation, 7))
                    needle.addLine(to: center)
                    needle.addLine(to: point(270 - rotation, 7))
                    needle.closeSubpath()
                    context.fill(needle, with: .color(north ? .red : .secondary.opacity(0.5)))
                }
                let dot = Path(ellipseIn: CGRect(x: center.x - 4 * scale, y: center.y - 4 * scale,
                                                width: 8 * scale, height: 8 * scale))
                context.fill(dot, with: .color(Color(uiColor: .systemGroupedBackground)))
                context.stroke(dot, with: .color(.primary), lineWidth: 1.5 * scale)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
