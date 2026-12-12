import AppKit
#if !QUICK_LOOK
import WebKit

private final class TerminalWebView: WKWebView {
    var wheel: ((NSEvent) -> Void)?
    override func scrollWheel(with event: NSEvent) { wheel?(event) }
}
#endif

private struct CastError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct CastReader {
    var version = 0
    var line = 0
    var time = 0.0
    var exited = false

    static func valid(_ cols: Int, _ rows: Int) -> Bool {
        (1...1000).contains(cols) && (1...1000).contains(rows) && cols * rows <= 100_000
    }

    mutating func parse(_ data: Data) throws -> [String: Any]? {
        line += 1
        let invalid = CastError("Invalid recording at line \(line).")
        guard let text = String(data: data, encoding: .utf8) else { throw invalid }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if line > 1 && (trimmed.isEmpty || (version == 3 && trimmed.hasPrefix("#"))) { return nil }
        guard let value = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) else { throw invalid }
        if line == 1 {
            guard let header = value as? [String: Any], let format = header["version"] as? Int else { throw invalid }
            guard format == 2 || format == 3 else { throw CastError("Unsupported asciicast version \(format).") }
            version = format
            let terminal = format == 3 ? header["term"] as? [String: Any] : header
            guard let cols = terminal?[format == 3 ? "cols" : "width"] as? Int,
                  let rows = terminal?[format == 3 ? "rows" : "height"] as? Int,
                  Self.valid(cols, rows) else { throw CastError("Invalid terminal dimensions at line 1.") }
            var output: [String: Any] = ["cols": cols, "rows": rows]
            if let theme = terminal?["theme"] as? [String: String] {
                for key in ["fg", "bg"] {
                    if let color = theme[key], Self.isColor(color) { output[key] = color }
                }
                let palette = theme["palette"]?.components(separatedBy: ":") ?? []
                if (8...16).contains(palette.count), palette.allSatisfy(Self.isColor) { output["palette"] = palette }
            }
            return output
        }
        guard let event = value as? [Any], event.count == 3,
              let stamp = event[0] as? Double, stamp.isFinite, stamp >= 0,
              let kind = event[1] as? String, kind.utf8.count == 1,
              let payload = event[2] as? String else { throw invalid }
        let next = version == 3 ? time + stamp : stamp
        guard next >= time, next <= Double(Int32.max) else { throw invalid }
        time = next
        var data: Any = kind == "o" ? payload : ""
        if kind == "r" {
            let parts = payload.split(separator: "x", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
                  let cols = Int(parts[0]), let rows = Int(parts[1]), Self.valid(cols, rows) else { throw invalid }
            data = [cols, rows]
        }
        let renderKind = exited ? "" : kind
        if kind == "x" { exited = true }
        return ["event": [time, renderKind, exited ? "" : data] as [Any]]
    }

    static func isColor(_ value: String) -> Bool {
        value.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil
    }
}

@MainActor
final class Recording: NSObject {
    #if QUICK_LOOK
    let web: NativeTerminal
    #else
    private let browser: TerminalWebView
    var web: NSView { browser }
    #endif
    var scroll: ((NSEvent) -> Void)? {
        didSet {
            #if QUICK_LOOK
            web.wheel = scroll
            #else
            browser.wheel = scroll
            #endif
        }
    }
    private let url: URL
    private let page: URL
    private var task: Task<Void, Never>?
    private var generation = 0
    private(set) var position = 0.0
    private(set) var duration: Double?
    private(set) var rate = 1.0
    private(set) var playing = true
    private(set) var pausedScreen: TerminalScreen?
    private(set) var ready = false
    private(set) var replayable = false
    private(set) var failed = false
    var update: (() -> Void)?
    var failure: ((String) -> Void)?

    init(url: URL, bundle: Bundle) {
        self.url = url
        page = bundle.url(forResource: "index", withExtension: "html", subdirectory: "Player")!
        #if QUICK_LOOK
        web = NativeTerminal(bundle: bundle)
        super.init()
        web.report = { [weak self] state in self?.receive(state) }
        #else
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        browser = TerminalWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(self, name: "playback")
        browser.navigationDelegate = self
        #endif
    }

    func start() {
        #if QUICK_LOOK
        read()
        #else
        browser.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        #endif
    }

    fileprivate func read() {
        guard task == nil else { return }
        let file = url
        task = Task.detached { [weak self] in
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            do {
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                var reader = CastReader()
                var pending = Data()
                var batch: [[Any]] = []
                var batchBytes = 0
                func consume(_ bytes: Data) async throws {
                    try Task.checkCancellation()
                    guard let item = try reader.parse(bytes) else { return }
                    if let event = item["event"] as? [Any] {
                        batch.append(event)
                        batchBytes += bytes.count
                        if reader.line == 2 || batch.count >= 512 || batchBytes >= 128 * 1024 {
                            try await self?.append(batch, end: false)
                            batch.removeAll(keepingCapacity: true)
                            batchBytes = 0
                        }
                    } else {
                        try await self?.send("recording.load(header)", ["header": item])
                    }
                }
                while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
                    try Task.checkCancellation()
                    var start = chunk.startIndex
                    for end in chunk.indices where chunk[end] == 10 {
                        pending.append(chunk[start..<end])
                        try await consume(pending)
                        pending.removeAll(keepingCapacity: true)
                        start = end + 1
                    }
                    pending.append(chunk[start...])
                    if pending.count > 8 * 1024 * 1024 {
                        throw CastError("Line \(reader.line + 1) exceeds 8 MiB.")
                    }
                }
                if !pending.isEmpty { try await consume(pending) }
                if reader.line == 0 { throw CastError("The recording is empty.") }
                try await self?.append(batch, end: true)
            } catch {
                if !Task.isCancelled { await self?.fail(error.localizedDescription) }
            }
        }
    }

    private func fail(_ message: String) {
        failed = true
        playing = false
        pausedScreen = nil
        stopRenderer()
        failure?("\(url.lastPathComponent)\n\(message)")
        update?()
    }

    private func append(_ events: [[Any]], end: Bool) async throws {
        try await send("recording.append(events, end)", ["events": events, "end": end])
    }

    private func send(_ script: String, _ args: [String: Any]) async throws {
        try Task.checkCancellation()
        #if QUICK_LOOK
        web.send(args)
        #else
        _ = try await browser.callAsyncJavaScript(script, arguments: args, contentWorld: .page)
        #endif
    }

    func control(time: Double? = nil, play: Bool, rate: Double? = nil) {
        guard !failed else { return }
        if let rate { self.rate = rate }
        generation += 1
        if let time { position = time }
        if play || time != nil { pausedScreen = nil }
        playing = play
        update?()
        #if QUICK_LOOK
        web.control(time: time, play: play, token: generation, rate: self.rate)
        #else
        browser.callAsyncJavaScript("globalThis.recording?.control(time, play, token, rate)",
                                arguments: ["time": time.map { $0 as Any } ?? NSNull(),
                                            "play": play, "token": generation, "rate": self.rate], in: nil, in: .page)
        #endif
    }

    fileprivate func receive(_ state: [String: Any]) {
        guard !failed,
              state["generation"] as? Int == generation else { return }
        ready = true
        position = state["position"] as? Double ?? 0
        duration = state["duration"] as? Double
        playing = state["playing"] as? Bool ?? false
        replayable = state["replayable"] as? Bool ?? false
        if !playing, let cells = state["cells"] as? [[String]], let ratio = state["fontRatio"] as? Double {
            pausedScreen = TerminalScreen(cells: cells, fontRatio: ratio)
        } else {
            pausedScreen = nil
        }
        update?()
    }

    func dispose() {
        task?.cancel()
        pausedScreen = nil
        #if !QUICK_LOOK
        browser.configuration.userContentController.removeScriptMessageHandler(forName: "playback")
        #endif
        stopRenderer()
    }

    private func stopRenderer() {
        #if QUICK_LOOK
        web.dispose()
        #else
        browser.evaluateJavaScript("globalThis.recording?.dispose()")
        browser.stopLoading()
        #endif
    }
}

#if !QUICK_LOOK
extension Recording: WKNavigationDelegate, WKScriptMessageHandler {
    var webViewForTesting: WKWebView { browser }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url == page && action.targetFrame?.isMainFrame == true ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { read() }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        task?.cancel()
        fail("The terminal renderer stopped unexpectedly.")
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let state = message.body as? [String: Any] { receive(state) }
    }
}
#endif
