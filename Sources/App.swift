import AppKit
import ServiceManagement

final class PreviewWindow: NSWindow {
    var player: PlayerView? { contentView as? PlayerView }
    var cycleAction: ((PreviewWindow, Bool) -> Void)?

    func handleShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command, key == "w" || event.keyCode == 13 {
            if !event.isARepeat { close() }
            return true
        }
        if flags == .command || flags == [.command, .shift],
           key == "`" || key == "~" || event.keyCode == 50 {
            if !event.isARepeat { cycleAction?(self, flags.contains(.shift)) }
            return true
        }
        return player?.handleKey(event) == true
    }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleShortcut(event) { return }
        super.sendEvent(event)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var previews: [URL: PreviewWindow] = [:]
    private var window: PreviewWindow? { NSApp.keyWindow as? PreviewWindow ?? NSApp.mainWindow as? PreviewWindow }
    private var filePanel: NSOpenPanel?
    private var opener: NSRunningApplication?
    private let helper = SMAppService.agent(plistName: "org.asciiplay.finder.plist")
    private var monitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let main = NSMenu()
        @discardableResult func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let parent = NSMenuItem()
            let submenu = NSMenu(title: title)
            parent.submenu = submenu
            items.forEach { submenu.addItem($0) }
            main.addItem(parent)
            return submenu
        }
        menu("AsciiPlay", [
            NSMenuItem(title: "Settings…", action: #selector(settings), keyEquivalent: ","),
            .separator(),
            NSMenuItem(title: "Quit AsciiPlay", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        ])
        menu("File", [
            NSMenuItem(title: "Open…", action: #selector(openPanel), keyEquivalent: "o"),
            NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        ])
        menu("Edit", [
            NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        ])
        menu("View", [
            NSMenuItem(title: "Play / Pause", action: #selector(playPause), keyEquivalent: ""),
            NSMenuItem(title: "Show / Hide Controls", action: #selector(controls), keyEquivalent: ""),
            NSMenuItem(title: "Reset Control Position", action: #selector(reset), keyEquivalent: ""),
            NSMenuItem(title: "Toggle Full Screen", action: #selector(fullScreen), keyEquivalent: "")
        ])
        let windowMenu = menu("Window", [
            NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"),
            NSMenuItem(title: "Cycle Through Windows", action: #selector(cycleWindows), keyEquivalent: "`")
        ])
        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
        for preview in previews.values { NSApp.addWindowsItem(preview, title: preview.title, filename: true) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let window = (event.window ?? NSApp.keyWindow) as? PreviewWindow,
                  window.handleShortcut(event) else { return event }
            return nil
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !UserDefaults.standard.bool(forKey: "finderOfferShown") {
                UserDefaults.standard.set(true, forKey: "finderOfferShown")
                self.settings()
            }
            if self.previews.isEmpty { self.openPanel() }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.isFileURL && url.pathExtension.lowercased() == "cast" {
            open(url)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openPanel() }
        return true
    }

    @objc private func openPanel() {
        guard filePanel == nil else { return }
        let panel = NSOpenPanel()
        filePanel = panel
        panel.allowedContentTypes = [.init(filenameExtension: "cast") ?? .data]
        panel.canChooseDirectories = false
        panel.begin { [weak self] response in
            self?.filePanel = nil
            if response == .OK, let url = panel.url { self?.open(url) }
        }
    }

    @objc private func settings() {
        let enabled = helper.status == .enabled || helper.status == .requiresApproval
        let alert = NSAlert()
        alert.messageText = "Use Space in Finder"
        let permission = UserDefaults(suiteName: "org.asciiplay.finder")?.string(forKey: "status") ?? "Starting"
        let state = helper.status == .requiresApproval ? "Login item approval needed" : enabled ? permission : "Disabled"
        alert.informativeText = "\(state)\n\nAsciiPlay’s Finder helper opens a selected recording when you press Space. Enable the helper in Login Items and grant it Accessibility access when prompted."
        alert.addButton(withTitle: enabled ? "Disable" : "Enable")
        alert.addButton(withTitle: enabled ? "Done" : "Later")
        if enabled { alert.addButton(withTitle: "Open System Settings") }
        let response = alert.runModal()
        do {
            if response == .alertFirstButtonReturn {
                if enabled { try helper.unregister() }
                else { try helper.register() }
            } else if response == .alertThirdButtonReturn {
                if helper.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func open(_ url: URL) {
        filePanel?.cancel(nil)
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        if let window = previews[canonical] {
            NSApp.activate()
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            return
        }
        if previews.isEmpty {
            let previous = NSWorkspace.shared.frontmostApplication
            opener = previous?.processIdentifier == ProcessInfo.processInfo.processIdentifier
                ? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first : previous
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1000, height: 800)
        let width = (visible.width * 0.92).rounded(), height = (visible.height * 0.92).rounded()
        let window = PreviewWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                   backing: .buffered, defer: false)
        window.setFrame(NSRect(x: (visible.midX - width / 2).rounded(), y: (visible.midY - height / 2).rounded(),
                               width: width, height: height), display: false)
        window.minSize = NSSize(width: 275, height: 185)
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(srgbRed: 0.063, green: 0.071, blue: 0.086, alpha: 1)
        window.collectionBehavior = .fullScreenPrimary
        window.acceptsMouseMovedEvents = true
        window.delegate = self
        window.cycleAction = { [weak self] source, backwards in self?.cycle(from: source, backwards: backwards) }
        let player = PlayerView(persistent: true)
        player.closeAction = { [weak window] in window?.close() }
        window.contentView = player
        previews[canonical] = window
        window.title = url.lastPathComponent
        window.representedURL = url
        player.load(url, bundle: .main)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? PreviewWindow,
              let url = previews.first(where: { $0.value === closing })?.key else { return }
        closing.player?.dispose()
        previews.removeValue(forKey: url)
        if previews.isEmpty {
            if NSApp.isActive { opener?.activate() }
            opener = nil
        }
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        (notification.object as? PreviewWindow)?.player?.fullScreen = true
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        (notification.object as? PreviewWindow)?.player?.fullScreen = false
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        (window as? PreviewWindow)?.player?.fullScreen = false
    }

    @objc private func cycleWindows() { cycle(from: window, backwards: false) }

    private func cycle(from source: PreviewWindow?, backwards: Bool) {
        let visible = previews.values.filter { $0.isVisible && !$0.isMiniaturized }
            .sorted { $0.windowNumber < $1.windowNumber }
        guard visible.count > 1 else { return }
        guard let index = visible.firstIndex(where: { $0 === source }) else {
            visible[0].makeKeyAndOrderFront(nil)
            return
        }
        let step = backwards ? visible.count - 1 : 1
        visible[(index + step) % visible.count].makeKeyAndOrderFront(nil)
    }

    @objc private func playPause() { window?.player?.togglePlay() }
    @objc private func controls() { window?.player?.toggleControls() }
    @objc private func reset() { window?.player?.resetPosition() }
    @objc private func fullScreen() { window?.toggleFullScreen(nil) }
}

@main
struct AsciiPlay {
    static func main() {
        if CommandLine.arguments.dropFirst() == ["--enable-finder-space"] {
            let helper = SMAppService.agent(plistName: "org.asciiplay.finder.plist")
            do {
                if helper.status == .notRegistered || helper.status == .notFound { try helper.register() }
                print("Finder Space login item status: \(helper.status.rawValue)")
                if helper.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(EXIT_FAILURE)
            }
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
