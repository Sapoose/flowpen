import UIKit

/// `-uitest` launch: wipe the library, seed a sample notebook, disable animations.
@MainActor
enum UITestSeeding {
    static func prepare() {
        UIView.setAnimationsEnabled(false)

        // Must happen before the first access of LibraryStore.shared.
        let fm = FileManager.default
        if let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            try? fm.removeItem(at: base.appendingPathComponent("Notebooks", isDirectory: true))
        }
        UserDefaults.standard.removeObject(forKey: "extraFolders")
        UserDefaults.standard.removeObject(forKey: "librarySort")

        let store = LibraryStore.shared
        guard store.notebooks.isEmpty else { return }
        let sample = SamplePDF.make()

        // A few extra tiles so the screenshots show a populated library (oldest first).
        let extras: [(String, Theme.TileColor, String, String?)] = [
            ("Organic Chemistry", .moss, "flask", "Chemistry"),
            ("Linear Algebra", .plum, "function", nil),
            ("World History", .sun, "globe.europe.africa", "History"),
        ]
        for (title, color, symbol, folder) in extras {
            if var nb = try? store.importPDF(from: sample, title: title, folder: folder) {
                nb.color = color
                nb.symbol = symbol
                nb.openedAt = Date().addingTimeInterval(-Double.random(in: 90_000...900_000))
                store.update(nb)
            }
        }
        if var nb = try? store.importPDF(from: sample, title: "Calculus Sample") {
            nb.color = .ink
            nb.symbol = "function"
            store.update(nb)
        }
    }
}
