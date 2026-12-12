import AppKit

@main
struct Smoke {
    @MainActor
    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let path = CommandLine.arguments[1]
        let bundle = Bundle(path: path)!
        for dimensions in ["80xx24", "80xjunkx24", "1001x20", "999x999", "80x24x", "0x24"] {
            var reader = CastReader()
            _ = try reader.parse(Data(#"{"version":2,"width":80,"height":24}"#.utf8))
            let event = try JSONSerialization.data(withJSONObject: [0, "r", dimensions])
            precondition((try? reader.parse(event)) == nil, "Accepted invalid resize: \(dimensions)")
        }
        for version in [2, 3] {
            let url = URL(fileURLWithPath: "Tests/v\(version).cast")
            let session = Recording(url: url, bundle: bundle)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = session.web
            app.activate()
            window.makeKeyAndOrderFront(nil)
            var failure: String?
            session.failure = { failure = $0 }
            session.start()
            for _ in 0..<100 {
                if session.duration != nil || failure != nil { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            if let failure { fatalError(failure) }
            precondition(session.duration == 5, "Expected loaded five-second v\(version) fixture")
            #if !QUICK_LOOK
            let aligned = try await session.webViewForTesting.callAsyncJavaScript("""
                document.querySelector('pre').focus();
                return document.querySelector('canvas').getBoundingClientRect().top === 0
                    && document.documentElement.scrollHeight === innerHeight;
                """, arguments: [:], contentWorld: .page) as? Bool
            precondition(aligned == true, "Transcript focus moved the canvas out of alignment with the selection")
            #endif
            session.control(time: 5, play: false)
            #if QUICK_LOOK
            let transcript = session.web.accessibilityValue() as? String
            #else
            try await Task.sleep(for: .milliseconds(120))
            let transcript = try await session.webViewForTesting.callAsyncJavaScript(
                "return document.querySelector('pre').textContent",
                arguments: [:], contentWorld: .page) as? String
            #endif
            precondition(transcript?.contains(version == 2 ? "Hello, terminal!" : "Back to the primary screen.") == true)
            precondition(transcript?.contains("hidden input") == false)
            session.control(time: 0, play: true)
            try await Task.sleep(for: .milliseconds(350))
            precondition(session.position > 0 && session.position < 1 && session.playing, "Clock position: \(session.position), playing: \(session.playing)")
            session.control(time: 0, play: true, rate: 0.25)
            try await Task.sleep(for: .milliseconds(550))
            let slow = session.position
            precondition(slow > 0 && slow < 0.3, "Slow clock: \(slow)")
            session.control(time: 0, play: true, rate: 4)
            try await Task.sleep(for: .milliseconds(550))
            precondition(session.position > 1 && session.playing, "Fast clock: \(session.position)")
            precondition(session.pausedScreen == nil)
            session.control(time: 4.9, play: true)
            for _ in 0..<50 {
                if session.pausedScreen != nil { break }
                try await Task.sleep(for: .milliseconds(30))
            }
            guard let screen = session.pausedScreen else { fatalError("Missing selectable screen at EOF") }
            let text = screen.text(in: 0..<(screen.rows * screen.cols))
            precondition(!session.playing && session.position == 5)
            precondition(text.contains(version == 2 ? "Hello, terminal!" : "Back to the primary screen."))
            precondition(!text.contains("hidden input"))
            session.dispose()
            window.close()
            print("Asciicast v\(version) playback and seeking passed")
        }
    }
}
