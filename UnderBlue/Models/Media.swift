import Foundation
import CoreTransferable
import UniformTypeIdentifiers

struct ImportedMedia: Identifiable, Sendable {
    enum Kind: Sendable { case photo, video }
    let id = UUID()
    let url: URL
    let kind: Kind
    /// The name the file had before import. Saved results are named after it (ExportNaming).
    var originalName: String?
}

struct MediaFile: Transferable, Sendable {
    let url: URL
    let originalName: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            MediaFile(url: try TemporaryFiles.copyImport(received.file), originalName: received.file.lastPathComponent)
        }
        FileRepresentation(importedContentType: .image) { received in
            MediaFile(url: try TemporaryFiles.copyImport(received.file), originalName: received.file.lastPathComponent)
        }
    }
}

enum TemporaryFiles {
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UnderBlue", isDirectory: true)
    /// Export outputs start with this. A new launch removes them at any age: the process that made them is gone,
    /// so each one is unfinished (the app was ended during the export) or was never saved.
    static let exportPrefix = "export-"
    /// Strip buffers of a large photo save (FilterEngine.fileBacked). Removed once mapped; a file is left only when the
    /// app was ended during the render (9 were left on the iPhone 17, 15 Dec 2026). A new launch removes them.
    static let stripPrefix = "strip-"
    static func makeStripURL() throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(stripPrefix + UUID().uuidString)
    }
    static func makeURL(extension ext: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }
    static func makeExportURL(extension ext: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(exportPrefix + UUID().uuidString).appendingPathExtension(ext)
    }
    static func copyImport(_ source: URL) throws -> URL {
        let bytes = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        try StorageCheck.require(bytes: Int64(bytes))
        let target = try makeURL(extension: source.pathExtension)
        do { try FileManager.default.copyItem(at: source, to: target); return target }
        catch { remove(target); throw error }
    }
    /// Moves a file the app already owns (a share from the extension) into this folder.
    static func adopt(_ source: URL) throws -> URL {
        let target = try makeURL(extension: source.pathExtension)
        do { try FileManager.default.moveItem(at: source, to: target); return target }
        catch { remove(target); throw error }
    }
    static func remove(_ url: URL?) {
        guard let url, url.deletingLastPathComponent() == directory else { return }
        try? FileManager.default.removeItem(at: url)
    }
    static func cleanPreviousSession() {
        for url in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if url.lastPathComponent.hasPrefix(exportPrefix) || url.lastPathComponent.hasPrefix(stripPrefix) { remove(url); continue }
            let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let modified, Date().timeIntervalSince(modified) > 24 * 60 * 60 { remove(url) }
        }
    }
}

enum UnderBlueError: LocalizedError {
    case unreadable, unsupported, proResRAW, exportFailed, permission, storage, invalidOutput, trialUnavailable
    var errorDescription: String? {
        switch self {
        case .unreadable: String(localized: "This media couldn’t be opened. Try another photo or video.")
        case .unsupported: String(localized: "This media format isn’t supported on this device.")
        case .proResRAW: String(localized: "UnderBlue can’t edit ProRes RAW video. Record in ProRes or HEVC instead.")
        case .exportFailed: String(localized: "The export couldn’t finish. Please try again.")
        case .permission: String(localized: "Allow UnderBlue to add to Photos in Settings, then try saving again.")
        case .storage: String(localized: "There isn’t enough free storage. Free up some space and try again.")
        case .invalidOutput: String(localized: "The exported file didn’t pass our quality checks. Nothing was saved.")
        case .trialUnavailable: String(localized: "Trial access couldn’t be checked securely. Please try again.")
        }
    }
}
