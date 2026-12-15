import SwiftUI

enum Theme {
    static let accent = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(red: 0.36, green: 0.80, blue: 0.76, alpha: 1) : NSColor(red: 0.04, green: 0.46, blue: 0.45, alpha: 1) })
    static let listening = Color(nsColor: .systemRed)
    static let caution = Color(nsColor: .systemOrange)
    static let surface = Color.primary.opacity(0.06)
}

extension View {
    /// A block that asks for or explains something.
    func card(_ tint: Color? = nil) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(tint.map { $0.opacity(0.12) } ?? Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder((tint ?? .primary).opacity(tint == nil ? 0.06 : 0.35)))
    }
}

/// Main action in a card. Draws itself, because system buttons go grey in a panel that never becomes active.
struct FilledButton: ButtonStyle {
    var color = Theme.accent
    var wide = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.callout.weight(.semibold))
            .foregroundStyle(scheme == .dark ? Color.black.opacity(0.85) : .white)
            .frame(maxWidth: wide ? .infinity : nil)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(color.opacity(c.isPressed ? 0.75 : 1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
    }
}

struct QuietButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.callout.weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color.primary.opacity(c.isPressed ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
    }
}

struct IconButton: View {
    let symbol: String, label: String
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(over ? .primary : .secondary)
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(over ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { over = $0 }.help(label).accessibilityLabel(label)
    }
}

/// Separate from the model, so that ten updates a second redraw only the wave.
final class Meter: ObservableObject {
    @Published private(set) var level = 0.0
    private(set) var tick = 0
    func show(_ new: Double) {
        guard new != level || new > 0 else { return }
        tick += 1
        level = new
    }
}

/// Flat while it is quiet, and moves with the voice.
struct Wave: View {
    @ObservedObject var meter: Meter
    var color: Color
    var height: CGFloat = 22
    private static let shape = [0.45, 0.75, 1, 0.8, 0.5]

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<Wave.shape.count, id: \.self) { i in
                Capsule().fill(color).frame(width: 3, height: bar(i))
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.12), value: meter.tick)
        .accessibilityHidden(true)
    }

    private func bar(_ i: Int) -> CGFloat {
        let wobble = 0.65 + 0.35 * sin(Double(meter.tick) * 1.3 + Double(i) * 2.1)
        return 4 + (height - 4) * meter.level.squareRoot() * Wave.shape[i] * wobble
    }
}

/// The drop, or the wave while the microphone is open.
struct Mark: View {
    @ObservedObject var model: Model
    var size: CGFloat
    var body: some View {
        if model.listening, !model.transcribing { Wave(meter: model.meter, color: model.state.color, height: size).frame(width: 26) }
        else { Drop(color: model.state.color, moving: model.state.moving).frame(width: size, height: size) }
    }
}

/// The assistant's mark: a drop of fluid that moves only while something is happening.
struct Drop: View {
    var color: Color
    var moving: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving || still)) { t in
            DropShape(phase: moving && !still ? t.date.timeIntervalSinceReferenceDate : 0, depth: moving ? 0.13 : 0.07)
                .fill(LinearGradient(colors: [color, color.opacity(0.65)], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .accessibilityHidden(true)
    }
}

private struct DropShape: Shape {
    var phase: Double, depth: Double
    func path(in r: CGRect) -> Path {
        var p = Path()
        let radius = min(r.width, r.height) / 2
        for i in 0..<72 {
            let a = Double(i) / 72 * 2 * .pi
            let k = 1 - depth + depth * (0.6 * sin(3 * a + phase * 2.2) + 0.4 * sin(2 * a - phase * 1.5 + 1))
            let at = CGPoint(x: r.midX + cos(a) * radius * k, y: r.midY + sin(a) * radius * k)
            if i == 0 { p.move(to: at) } else { p.addLine(to: at) }
        }
        p.closeSubpath()
        return p
    }
}
