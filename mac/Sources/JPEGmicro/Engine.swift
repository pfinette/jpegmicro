import AppKit
import Observation

// The app compresses nothing itself. `jpegmicro-cli --serve` does the work:
// jobs go in on its stdin, one JSON event per file comes back on its stdout.

enum Strictness: String, CaseIterable {
    case strict, balanced, aggressive
}

struct Row: Identifiable {
    enum Status {
        case queued, working
        /// `sizes` and `pct` are set when the file shrank; otherwise `status` says why not.
        case done(before: Int, saved: Int, sizes: String?, pct: String?, status: String?, tip: String?)
        case failed(status: String, tip: String?)
    }

    let id: Int
    let path: String
    let name: String
    let size: Int
    var status: Status = .queued

    var finished: Bool {
        switch status {
        case .queued, .working: false
        case .done, .failed: true
        }
    }
}

private struct Event: Decodable {
    let event: String
    var id: Int?
    var path: String?
    var name: String?
    var size: Int?
    var before: Int?
    var saved: Int?
    var sizes: String?
    var pct: String?
    var status: String?
    var tip: String?
}

@MainActor @Observable
final class Engine {
    static let shared = Engine()

    private(set) var rows: [Row] = []
    /// Quitting: the engine is finishing the files it started.
    private(set) var finishing = false
    /// Set when the engine can't start.
    private(set) var problem: String?

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var index: [Int: Int] = [:]
    @ObservationIgnored private var onExit: (() -> Void)?

    var busy: Bool { rows.contains { !$0.finished } }

    var lcd: String {
        let done = rows.filter(\.finished).count
        if finishing { return "FINISHING" }
        if let problem { return problem }
        if rows.isEmpty { return "READY" }
        return busy ? "WORKING \(done)/\(rows.count)" : "DONE \(rows.count)/\(rows.count)"
    }

    /// Bytes saved and the share of every finished file's size.
    var saved: (bytes: Int, pct: Double) {
        var before = 0, saved = 0
        for r in rows {
            if case let .done(b, s, _, _, _, _) = r.status { before += b; saved += s }
        }
        return (saved, before > 0 ? Double(saved) * 100 / Double(before) : 0)
    }

    /// The bundled engine, or JPEGMICRO_CLI for a dev build.
    private var bin: URL {
        if let dev = ProcessInfo.processInfo.environment["JPEGMICRO_CLI"] { return URL(fileURLWithPath: dev) }
        return Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/jpegmicro-cli")
    }

    func add(_ urls: [URL], strictness: Strictness, minSaving: Double) {
        guard !urls.isEmpty, !finishing else { return }
        guard let input = start() else { problem = "ENGINE MISSING"; return }
        problem = nil
        // shortcut: the job line is tab-separated, so a path with a tab or newline is dropped; such names are vanishingly rare.
        let paths = urls.map(\.path).filter { !$0.contains("\t") && !$0.contains("\n") }
        let line = ([strictness.rawValue, String(format: "%.0f", minSaving)] + paths).joined(separator: "\t") + "\n"
        try? input.write(contentsOf: Data(line.utf8))
    }

    func clear() {
        guard !busy else { return }
        rows.removeAll()
        index.removeAll()
    }

    /// Close the engine's stdin. It starts nothing new, finishes what is running,
    /// a swap included, then exits and `done` runs.
    func stop(then done: @escaping () -> Void) {
        guard let process, process.isRunning else { return done() }
        finishing = true
        onExit = done
        try? input?.close()
        input = nil
    }

    // ---- the engine process ----

    private func start() -> FileHandle? {
        if let input, process?.isRunning == true { return input }
        let p = Process()
        p.executableURL = bin
        // Dev aid: JPEGMICRO_DRY_RUN=1 analyzes without touching files.
        p.arguments = ["--serve"] + (ProcessInfo.processInfo.environment["JPEGMICRO_DRY_RUN"] != nil ? ["--dry-run"] : [])
        let stdin = Pipe(), stdout = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        process = p
        input = stdin.fileHandleForWriting
        let lines = stdout.fileHandleForReading.bytes.lines
        Task.detached {
            let decoder = JSONDecoder()
            do {
                for try await line in lines {
                    guard let e = try? decoder.decode(Event.self, from: Data(line.utf8)) else { continue }
                    await Engine.shared.apply(e)
                }
            } catch {}
            // Its output ends when it exits, so every event has been applied by now.
            await Engine.shared.exited()
        }
        return input
    }

    private func apply(_ e: Event) {
        guard let id = e.id else {
            if e.event == "none" { problem = "NO NEW JPEGS" }
            return
        }
        if e.event == "queued" {
            index[id] = rows.count
            rows.append(Row(id: id, path: e.path ?? "", name: e.name ?? "", size: e.size ?? 0))
            return
        }
        guard let i = index[id], rows.indices.contains(i) else { return }
        switch e.event {
        case "working": rows[i].status = .working
        case "done": rows[i].status = .done(before: e.before ?? 0, saved: e.saved ?? 0, sizes: e.sizes, pct: e.pct, status: e.status, tip: e.tip)
        case "failed": rows[i].status = .failed(status: e.status ?? "COULDN'T SHRINK", tip: e.tip)
        default: break
        }
        dock()
    }

    /// Files left on the Dock icon, and a bounce when a batch ends while you're elsewhere.
    private func dock() {
        let left = rows.count - rows.filter(\.finished).count
        let label = left > 0 ? String(left) : nil
        guard NSApp.dockTile.badgeLabel != label else { return }
        NSApp.dockTile.badgeLabel = label
        if left == 0, !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    /// The engine ended: on quit, or because it crashed. Files it never finished stay untouched.
    private func exited() {
        process = nil
        input = nil
        for i in rows.indices where !rows[i].finished {
            rows[i].status = .failed(status: "STOPPED", tip: "The engine stopped before finishing this file. It was left as it is.")
        }
        finishing = false
        dock()
        onExit?()
        onExit = nil
    }
}
