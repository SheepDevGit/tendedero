import AppKit
import ApplicationServices
import Carbon

/// Notices Command-V in any app. Listen-only: every event continues to the
/// app it was meant for. No other key is recorded or acted on.
@MainActor
final class PasteMonitor {
    var onPaste: (() -> Void)?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retry: Timer?
    private var active = false

    var isListening: Bool { tap != nil }

    func start() {
        guard !active else { return }
        active = true
        install()
        log.notice("Paste detection listening: \(self.isListening, privacy: .public); input monitoring: \(CGPreflightListenEventAccess(), privacy: .public); accessibility: \(AXIsProcessTrusted(), privacy: .public)")
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPermission() }
        }
        RunLoop.main.add(timer, forMode: .common)
        retry = timer
    }

    func stop() {
        active = false
        retry?.invalidate()
        retry = nil
        uninstall()
    }

    private func checkPermission() {
        guard active else { return }
        if tap == nil {
            if CGPreflightListenEventAccess() || AXIsProcessTrusted() {
                install()
            }
        } else if let tap, !CGEvent.tapIsEnabled(tap: tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    private func install() {
        guard tap == nil else { return }
        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<PasteMonitor>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.handle(type, event) }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap,
                                          options: .listenOnly, eventsOfInterest: mask,
                                          callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return
        }
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        log.notice("Paste detection started")
    }

    private func uninstall() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
            CFMachPortInvalidate(tap)
        }
        tap = nil
        source = nil
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if active, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard active, type == .keyDown, event.flags.contains(.maskCommand),
              event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
              let key = NSEvent(cgEvent: event) else { return }
        let character = key.characters(byApplyingModifiers: [.command])
        if Self.isPaste(flags: event.flags, keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)),
                        character: character ?? key.charactersIgnoringModifiers) {
            onPaste?()
        }
    }

    nonisolated static func isPaste(flags: CGEventFlags, keyCode: Int, character: String?) -> Bool {
        let modifiers = flags.intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate])
        // Paste, Paste and Match Style, and Finder's Move Item Here.
        let allowed: [CGEventFlags] = [
            [.maskCommand],
            [.maskCommand, .maskShift],
            [.maskCommand, .maskAlternate],
            [.maskCommand, .maskAlternate, .maskShift]
        ]
        guard allowed.contains(modifiers) else { return false }
        if let character = character?.lowercased(), !character.isEmpty {
            if character == "v" { return true }
            // Non-Latin layouts commonly keep Command shortcuts on the
            // physical keys.
            if let scalar = character.unicodeScalars.first,
               (scalar.value >= 97 && scalar.value <= 122) { return false }
        }
        return keyCode == kVK_ANSI_V
    }

    static func requestPermission() {
        _ = CGRequestListenEventAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }
}
