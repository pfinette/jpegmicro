import AppKit
import SwiftUI
import UniformTypeIdentifiers

// JPEGmicro.app: drop JPEGs on the window and they get smaller without looking
// different. The engine (`jpegmicro-cli --serve`) does the work; this app shows it.

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)

        // Writing a job to an engine that just died must fail, not kill the app.
        signal(SIGPIPE, SIG_IGN)

        // Dev aid: JPEGMICRO_THEME=dark|light pins the appearance, for screenshots.
        switch ProcessInfo.processInfo.environment["JPEGMICRO_THEME"] {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }

        // `swift run` has no bundle, so the Dock would show the generic icon.
        if Bundle.main.bundleIdentifier == nil {
            let png = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../assets/icon.png")
            NSApp.applicationIconImage = NSImage(contentsOf: png.standardized)
        }

        // Dev aid: JPEGMICRO_OPEN=path:path processes those at launch. Paths on argv
        // would make AppKit open them as documents and skip the window.
        let paths = (ProcessInfo.processInfo.environment["JPEGMICRO_OPEN"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) }
        MainActor.assumeIsolated { Prefs.add(paths) }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Quit only once the engine has finished the files it started, so no
    /// original is left in the Trash with nothing at its path.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            var waited = false
            Engine.shared.stop { if waited { NSApp.reply(toApplicationShouldTerminate: true) } }
            waited = true
            return Engine.shared.finishing ? .terminateLater : .terminateNow
        }
    }
}

/// The two settings, kept between launches.
enum Prefs {
    /// ⌘O: pick photos or folders, for anyone who can't drag.
    @MainActor static func choose() {
        let panel = NSOpenPanel()
        panel.message = "Choose photos or folders to shrink. Originals go to the Trash."
        panel.prompt = "Shrink"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.jpeg, .folder]
        if panel.runModal() == .OK { add(panel.urls) }
    }

    @MainActor static func add(_ urls: [URL]) {
        let d = UserDefaults.standard
        let strictness = Strictness(rawValue: d.string(forKey: "strictness") ?? "") ?? .aggressive
        let minSaving = d.object(forKey: "minSaving") as? Double ?? 5
        Engine.shared.add(urls, strictness: strictness, minSaving: minSaving)
    }
}

@main
struct JPEGmicroApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("JPEGmicro", id: "main") { MainWindow() }
            .windowStyle(.hiddenTitleBar)
            .windowBackgroundDragBehavior(.enabled)
            .defaultSize(width: 780, height: 540)
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button("Add Photos…") { Prefs.choose() }.keyboardShortcut("o")
                }
            }
    }
}

struct MainWindow: View {
    private var engine = Engine.shared
    @AppStorage("strictness") private var strictness = Strictness.aggressive
    @AppStorage("minSaving") private var minSaving = 5.0
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            strip
            ScreenView(dropping: dropping)
                .padding(EdgeInsets(top: 10, leading: 14, bottom: 4, trailing: 14))
            controls
        }
        .frame(minWidth: 680, maxWidth: .infinity, minHeight: 380, maxHeight: .infinity)
        .background(Theme.face)
        .ignoresSafeArea()
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for p in providers {
                    // Providers hand a file URL over as either a URL or its bytes.
                    let item = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier)
                    if let url = (item as? URL) ?? (item as? Data).flatMap({ URL(dataRepresentation: $0, relativeTo: nil) }) { urls.append(url) }
                }
                Prefs.add(urls)
            }
            return true
        }
    }

    /// Wordmark, the one safety fact, and the status LCD, beside the traffic lights.
    private var strip: some View {
        HStack(spacing: 10) {
            Text("JPEGMICRO").font(.din(15)).tracking(3).foregroundStyle(Theme.ink)
            Spacer(minLength: 10)
            ViewThatFits {
                Text("ORIGINALS GO TO THE TRASH").printed(10, 1.2)
                Color.clear.frame(width: 0)
            }
            Text(engine.lcd).font(.mono(11)).tracking(1).foregroundStyle(Theme.screenText)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(RoundedRectangle(cornerRadius: 3).fill(Theme.screen))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.edge))
        }
        .padding(.leading, 80)
        .padding(.trailing, 14)
        .frame(height: 32)
    }

    /// Hardware controls along the bottom of the faceplate.
    private var controls: some View {
        let saved = engine.saved
        return HStack(alignment: .top, spacing: 0) {
            Control(label: "STRICTNESS", top: 15) { StrictnessSwitch(value: $strictness) }
            Control(label: "MIN SAVING") { Knob(value: $minSaving, range: 0...30, reset: 5) }
                .fixedSize()
                .padding(.leading, 28)
            Spacer(minLength: 20)
            Control(label: "SAVED", top: 7) { SavedReadout(bytes: saved.bytes, pct: saved.pct) }
            Control(top: 15) { HardwareKey(legend: "CLEAR", enabled: !engine.rows.isEmpty && !engine.busy) { engine.clear() } }
                .padding(.leading, 20)
        }
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 10, trailing: 16))
    }
}
