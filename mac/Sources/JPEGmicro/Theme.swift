import AppKit
import SwiftUI

// hardware-ui device form: a warm grey faceplate, a dark recessed screen, and
// signal orange for saved bytes and the active setting, nothing else.

enum Theme {
    static let face = dyn(0xE7E5DF, 0x2B2B2A)
    static let groove = dyn(0xC9C5BC, 0x444442)
    static let ink = dyn(0x1B1B1A, 0xECEAE4)
    static let dim = dyn(0x66635D, 0x9A978F)
    static let screen = dyn(0x1A1B1D, 0x17181A)
    static let edge = dyn(0x9C9890, 0x0E0E0F)
    /// A key that can't be pressed: quiet, but still legible on both faces.
    static let off = dyn(0xA29E96, 0x6B6964)

    static let screenText = fixed(0xE6E4DE)
    static let screenDim = fixed(0x828488)
    static let segOff = fixed(0x2C2E32)
    static let segKept = fixed(0x9A9DA3)
    static let accent = fixed(0xFF6A1F)
    /// Text on the accent, dark in both themes.
    static let onAccent = fixed(0x1B1B1A)
    /// A pink-red, far enough from the orange to tell apart in adjacent rows.
    static let error = fixed(0xFF5C7A)

    private static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            rgb(a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
    }

    private static func fixed(_ hex: UInt32) -> Color { Color(nsColor: rgb(hex)) }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Font {
    /// The faceplate's printed type.
    static func din(_ size: CGFloat) -> Font { .custom("DINAlternate-Bold", size: size) }
    /// Data on the screen.
    static func mono(_ size: CGFloat) -> Font { .system(size: size, design: .monospaced) }
}

extension Text {
    /// A label printed on the faceplate.
    func printed(_ size: CGFloat = 10, _ tracking: CGFloat = 1.4) -> some View {
        font(.din(size)).tracking(tracking).foregroundStyle(Theme.dim).lineLimit(1)
    }
}

/// A control with its label printed under it. Every label sits on one baseline.
struct Control<Content: View>: View {
    var label = ""
    var top: CGFloat = 0
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            content.padding(.top, top)
            Spacer(minLength: 0)
            Text(label).printed().frame(height: 14)
        }
        .frame(height: 76)
    }
}

/// The three-position STRICTNESS switch. The chosen position lights up.
struct StrictnessSwitch: View {
    @Binding var value: Strictness
    private let segment: CGFloat = 84

    var body: some View {
        // The frame and dividers sit between segments, never on them, so the lit
        // position keeps the same 2 pt gap to every line around it.
        HStack(spacing: 0) {
            ForEach(Array(Strictness.allCases.enumerated()), id: \.offset) { i, s in
                let on = s == value
                if i > 0 { Theme.ink.frame(width: 1, height: 22) }
                Button { value = s } label: {
                    Text(s.rawValue.uppercased()).font(.din(11)).tracking(1)
                        .foregroundStyle(on ? Theme.onAccent : Theme.ink)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: 2).fill(on ? Theme.accent : .clear))
                        .padding(2)
                        .frame(width: segment, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(s.rawValue.capitalized)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(1)
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.ink, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Strictness")
    }
}

/// An arc knob for MIN SAVING: drag up or down, arrow keys when focused, double-click resets.
struct Knob: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let reset: Double
    @State private var dragged: CGFloat = 0
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 2) {
            Canvas { ctx, size in draw(ctx, size) }
                .frame(width: 42, height: 42)
                .contentShape(Circle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        set(value - Double(g.translation.height - dragged) * 0.15)
                        dragged = g.translation.height
                    }
                    .onEnded { _ in dragged = 0; set(value.rounded()) })
                .simultaneousGesture(TapGesture(count: 2).onEnded { set(reset) })
                // Focus comes from keyboard navigation only, so the ring never shows at launch.
                .focusable(interactions: .activate)
                .focusEffectDisabled()
                .focused($focused)
                .overlay { if focused { Circle().stroke(Theme.accent, lineWidth: 1.5).frame(width: 45, height: 45) } }
                .onKeyPress(keys: [.upArrow, .rightArrow]) { _ in set(value.rounded() + 1); return .handled }
                .onKeyPress(keys: [.downArrow, .leftArrow]) { _ in set(value.rounded() - 1); return .handled }
            Text("\(Int(value.rounded()))%").font(.mono(12)).foregroundStyle(Theme.ink)
        }
        .help("Replace a file only if it gets at least \(Int(value.rounded()))% smaller. Drag up or down; double-click resets.")
        .accessibilityRepresentation {
            Slider(value: $value, in: range, step: 1) { Text("Minimum saving") }
        }
    }

    private func set(_ v: Double) { value = min(max(v, range.lowerBound), range.upperBound) }

    /// A 270° sweep with the gap at the bottom, as on a hardware pot.
    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let r = size.width / 2 - 2
        let t = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
        let start = Angle.radians(.pi * 0.75), sweep = Double.pi * 1.5
        func arc(_ to: Double) -> Path {
            Path { p in p.addArc(center: c, radius: r, startAngle: start, endAngle: .radians(start.radians + sweep * to), clockwise: false) }
        }
        ctx.stroke(arc(1), with: .color(Theme.groove), lineWidth: 3)
        if t > 0 { ctx.stroke(arc(t), with: .color(Theme.accent), lineWidth: 3) }
        let body = r - 6
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - body, y: c.y - body, width: body * 2, height: body * 2)), with: .color(Theme.ink))
        let a = start.radians + sweep * t
        let d = CGPoint(x: cos(a), y: sin(a))
        var pointer = Path()
        pointer.move(to: CGPoint(x: c.x + 0.3 * body * d.x, y: c.y + 0.3 * body * d.y))
        pointer.addLine(to: CGPoint(x: c.x + (body - 2.5) * d.x, y: c.y + (body - 2.5) * d.y))
        ctx.stroke(pointer, with: .color(Theme.face), lineWidth: 2.5)
    }
}

/// A square hardware key with its legend printed on it.
struct HardwareKey: View {
    let legend: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) { Text(legend) }
            .buttonStyle(KeyStyle(enabled: enabled))
            .disabled(!enabled)
    }
}

private struct KeyStyle: ButtonStyle {
    let enabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        let ink = enabled ? Theme.ink : Theme.off
        return configuration.label
            .font(.din(11)).tracking(1.2).foregroundStyle(ink)
            .frame(width: 64, height: 24)
            .background(RoundedRectangle(cornerRadius: 3).fill(configuration.isPressed ? Theme.groove : .clear))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(ink, lineWidth: 1))
            .contentShape(Rectangle())
    }
}

/// The total saved, in orange digits.
struct SavedReadout: View {
    let bytes: Int
    let pct: Double

    var body: some View {
        HStack {
            Text(bytes > 0 ? formatSize(bytes) : "0").font(.mono(20)).foregroundStyle(bytes > 0 ? Theme.accent : Theme.screenDim)
            Spacer()
            if bytes > 0 { Text("\(Int(pct.rounded()))%").font(.mono(12)).foregroundStyle(Theme.screenDim) }
        }
        .padding(.horizontal, 12)
        .frame(width: 176, height: 40)
        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.screen))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.edge))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Saved")
    }
}

/// "722 KB" or "3.4 MB", in decimal units, as the engine prints sizes.
func formatSize(_ bytes: Int) -> String {
    let units = ["B", "KB", "MB", "GB"]
    var v = Double(bytes), unit = 0
    while v >= 1000, unit < units.count - 1 { v /= 1000; unit += 1 }
    switch unit {
    case 0: return "\(bytes) B"
    case 1: return String(format: "%.0f KB", v)
    default: return String(format: "%.1f %@", v, units[unit])
    }
}
