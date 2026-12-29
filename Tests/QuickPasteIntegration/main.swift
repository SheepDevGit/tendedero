import AppKit

// Built only by scripts/test-quick-paste-integration.sh, with a private
// pasteboard, preferences and home folder.
@main
struct QuickPasteIntegration {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]!)
        precondition(NoteFolder.url.resolvingSymlinksInPath().path.contains(root.lastPathComponent))
        precondition(Bundle.main.bundleIdentifier == "local.tendedero.quickpaste-checks")

        let pb = NSPasteboard.general
        let defaults = UserDefaults.standard
        defaults.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
        defer { defaults.removePersistentDomain(forName: Bundle.main.bundleIdentifier!) }
        defaults.set(true, forKey: "soundOff")
        ClipboardWatcher.textEnabled = true
        ClipboardWatcher.linksEnabled = true
        ClipboardWatcher.imagesEnabled = true

        var passed = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            if !value() { fputs("FAIL: \(message)\n", stderr); exit(1) }
            passed += 1
            print("PASS: \(message)")
        }
        func pump(_ seconds: Double = 0.35) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }
        func copy(_ text: String, remote: Bool = false) {
            pb.clearContents()
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            if remote { item.setData(Data(), forType: .init("com.apple.is-remote-clipboard")) }
            pb.writeObjects([item])
        }
        func live(_ line: Line) -> [Pegged] { line.items.filter { !$0.falling } }
        func popup() -> NSWindow? {
            app.windows.first { $0.isVisible && String(describing: type(of: $0)).contains("NotchPanel") }
        }
        func click(_ window: NSWindow) {
            let point = NSPoint(x: window.frame.width / 2, y: 25)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                if type == .leftMouseDown { window.contentView?.mouseDown(with: e) }
                else { window.contentView?.mouseUp(with: e) }
            }
        }

        check(QuickPasteSettings.enabled && QuickPasteSettings.seconds == 30, "Defaults are on and 30 seconds")
        check(PasteMonitor.isPaste(flags: .maskCommand, keyCode: 9, character: "v"), "Command-V is a paste")
        check(!PasteMonitor.isPaste(flags: [], keyCode: 9, character: "v"), "V without Command is not a paste")
        check(!PasteMonitor.isPaste(flags: .maskCommand, keyCode: 9, character: "k"), "Another shortcut on the same physical key is not a paste")
        check(!PasteMonitor.isPaste(flags: .maskCommand, keyCode: 8, character: "c"), "Command-C is not a paste")

        let line = Line(pasteboard: pb, desktop: root)
        line.maxItems = 100
        func has(_ item: Pegged) -> Bool { live(line).contains(where: { $0.id == item.id }) }
        let quick = QuickPasteRemoval(line: line, pasteboard: pb)
        let watcher = ClipboardWatcher(onImage: { line.hang($0, quietly: true) },
                                       onFiles: { line.hang($0, quietly: true) })
        watcher.quickPaste = quick
        quick.syncClipboard = { watcher.syncForPaste() }
        watcher.start()

        copy("anchor")
        watcher.syncForPaste()
        let anchor = live(line).last!
        copy("middle text", remote: true)
        watcher.syncForPaste()
        let remote = live(line).last!
        let after = NoteFolder.url.appendingPathComponent("later.txt")
        try "later".write(to: after, atomically: true, encoding: .utf8)
        line.hang(after, quietly: true)
        let before = live(line)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier

        quick.pasted()
        quick.pasted()
        pump()
        check(live(line).count == 2 && !has(remote), "Universal Clipboard text is removed once")
        check(has(anchor), "Older item remains")
        check(FileManager.default.fileExists(atPath: remote.url.path), "Stored text remains during undo window")
        guard let panel = popup() else { check(false, "Popup appears"); return }
        check(panel is NSPanel && !panel.canBecomeKey && !panel.canBecomeMain, "Popup cannot take keyboard focus")
        check(panel.styleMask.contains(.nonactivatingPanel) && panel.styleMask.contains(.borderless),
              "Popup is a borderless nonactivating panel")
        check(panel.level.rawValue >= NSWindow.Level.statusBar.rawValue, "Popup is above normal windows")
        check(NSWorkspace.shared.frontmostApplication?.processIdentifier == front, "Frontmost app stays unchanged")
        if let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) {
            check(abs(panel.frame.maxY - screen.frame.maxY) < 1, "Popup starts at the top of the notched display")
            let l = screen.auxiliaryTopLeftArea!.width
            let r = screen.auxiliaryTopRightArea!.width
            let center = screen.frame.minX + l + (screen.frame.width-l-r)/2
            check(abs(panel.frame.midX-center) < 2, "Popup is centered on the notch")
        }
        if let out = ProcessInfo.processInfo.environment["QUICKPASTE_RENDER"], let view = panel.contentView,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
        click(panel)
        check(live(line) == before, "Clicking popup restores the exact item to its original position")
        check(popup() == nil, "Popup closes after undo")
        quick.pasted()
        pump()
        check(live(line) == before, "Pasting again after undo keeps the restored item")

        copy("pinned item")
        watcher.syncForPaste()
        let pinned = live(line).last!
        line.pin(pinned.id, quietly: true)
        quick.pasted()
        pump()
        check(has(pinned), "Pinned item is never removed")

        let source1 = root.appendingPathComponent("quickpaste-small-\(UUID().uuidString).txt")
        let source2 = root.appendingPathComponent("quickpaste-large-\(UUID().uuidString).bin")
        print("TEST_TRASH_PREFIX \(source1.lastPathComponent)")
        print("TEST_TRASH_PREFIX \(source2.lastPathComponent)")
        try "small file".write(to: source1, atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: source2.path, contents: Data())
        let handle = try FileHandle(forWritingTo: source2)
        try handle.truncate(atOffset: UInt64(FileClip.copyLimit + 1))
        try handle.close()

        func copyFiles() {
            pb.clearContents()
            pb.writeObjects([source1, source2].map { url -> NSPasteboardItem in
                let item = NSPasteboardItem()
                item.setString(url.absoluteString, forType: .fileURL)
                return item
            })
        }
        copyFiles()
        quick.pasted() // Even before polling or asynchronous file storage.
        pump(1.2)
        check(!live(line).contains(where: { FileClip.contains($0.url) }) && popup() != nil,
              "Immediate paste removes copied files after they finish loading")
        if let panel = popup() { click(panel) }
        let files = live(line).filter { FileClip.contains($0.url) }
        check(files.count == 2 && files.allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) },
              "Undo restores small copied files and large-file bookmarks")

        copyFiles()
        watcher.syncForPaste()
        pump(0.8)
        let newest = live(line).filter { f in FileClip.contains(f.url) && !files.contains(where: { $0.id == f.id }) }
        quick.pasted()
        pump()
        check(newest.count == 2 && newest.allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) && !has($0) },
              "File copies remain on disk while undo is available")
        pump(4.6)
        check(files.allSatisfy { has($0) }, "Earlier copies of the same files remain")
        check(newest.allSatisfy { !FileManager.default.fileExists(atPath: $0.url.path) },
              "Stored file copies and bookmarks go to Trash after popup expires")
        check(FileManager.default.fileExists(atPath: source1.path) && FileManager.default.fileExists(atPath: source2.path),
              "Original files are never deleted")
        check(popup() == nil, "Popup dismisses automatically")

        copy("replace clipboard")
        watcher.syncForPaste()
        let replaced = live(line).last!
        line.copy(pinned.id)
        quick.pasted()
        pump()
        check(has(replaced), "Pasting a card copied from the line removes nothing")

        copy("disabled item")
        watcher.syncForPaste()
        let disabled = live(line).last!
        QuickPasteSettings.enabled = false
        quick.refresh(clipboardActive: true)
        quick.pasted()
        pump()
        check(has(disabled) && popup() == nil, "Disabled setting removes nothing and shows no popup")
        QuickPasteSettings.enabled = true

        copy("expired item")
        watcher.syncForPaste()
        let expired = live(line).last!
        QuickPasteSettings.seconds = 1
        pump(1.1)
        quick.pasted()
        pump()
        check(has(expired), "Item remains after the configured time window")
        QuickPasteSettings.seconds = 30

        copy("duplicate pending")
        watcher.syncForPaste()
        let duplicate = live(line).last!
        quick.pasted()
        pump()
        check(quick.isPending(duplicate.url), "Duplicate test item is pending")
        copy("duplicate pending")
        watcher.syncForPaste()
        check(has(duplicate) && !quick.isPending(duplicate.url), "Copying pending content again brings its card back")

        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = image.representation(using: .png, properties: [:])!
        pb.clearContents()
        pb.setData(png, forType: .png)
        watcher.syncForPaste()
        pump(0.6)
        let imageItem = live(line).last!
        check(imageItem.url.pathExtension == "png", "Copied image hangs on the line")
        quick.pasted()
        pump()
        check(quick.isPending(imageItem.url), "Copied image is removed after pasting")
        quick.undo()
        check(has(imageItem), "Copied image can be restored")

        watcher.stop()
        quick.finishCleanup()
        pb.releaseGlobally()
        print("Quick paste integration checks passed: \(passed)")
    }
}
