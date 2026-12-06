import AppKit
import ApplicationServices

final class FinderIntegration {
    private let appURL = URL(fileURLWithPath: CommandLine.arguments[0])
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private let defaults = UserDefaults(suiteName: "org.asciiplay.finder")
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var candidate: (URL, TimeInterval)?
    private var consumed = false
    private let selectionQueue = DispatchQueue(label: "org.asciiplay.finder.selection")
    private var refreshing = false
    private var epoch = 0
    private var observing: AXObserver?
    private var selectionNotification: String?
    private var selection: AXUIElement?
    private var finderPID: pid_t?
    private var lastStatus: String?

    func run() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in self?.refresh() }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.invalidate(); self?.refresh() }
        refresh()
        RunLoop.main.run()
    }

    private func status(_ value: String) {
        guard lastStatus != value else { return }
        lastStatus = value
        defaults?.set(value, forKey: "status")
    }

    private func refresh() {
        guard AXIsProcessTrusted() else {
            if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
            candidate = nil
            status("Accessibility permission needed")
            return
        }
        if tap == nil { install() }
        guard let tap else { status("Keyboard access unavailable. Check Input Monitoring in System Settings."); return }
        if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
        status(CGEvent.tapIsEnabled(tap: tap) ? "Enabled" : "Keyboard access unavailable")
        guard let finder = NSWorkspace.shared.frontmostApplication,
              finder.bundleIdentifier == "com.apple.finder" else { candidate = nil; return }
        guard !refreshing else { return }
        refreshing = true
        let pid = finder.processIdentifier
        let started = ProcessInfo.processInfo.systemUptime
        let revision = epoch
        selectionQueue.async {
            let result = self.resolve(pid)
            DispatchQueue.main.async {
                self.refreshing = false
                guard self.epoch == revision, let (app, focus, url, notification) = result else {
                    if self.epoch == revision { self.candidate = nil }
                    return
                }
                if self.finderPID != pid || self.selectionNotification != notification || self.selection.map({ !CFEqual($0, focus) }) != false {
                    self.candidate = nil
                    self.observe(app, focus: focus, pid: pid, notification: notification)
                    return // Verify selection again with notifications installed.
                }
                self.candidate = self.observing == nil ? nil : (url, started)
            }
        }
    }

    private func invalidate() {
        candidate = nil
        epoch += 1
    }

    private func resolve(_ pid: pid_t) -> (AXUIElement, AXUIElement, URL, String)? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.025)
        guard let window = element(app, kAXFocusedWindowAttribute),
              string(window, kAXSubroleAttribute) == kAXStandardWindowSubrole,
              let main = element(app, kAXMainWindowAttribute), CFEqual(main, window),
              var focus = element(app, kAXFocusedUIElementAttribute) else { return nil }
        let containers = ["AXList", "AXOutline", "AXTable", "AXBrowser", "AXCollection", "AXScrollArea"]
        let items = ["AXRow", "AXCell", "AXImage", "AXIcon", "AXUIElement"]
        for _ in 0..<5 {
            guard let role = string(focus, kAXRoleAttribute) else { return nil }
            if containers.contains(role) {
                let rows = value(focus, kAXSelectedRowsAttribute) as? [AXUIElement]
                let children = value(focus, kAXSelectedChildrenAttribute) as? [AXUIElement]
                let selected = rows?.isEmpty == false ? rows : children
                if let selected, !selected.isEmpty {
                    guard selected.count == 1, let url = fileURL(selected[0]),
                          url.isFileURL, url.pathExtension.lowercased() == "cast",
                          (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                    else { return nil }
                    let notification = rows?.isEmpty == false ? kAXSelectedRowsChangedNotification : kAXSelectedChildrenChangedNotification
                    return (app, focus, url, notification)
                }
            } else if !items.contains(role) { return nil }
            guard let parent = element(focus, kAXParentAttribute) else { return nil }
            focus = parent
        }
        return nil
    }

    private func fileURL(_ item: AXUIElement) -> URL? {
        if let url = value(item, kAXURLAttribute) as? URL { return url }
        if let raw = value(item, kAXURLAttribute) as? String { return URL(string: raw) }
        let children = value(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
        let urls = Set(children.compactMap { value($0, kAXURLAttribute) as? URL })
        return urls.count == 1 ? urls.first : nil
    }

    private func observe(_ app: AXUIElement, focus: AXUIElement, pid: pid_t, notification: String) {
        if let observing { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observing), .commonModes) }
        observing = nil
        selectionNotification = notification
        selection = focus
        finderPID = pid
        var observer: AXObserver?
        guard AXObserverCreate(pid, { _, _, _, reference in
            guard let reference else { return }
            let helper = Unmanaged<FinderIntegration>.fromOpaque(reference).takeUnretainedValue()
            helper.invalidate()
            DispatchQueue.main.async { helper.refresh() }
        }, &observer) == .success, let observer else { return }
        let ref = Unmanaged.passUnretained(self).toOpaque()
        func watch(_ element: AXUIElement, _ note: String) -> Bool {
            AXObserverAddNotification(observer, element, note as CFString, ref) == .success
        }
        guard watch(focus, notification), watch(app, kAXFocusedUIElementChangedNotification),
              watch(app, kAXFocusedWindowChangedNotification) else { return }
        observing = observer
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    private func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        AXUIElementCopyAttributeValue(element, key as CFString, &result)
        return result
    }
    private func string(_ target: AXUIElement, _ key: String) -> String? { value(target, key) as? String }
    private func element(_ target: AXUIElement, _ key: String) -> AXUIElement? {
        guard let result = value(target, key), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(result, to: AXUIElement.self)
    }

    private func install() {
        let types: [CGEventType] = [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: mask, callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let helper = Unmanaged<FinderIntegration>.fromOpaque(context).takeUnretainedValue()
            return helper.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return }
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            invalidate()
            consumed = false
            DispatchQueue.main.async { self.refresh() }
            return false
        }
        let space = (type == .keyDown || type == .keyUp) && event.getIntegerValueField(.keyboardEventKeycode) == 49
        if space, consumed {
            if type == .keyUp { consumed = false }
            return true
        }
        guard space, type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
              event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn]).isEmpty,
              let (url, checked) = candidate, ProcessInfo.processInfo.systemUptime - checked < 0.25,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == finderPID else {
            if type != .keyUp {
                invalidate()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { self.refresh() }
            }
            return false
        }
        invalidate()
        consumed = true
        DispatchQueue.main.async {
            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([url], withApplicationAt: self.appURL, configuration: config)
        }
        return true
    }
}

@main
struct FinderHelper {
    static func main() {
        let integration = FinderIntegration()
        withExtendedLifetime(integration) { integration.run() }
    }
}
