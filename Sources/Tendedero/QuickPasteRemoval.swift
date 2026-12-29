import AppKit

enum QuickPasteSettings {
    static let choices = [10, 15, 30, 60, 120]

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "quickPasteRemovalEnabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "quickPasteRemovalEnabled") }
    }

    static var seconds: Int {
        get {
            let value = UserDefaults.standard.integer(forKey: "quickPasteRemovalSeconds")
            return value > 0 ? value : 30
        }
        set { UserDefaults.standard.set(newValue, forKey: "quickPasteRemovalSeconds") }
    }
}

/// Removes the latest copied item when it is pasted soon after copying.
/// Its stored file stays until the notch popup has gone, so Undo is exact.
@MainActor
final class QuickPasteRemoval {
    private weak var line: Line?
    private let pasteboard: NSPasteboard
    private let defaults: UserDefaults
    private let monitor = PasteMonitor()
    private let popup = NotchUndoPopup()
    private var tracker = QuickPasteTracker()
    private var modifications: [UUID: Date] = [:]
    /// Groups of items, in the order they were removed.
    private var pending: [[QuickRemovedItem]] = []
    private var generation = 0
    private let journalKey = "quickPastePendingCleanup"

    /// Reads the clipboard immediately when a paste comes before the next poll.
    var syncClipboard: (() -> Void)?

    init(line: Line, pasteboard: NSPasteboard = .general, defaults: UserDefaults = .standard) {
        self.line = line
        self.pasteboard = pasteboard
        self.defaults = defaults
        recoverCleanup()
        monitor.onPaste = { [weak self] in self?.pasted() }
    }

    private static var now: TimeInterval {
        // Includes time asleep, unlike systemUptime.
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }

    func refresh(clipboardActive: Bool) {
        if QuickPasteSettings.enabled && clipboardActive {
            monitor.start()
        } else {
            monitor.stop()
            tracker.invalidate()
            generation += 1
            if !QuickPasteSettings.enabled { popup.finishNow() }
        }
    }

    func clipboardChanged(to count: Int) {
        modifications.removeAll()
        if QuickPasteSettings.enabled {
            tracker.began(changeCount: count, at: Self.now)
        } else {
            tracker.invalidate()
        }
    }

    func loading(_ count: Int) {
        tracker.setLoading(changeCount: count, true)
    }

    func loaded(_ count: Int) {
        tracker.loaded(changeCount: count)
    }

    /// The same content copied again while its card waits in the undo popup:
    /// bring that card back for the new copy instead of losing the copy.
    func isPending(_ url: URL) -> Bool {
        pending.contains { batch in batch.contains { $0.item.url == url } }
    }

    func reviveIfPending(_ url: URL) -> Bool {
        for (b, batch) in pending.enumerated() {
            guard let i = batch.firstIndex(where: { $0.item.url == url }) else { continue }
            let removed = batch[i]
            pending[b].remove(at: i)
            pending.removeAll { $0.isEmpty }
            let restored = line?.restoreAfterPaste(removed) ?? false
            saveJournal()
            showPending()
            return restored
        }
        return false
    }

    func captured(_ url: URL, count: Int) {
        guard let line, tracker.matches(changeCount: count),
              let item = line.items.first(where: { $0.url == url && !$0.falling }) else { return }
        modifications[item.id] = Note.modificationDate(url)
        if tracker.captured(item.id, changeCount: count) {
            scheduleRemoval([item.id])
        }
    }

    func resetClipboard() {
        tracker.invalidate()
        modifications.removeAll()
    }

    func pasted() {
        guard QuickPasteSettings.enabled else { return }
        syncClipboard?()
        let count = pasteboard.changeCount
        // Copying a card from the line itself never makes that card eligible.
        let types = pasteboard.types ?? []
        if types.contains(selfCopyType)
            || (pasteboard.pasteboardItems?.contains(where: { $0.types.contains(selfCopyType) }) ?? false) {
            tracker.invalidate()
            return
        }
        guard let ids = tracker.pasted(changeCount: count, at: Self.now,
                                       window: TimeInterval(QuickPasteSettings.seconds)),
              !ids.isEmpty else { return }
        scheduleRemoval(ids)
    }

    private func scheduleRemoval(_ ids: [UUID]) {
        let current = generation
        // Let the receiving app read the pasteboard before the line changes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current, QuickPasteSettings.enabled else { return }
                self.remove(ids)
            }
        }
    }

    private func remove(_ ids: [UUID]) {
        guard let line else { return }
        let eligible = ids.filter { id in
            guard let item = line.items.first(where: { $0.id == id }) else { return false }
            // An item edited since it was copied stays.
            if let original = modifications[id], Note.modificationDate(item.url) != original { return false }
            modifications.removeValue(forKey: id)
            return line.canRemoveAfterPaste(id)
        }
        guard !eligible.isEmpty else { return }

        // Record intended cleanup first. On the next launch, anything still
        // on the line is kept; anything removed is sent to the Trash.
        let existing = pending.flatMap { $0 }.filter(\.owned).map { $0.item.url.path }
        let intended = line.removeAfterPastePendingURLs(eligible).map(\.path)
        defaults.set(existing + intended, forKey: journalKey)

        let removed = line.removeAfterPaste(eligible)
        guard !removed.isEmpty else { saveJournal(); return }
        pending.append(removed)
        saveJournal()
        log.notice("Removed \(removed.count, privacy: .public) item(s) after a quick paste")
        showPending()
    }

    private func showPending() {
        let items = pending.flatMap { $0 }.map(\.item)
        guard !items.isEmpty else { popup.close(); return }
        popup.show(items: items,
                   undo: { [weak self] in self?.undo() },
                   expire: { [weak self] in self?.finishCleanup() })
    }

    func undo() {
        let batches = pending
        pending.removeAll()
        popup.close()
        for batch in batches.reversed() {
            for removed in batch.reversed() {
                line?.restoreAfterPaste(removed)
            }
        }
        saveJournal()
    }

    /// Same cleanup as taking a card down by its corner cross: Tendedero's
    /// own copy or bookmark goes to the Trash. Original copied files stay.
    func finishCleanup() {
        let items = pending.flatMap { $0 }
        pending.removeAll()
        popup.close()
        var failed: [String] = []
        for removed in items where removed.owned {
            if !trash(removed.item.url) { failed.append(removed.item.url.path) }
        }
        defaults.set(failed, forKey: journalKey)
        failedCleanup = failed
    }

    private var failedCleanup: [String] = []

    private func trash(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        if line?.items.contains(where: { $0.url.standardizedFileURL == url.standardizedFileURL && !$0.falling }) == true {
            return true
        }
        guard Inbox.isTemporaryFile(url) || NoteFolder.contains(url) || FileClip.contains(url) else { return true }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return true
        } catch {
            log.error("Could not trash an item removed after pasting: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func saveJournal() {
        let paths = failedCleanup + pending.flatMap { $0 }.filter(\.owned).map { $0.item.url.path }
        if paths.isEmpty {
            defaults.removeObject(forKey: journalKey)
        } else {
            defaults.set(paths, forKey: journalKey)
        }
    }

    private func recoverCleanup() {
        let paths = defaults.stringArray(forKey: journalKey) ?? []
        failedCleanup = paths.filter { !trash(URL(fileURLWithPath: $0)) }
        saveJournal()
    }

    func terminate() {
        monitor.stop()
        finishCleanup()
    }

    func menuItems() -> [NSMenuItem] {
        let toggle = ClosureMenuItem(L("Remove after quick paste")) { [weak self] in
            QuickPasteSettings.enabled.toggle()
            self?.onSettingsChanged?()
        }
        toggle.state = QuickPasteSettings.enabled ? .on : .off
        toggle.toolTip = L("Takes a copied item off the line when you paste it soon after copying. Pinned items stay.")

        let parent = NSMenuItem(title: String(format: L("Pasted within %d seconds"), QuickPasteSettings.seconds),
                                action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for seconds in QuickPasteSettings.choices {
            let choice = ClosureMenuItem(String(format: L("%d seconds"), seconds)) {
                QuickPasteSettings.seconds = seconds
            }
            choice.state = QuickPasteSettings.seconds == seconds ? .on : .off
            submenu.addItem(choice)
        }
        parent.submenu = submenu
        parent.isEnabled = QuickPasteSettings.enabled

        var result: [NSMenuItem] = [toggle, parent]
        if QuickPasteSettings.enabled && ClipboardWatcher.isEnabled && !monitor.isListening {
            let permission = ClosureMenuItem(L("Allow paste detection…")) {
                PasteMonitor.requestPermission()
            }
            permission.toolTip = L("Tendedero needs permission to notice Command-V in other apps")
            result.append(permission)
        }
        return result
    }

    var onSettingsChanged: (() -> Void)?
}
