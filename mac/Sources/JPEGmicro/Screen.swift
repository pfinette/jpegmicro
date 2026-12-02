import AppKit
import SwiftUI

/// The recessed screen: one track per file, or what to do when there are none.
struct ScreenView: View {
    let dropping: Bool
    private var engine = Engine.shared

    init(dropping: Bool) { self.dropping = dropping }

    var body: some View {
        let rows = engine.rows
        Group {
            if rows.isEmpty {
                VStack(spacing: 14) {
                    Text(dropping ? "RELEASE TO SHRINK" : "DROP PHOTOS OR FOLDERS").font(.mono(15)).tracking(2)
                        .foregroundStyle(dropping ? Theme.accent : Theme.screenText)
                    VStack(spacing: 6) {
                        Text("Each JPEG gets as small as it can without looking different.")
                        Text("Or press ⌘O to choose them.")
                    }
                    .font(.mono(11)).foregroundStyle(Theme.screenDim)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let largest = max(rows.map(\.size).max() ?? 1, 1)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { Track(row: $0, largest: largest) }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
                .scrollIndicators(.automatic)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .overlay {
                    if dropping {
                        Text("RELEASE TO ADD").font(.mono(15)).tracking(2).foregroundStyle(Theme.accent)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.screen.opacity(0.86))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.screen))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(dropping ? Theme.accent : Theme.edge, lineWidth: dropping ? 2 : 1))
    }
}

/// One file: its name, an LED meter as long as the original, then sizes or status.
struct Track: View {
    let row: Row
    let largest: Int

    var body: some View {
        HStack(spacing: 16) {
            Text(row.name).font(.mono(12)).foregroundStyle(Theme.screenText).lineLimit(1).truncationMode(.middle)
                .frame(width: 174, alignment: .leading)
            Meter(fraction: Double(row.size) / Double(largest), kept: kept, lit: lit)
                .frame(height: 10)
            trailing.frame(width: 190, alignment: .trailing)
        }
        .frame(height: 26)
        .contentShape(Rectangle())
        .help(tip)
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.path)]) }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var trailing: some View {
        switch row.status {
        case .queued: Text("QUEUED").font(.mono(12)).foregroundStyle(Theme.screenDim)
        case .working: Text("WORKING").font(.mono(12)).foregroundStyle(Theme.screenText)
        case let .done(_, _, sizes?, pct?, _, _):
            HStack(spacing: 0) {
                Text(sizes).foregroundStyle(Theme.screenText).frame(width: 140, alignment: .trailing)
                Text(pct).foregroundStyle(Theme.accent).frame(width: 50, alignment: .trailing)
            }
            .font(.mono(12))
        case let .done(_, _, _, _, status, _): Text(status ?? "").font(.mono(12)).foregroundStyle(Theme.screenDim)
        case let .failed(status, _): Text(status).font(.mono(12)).foregroundStyle(Theme.error)
        }
    }

    /// Segments lit grey for kept bytes, the rest orange for removed bytes; all dim while working.
    private var kept: Double {
        if case let .done(before, saved, _, _, _, _) = row.status, saved > 0 { return Double(before - saved) / Double(before) }
        return 1
    }

    private var lit: Meter.Lit {
        switch row.status {
        case .working: .working
        case let .done(_, saved, _, _, _, _) where saved > 0: .shrunk
        default: .off
        }
    }

    private var tip: String {
        switch row.status {
        case let .done(_, _, _, _, _, t?), let .failed(_, t?): "\(row.path)\n\(t)"
        default: row.path
        }
    }
}

/// An LED meter: 3 pt segments with 2 pt gaps.
struct Meter: View {
    enum Lit { case off, working, shrunk }
    let fraction: Double
    let kept: Double
    let lit: Lit

    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 5
            let n = max(2, Int((size.width * fraction / step).rounded()))
            let keptN = Int((Double(n) * kept).rounded())
            for k in 0..<n {
                let color: Color = switch lit {
                case .off: Theme.segOff
                case .working: Theme.segKept.opacity(0.55)
                case .shrunk: k < keptN ? Theme.segKept : Theme.accent
                }
                ctx.fill(Path(CGRect(x: CGFloat(k) * step, y: 0, width: 3, height: size.height)), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}
