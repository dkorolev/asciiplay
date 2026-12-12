import AppKit
import JavaScriptCore
import OSLog

/// Quick Look runs this terminal in its own sandbox without a WebKit child process.
@MainActor
final class NativeTerminal: NSView {
    private let js = JSContext()!
    private static let fontRatio = ("M" as NSString).size(withAttributes: [
        .font: NSFont.monospacedSystemFont(ofSize: 100, weight: .regular)
    ]).width / 100
    private var timeline: JSValue?
    private var cells: [[[String: Any]]] = []
    private var cols = 80
    private var rows = 24
    private var cursor: [String: Any] = [:]
    private var foreground = NSColor(srgbRed: 0.88, green: 0.90, blue: 0.93, alpha: 1)
    private var background = NSColor(srgbRed: 0.063, green: 0.071, blue: 0.086, alpha: 1)
    private var palette = [0x17191f, 0xee686a, 0x9bd27c, 0xedc778, 0x81aaff, 0xc69af0, 0x77d3d8, 0xe1e5eb,
                           0x686f7d, 0xff8d8e, 0xb5ec98, 0xffe096, 0xa6c3ff, 0xe0baff, 0xa2eff2, 0xffffff].map(NativeTerminal.rgb)
    private var timer: Timer?
    private var position = 0.0
    private var duration = 0.0
    private var indexed = false
    private var replayable = false
    private var playing = false
    private var anchor = 0.0
    private var rate = 1.0
    private var lastReport = 0.0
    private var seekWork: DispatchWorkItem?
    private var token = 0
    private var indexWork: DispatchWorkItem?
    var report: (([String: Any]) -> Void)?
    var wheel: ((NSEvent) -> Void)?

    init(bundle: Bundle) {
        super.init(frame: .zero)
        for name in ["vt", "timeline"] {
            if let url = bundle.url(forResource: name, withExtension: "js", subdirectory: "Player"),
               let script = try? String(contentsOf: url, encoding: .utf8) { js.evaluateScript(script) }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Current terminal screen")
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func scrollWheel(with event: NSEvent) { wheel?(event) }

    func send(_ args: [String: Any]) {
        if let header = args["header"] as? [String: Any] {
            cols = header["cols"] as? Int ?? 80
            rows = header["rows"] as? Int ?? 24
            foreground = resolveColor(header["fg"], fallback: foreground)
            background = resolveColor(header["bg"], fallback: background)
            if let theme = header["palette"] as? [String] {
                for (index, color) in theme.enumerated() { palette[index] = resolveColor(color, fallback: palette[index]) }
            }
            timeline = js.objectForKeyedSubscript("Timeline")?.construct(withArguments: [cols, rows])
            anchor = ProcessInfo.processInfo.systemUptime
            playing = true
            render()
            startTimer()
            emit()
        } else if let events = args["events"] as? [[Any]] {
            timeline?.invokeMethod("append", withArguments: [events])
            if let last = events.last?[0] as? Double {
                duration = last
                if !replayable {
                    Logger(subsystem: "org.asciiplay", category: "QuickLook").info("Received terminal events")
                }
                replayable = true
                scheduleIndex()
            }
            let changed = seekWork == nil && advance()
            if args["end"] as? Bool == true {
                indexed = true
                if position >= duration { stop() }
                emit()
            } else if changed && !playing {
                emit()
            }
        }
    }

    private func scheduleIndex() {
        guard indexWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.indexWork = nil
            if self.timeline?.invokeMethod("indexSlice", withArguments: [])?.toBool() == true {
                self.scheduleIndex()
            }
        }
        indexWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(8), execute: work)
    }

    func dispose() {
        seekWork?.cancel()
        seekWork = nil
        stop()
        indexWork?.cancel()
        indexWork = nil
    }

    func control(time: Double?, play: Bool, token: Int, rate: Double) {
        guard timeline != nil else { return }
        self.token = token
        let now = ProcessInfo.processInfo.systemUptime
        if time == nil, playing { position = min(duration, max(0, (now - anchor) * self.rate)) }
        self.rate = rate
        stop()
        if let time { position = min(duration, max(0, time)) }
        else if play, indexed, position >= duration { position = 0 }
        seekWork?.cancel()
        resumeAtTarget(play: play)
    }

    private func resumeAtTarget(play: Bool) {
        guard timeline?.invokeMethod("seekSlice", withArguments: [position])?.toBool() == true else {
            let work = DispatchWorkItem { [weak self] in self?.resumeAtTarget(play: play) }
            seekWork = work
            DispatchQueue.main.async(execute: work)
            return
        }
        seekWork = nil
        render()
        playing = play && (!indexed || position < duration)
        anchor = ProcessInfo.processInfo.systemUptime - position / rate
        if playing { startTimer() }
        emit()
    }

    @discardableResult private func advance() -> Bool {
        guard timeline?.invokeMethod("advance", withArguments: [position])?.toBool() == true else { return false }
        render()
        return true
    }

    private func render() {
        guard let term = timeline?.objectForKeyedSubscript("term") else { return }
        cols = Int(term.objectForKeyedSubscript("cols").toInt32())
        rows = Int(term.objectForKeyedSubscript("rows").toInt32())
        cells = term.objectForKeyedSubscript("screen").toArray() as? [[[String: Any]]] ?? []
        cursor = ["x": min(cols - 1, Int(term.objectForKeyedSubscript("x").toInt32())),
                  "y": Int(term.objectForKeyedSubscript("y").toInt32()),
                  "visible": term.objectForKeyedSubscript("cursorVisible").toBool()]
        needsDisplay = true
    }

    private func startTimer() {
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        position = min(duration, max(0, (now - anchor) * rate))
        advance()
        if position >= duration {
            if indexed { stop(); emit(); return }
            anchor = now - position / rate
        }
        if now - lastReport >= 0.1 { emit() }
    }

    private func emit() {
        lastReport = ProcessInfo.processInfo.systemUptime
        let text = cells.map { $0.map { $0["ch"] as? String ?? " " } }
        setAccessibilityValue(text.map { $0.joined() }.joined(separator: "\n"))
        var state: [String: Any] = ["position": position, "duration": indexed ? duration as Any : NSNull(),
                                    "playing": playing, "generation": token, "replayable": replayable]
        if !playing, seekWork == nil {
            state["cells"] = text
            state["fontRatio"] = Double(Self.fontRatio)
        }
        report?(state)
    }

    func stop() { timer?.invalidate(); timer = nil; playing = false }

    override func draw(_ dirtyRect: NSRect) {
        background.setFill()
        dirtyRect.fill()
        guard bounds.width > 20, bounds.height > 20, cols > 0, rows > 0 else { return }
        let layout = TerminalLayout(bounds: bounds, cols: cols, rows: rows, fontRatio: Self.fontRatio)
        let size = layout.fontSize
        guard size > 0 else { return }
        let width = layout.width, height = layout.height
        let left = layout.left, top = layout.top
        let normal = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let bold = NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
        let italic = NSFontManager.shared.convert(normal, toHaveTrait: .italicFontMask)
        let boldItalic = NSFontManager.shared.convert(bold, toHaveTrait: .italicFontMask)
        for (row, line) in cells.enumerated() {
            for (col, cell) in line.enumerated() {
                let flags = cell["attrs"] as? Int ?? 0
                let inverse = flags & 16 != 0
                let color = resolveColor(cell[inverse ? "fg" : "bg"], fallback: inverse ? foreground : background)
                guard color != background else { continue }
                color.setFill()
                NSRect(x: left + CGFloat(col) * width, y: top + CGFloat(row) * height, width: width, height: height).fill()
            }
        }
        for (row, line) in cells.enumerated() {
            for (col, cell) in line.enumerated() {
                guard let text = cell["ch"] as? String, !text.isEmpty, text != " " else { continue }
                let flags = cell["attrs"] as? Int ?? 0
                let inverse = flags & 16 != 0
                let color = resolveColor(cell[inverse ? "bg" : "fg"], fallback: inverse ? background : foreground)
                let font = flags & 1 != 0 ? (flags & 4 != 0 ? boldItalic : bold) : (flags & 4 != 0 ? italic : normal)
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: font, .foregroundColor: color.withAlphaComponent(flags & 2 != 0 ? 0.55 : 1),
                    .underlineStyle: flags & 8 != 0 ? 1 : 0, .strikethroughStyle: flags & 32 != 0 ? 1 : 0
                ]
                (text as NSString).draw(at: NSPoint(x: left + CGFloat(col) * width, y: top + CGFloat(row) * height),
                                        withAttributes: attributes)
            }
        }
        if cursor["visible"] as? Bool == true, let x = cursor["x"] as? Int, let y = cursor["y"] as? Int {
            foreground.setFill()
            NSRect(x: left + CGFloat(x) * width, y: top + CGFloat(y + 1) * height - 1, width: width, height: 1).fill()
        }
    }

    private func resolveColor(_ value: Any?, fallback: NSColor) -> NSColor {
        if let index = value as? Int {
            if palette.indices.contains(index) { return palette[index] }
            if (16...255).contains(index) {
                if index >= 232 {
                    let gray = 8 + (index - 232) * 10
                    return Self.rgb(gray * 0x010101)
                }
                let cube = index - 16, levels = [0, 95, 135, 175, 215, 255]
                return Self.rgb(levels[cube / 36] << 16 | levels[cube / 6 % 6] << 8 | levels[cube % 6])
            }
        }
        if let hex = value as? String, hex.hasPrefix("#"), let rgb = Int(hex.dropFirst(), radix: 16) { return Self.rgb(rgb) }
        return fallback
    }

    private static func rgb(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}
