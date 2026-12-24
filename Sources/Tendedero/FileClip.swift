import AppKit

/// Files copied in Finder or another app, hung on the line. Fork change.
///
/// Up to 100 MB, a copy of the file is kept in Tendedero's own Files folder,
/// in a folder of its own so the original name stays. Above 100 MB, only a
/// tiny bookmark (a `.tendlink` file) that points at the original is kept,
/// with its name and size, so the card still reads well if the original
/// moves. The line's item is always Tendedero's own file, the copy or the
/// bookmark, so taking it off the line only ever removes that file, never
/// the user's original.
enum FileClip {
    static let folder: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Tendedero/Files", isDirectory: true)

    /// Files up to this size are copied; bigger ones are bookmarked.
    static let copyLimit: Int64 = 100 * 1024 * 1024
    static let linkExtension = "tendlink"

    private struct Link: Codable {
        var bookmark: Data
        var name: String
        var size: Int64
        var original: String
    }

    /// Whether the line's item is a copied file or a bookmark of one.
    static func contains(_ url: URL) -> Bool {
        let parent = url.standardizedFileURL.deletingLastPathComponent()
        return parent.deletingLastPathComponent().path == folder.standardizedFileURL.path
    }

    /// A bookmark of a file over 100 MB, rather than a copy.
    static func isLink(_ url: URL) -> Bool {
        contains(url) && url.pathExtension.lowercased() == linkExtension
    }

    private static func link(_ url: URL) -> Link? {
        guard isLink(url), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Link.self, from: data)
    }

    /// The file a card stands for: the stored copy, or the original a
    /// bookmark points at. Nil when a bookmark's original is gone.
    static func target(_ url: URL) -> URL? {
        guard isLink(url) else { return url }
        guard let link = link(url) else { return nil }
        var stale = false
        if let resolved = try? URL(resolvingBookmarkData: link.bookmark, options: [.withoutUI, .withoutMounting],
                                   relativeTo: nil, bookmarkDataIsStale: &stale),
           FileManager.default.fileExists(atPath: resolved.path) {
            return resolved
        }
        // Bookmark could not follow it: try where it was when copied.
        let original = URL(fileURLWithPath: link.original)
        return FileManager.default.fileExists(atPath: original.path) ? original : nil
    }

    static func isMissing(_ url: URL) -> Bool { isLink(url) && target(url) == nil }

    /// The original file name.
    static func name(_ url: URL) -> String {
        link(url)?.name ?? url.lastPathComponent
    }

    static func size(_ url: URL) -> Int64 {
        if let link = link(url) { return link.size }
        let n = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        return n?.int64Value ?? 0
    }

    /// Where the file is, for Copy Path: the original for a bookmark.
    static func path(_ url: URL) -> String {
        if let link = link(url) { return target(url)?.path ?? link.original }
        return url.path
    }

    /// The files on the clipboard that can hang: individual files, no
    /// folders. Nil when the copy is not of files at all.
    static func copiedFiles(_ pb: NSPasteboard) -> [URL]? {
        guard let items = pb.pasteboardItems,
              items.contains(where: { $0.types.contains(.fileURL) }) else { return nil }
        let urls = items.compactMap { item -> URL? in
            guard let s = item.string(forType: .fileURL) else { return nil }
            return URL(string: s)
        }.filter(\.isFileURL)
        return urls.filter { url in
            // Tendedero's own files never hang again as files.
            guard !contains(url), !NoteFolder.contains(url) else { return false }
            let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isRegularFileKey])
            guard let v, v.isDirectory != true else { return false }
            return true
        }
    }

    /// Stores one copied file, off the main thread. Returns the file the
    /// line should hang, or nil.
    static func store(_ source: URL) -> URL? {
        let fm = FileManager.default
        let values = try? source.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
        let size = Int64(values?.fileSize ?? 0)
        let dir = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            let name = source.lastPathComponent
            if size <= copyLimit {
                let dest = dir.appendingPathComponent(name)
                try fm.copyItem(at: source, to: dest)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
                return dest
            }
            let link = Link(bookmark: try source.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil),
                            name: name, size: size, original: source.path)
            let dest = dir.appendingPathComponent(name).appendingPathExtension(linkExtension)
            try JSONEncoder().encode(link).write(to: dest, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
            return dest
        } catch {
            try? fm.removeItem(at: dir)
            log.error("Could not keep a copied file: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Puts a hung file on the clipboard as a file, marked as Tendedero's
    /// own so it is not hung again. False when a bookmark's original is gone.
    static func write(_ urls: [URL], to pb: NSPasteboard) -> Bool {
        let targets = urls.compactMap { url -> URL? in contains(url) ? target(url) : url }
        guard targets.count == urls.count, !targets.isEmpty else { return false }
        let entries = targets.map { target -> NSPasteboardItem in
            let entry = NSPasteboardItem()
            entry.setString(target.absoluteString, forType: .fileURL)
            entry.setData(Data(), forType: selfCopyType)
            return entry
        }
        pb.clearContents()
        return pb.writeObjects(entries)
    }

    // MARK: Card

    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "gif", "tif", "tiff", "bmp", "webp"]

    /// A file card: a preview for pictures, otherwise the file's icon, with
    /// its name and size below. A bookmark carries a small link badge, and a
    /// missing original says so.
    @MainActor static func card(_ url: URL, maxPixels: Int, full: Bool) -> NSImage? {
        let width: CGFloat = full ? 260 : 136
        let height: CGFloat = full ? 230 : 118
        let scale = full ? 2 : max(1, CGFloat(maxPixels) / width)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(url, in: NSRect(x: 0, y: 0, width: width, height: height), full: full)
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        return image
    }

    @MainActor private static func draw(_ url: URL, in rect: NSRect, full: Bool) {
        let w = rect.width, h = rect.height
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.97, alpha: 1)).setFill()
        rect.fill()
        let missing = isMissing(url)
        let name = name(url)
        let target = target(url)

        // Picture area on top, labels at the bottom.
        let labelH = h * 0.32
        let area = NSRect(x: w * 0.08, y: labelH, width: w * 0.84, height: h - labelH - h * 0.08)
        var preview: NSImage?
        let ext = (name as NSString).pathExtension.lowercased()
        if let target, imageExtensions.contains(ext), size(url) <= copyLimit {
            let px = Int(max(area.width, area.height) * 2)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: px,
            ]
            if let source = CGImageSourceCreateWithURL(target as CFURL, nil),
               let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                preview = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
        let picture: NSImage = preview ?? NSWorkspace.shared.icon(forFile: target?.path ?? ((link(url)?.original) ?? url.path))
        let s = picture.size
        if s.width > 0, s.height > 0 {
            let fit = min(area.width / s.width, area.height / s.height)
            let pw = s.width * fit, ph = s.height * fit
            picture.draw(in: NSRect(x: area.midX - pw / 2, y: area.midY - ph / 2, width: pw, height: ph),
                         from: .zero, operation: .sourceOver, fraction: missing ? 0.35 : 1)
        }

        let ink: NSColor = dark ? .white : .black
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingMiddle
        let nameFont = NSFont.systemFont(ofSize: full ? 15 : 9.5, weight: .medium)
        (name as NSString).draw(in: NSRect(x: w * 0.05, y: labelH * 0.46, width: w * 0.9, height: labelH * 0.5),
                                withAttributes: [.font: nameFont, .foregroundColor: ink.withAlphaComponent(0.9), .paragraphStyle: para])
        let sizeText = missing ? "Original missing" : ByteCountFormatter.string(fromByteCount: size(url), countStyle: .file)
        let sizeFont = NSFont.systemFont(ofSize: full ? 12 : 8)
        (sizeText as NSString).draw(in: NSRect(x: w * 0.05, y: labelH * 0.06, width: w * 0.9, height: labelH * 0.4),
                                    withAttributes: [.font: sizeFont,
                                                     .foregroundColor: missing ? NSColor.systemRed : ink.withAlphaComponent(0.55),
                                                     .paragraphStyle: para])

        // A bookmark: a small link badge, so it reads as a pointer.
        if isLink(url) {
            let d = w * 0.17
            let badge = NSRect(x: w - d - w * 0.05, y: h - d - h * 0.05, width: d, height: d)
            NSColor.systemBlue.withAlphaComponent(0.9).setFill()
            NSBezierPath(ovalIn: badge).fill()
            if let symbol = NSImage(systemSymbolName: "link", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: d * 0.55, weight: .bold)) {
                let tinted = NSImage(size: symbol.size, flipped: false) { r in
                    symbol.draw(in: r)
                    NSColor.white.set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                let ss = tinted.size
                let f = min(d * 0.6 / max(ss.width, 1), d * 0.6 / max(ss.height, 1))
                tinted.draw(in: NSRect(x: badge.midX - ss.width * f / 2, y: badge.midY - ss.height * f / 2,
                                       width: ss.width * f, height: ss.height * f))
            }
        }
    }
}
