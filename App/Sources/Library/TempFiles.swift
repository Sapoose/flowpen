import Foundation
import SwiftUI
import UniformTypeIdentifiers
import CoreTransferable

/// Temp folders FlowPen creates (incoming PDFs, image->PDF, exports, backups) and their cleanup.
enum TempFiles {
    static let prefixes = ["FlowPenIncoming-", "FlowPenImport-", "FlowPenDrop-", "FlowPenExport-", "FlowPenBackup-", "FlowPen Notebooks"]

    /// Removes the temp folder that holds `url` (only if it is one of ours).
    static func cleanup(_ url: URL) {
        let tmp = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let dir = url.deletingLastPathComponent().standardizedFileURL
        guard dir.path.hasPrefix(tmp), dir.path != tmp else {
            // A zip sitting directly in tmp.
            if url.standardizedFileURL.path.hasPrefix(tmp), prefixes.contains(where: { url.lastPathComponent.hasPrefix($0) }) {
                try? FileManager.default.removeItem(at: url)
            }
            return
        }
        if prefixes.contains(where: { dir.lastPathComponent.hasPrefix($0) }) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Deletes our leftover temp items older than one day (run at launch).
    static func purgeOld() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        guard let items = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let limit = Date().addingTimeInterval(-86_400)
        for item in items where prefixes.contains(where: { item.lastPathComponent.hasPrefix($0) }) {
            let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let date, date < limit { try? fm.removeItem(at: item) }
        }
    }
}

/// A PDF dropped from another app, copied synchronously into our temp folder while the provider file still exists.
struct DroppedPDF: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .pdf) { received in
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("FlowPenDrop-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return DroppedPDF(url: dest)
        }
    }
}
