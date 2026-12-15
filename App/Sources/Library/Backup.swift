import Foundation

/// "Export all notebooks": a PDF per notebook (subjects become sub-folders) zipped for the share sheet / Files.
enum BackupExporter {
    @MainActor
    static func exportAll(store: LibraryStore,
                          progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let list = store.notebooks
        guard !list.isEmpty else { throw PDFExporter.ExportError.noPages }
        let fm = FileManager.default
        let stamp = Date().formatted(.iso8601.year().month().day())
        let dir = fm.temporaryDirectory
            .appendingPathComponent("FlowPenBackup-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("FlowPen Notebooks \(stamp)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        var used = Set<String>()
        for (i, nb) in list.enumerated() {
            let pdf = try await PDFExporter.export(notebook: nb, store: store) { _ in }
            let sub = (nb.folder ?? "").components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
            let subDir = sub.isEmpty ? dir : dir.appendingPathComponent(sub, isDirectory: true)
            try fm.createDirectory(at: subDir, withIntermediateDirectories: true)

            let base = pdf.deletingPathExtension().lastPathComponent
            var name = base
            var n = 2
            while used.contains((sub + "/" + name).lowercased()) { name = "\(base) \(n)"; n += 1 }
            used.insert((sub + "/" + name).lowercased())
            try fm.moveItem(at: pdf, to: subDir.appendingPathComponent(name + ".pdf"))
            try? fm.removeItem(at: pdf.deletingLastPathComponent())
            progress(Double(i + 1) / Double(list.count))
        }

        let zip: URL? = await Task.detached(priority: .userInitiated) {
            let coordinator = NSFileCoordinator()
            var error: NSError?
            var result: URL?
            coordinator.coordinate(readingItemAt: dir, options: [.forUploading], error: &error) { tmpZip in
                let dest = FileManager.default.temporaryDirectory
                    .appendingPathComponent(dir.lastPathComponent + ".zip")
                try? FileManager.default.removeItem(at: dest)
                if (try? FileManager.default.copyItem(at: tmpZip, to: dest)) != nil { result = dest }
            }
            return result
        }.value
        try? fm.removeItem(at: dir.deletingLastPathComponent())
        guard let zip else { throw PDFExporter.ExportError.sourceMissing }
        return zip
    }
}
