import AppKit

@MainActor
private final class Window: NSWindow {
    var toggles = 0
    override func toggleFullScreen(_ sender: Any?) { toggles += 1 }
}

@main
struct Fullscreen {
    @MainActor static func main() {
        _ = NSApplication.shared
        let window = Window(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        let player = PlayerView(persistent: false)
        window.contentView = player
        let cases: [(String, UInt16, NSEvent.ModifierFlags)] = [
            ("f", 3, []), ("F", 3, .shift), ("а", 3, []), ("А", 3, .capsLock),
            ("\r", 36, .option), ("\r", 76, .option)
        ]
        for (index, item) in cases.enumerated() {
            let (text, code, flags) = item
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                         timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                         characters: text, charactersIgnoringModifiers: text,
                                         isARepeat: false, keyCode: code)!
            precondition(player.handleKey(event) && window.toggles == index + 1)
        }
        print("Fullscreen shortcuts passed")
    }
}
