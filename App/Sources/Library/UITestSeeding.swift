import UIKit

/// `-uitest` launch: wipe the library, seed sample notebooks, disable animations.
@MainActor
enum UITestSeeding {
    static func prepare() {
        UIView.setAnimationsEnabled(false)

        // Must happen before the first access of LibraryStore.shared.
        let fm = FileManager.default
        if let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            try? fm.removeItem(at: base.appendingPathComponent("Notebooks", isDirectory: true))
        }
        let d = UserDefaults.standard
        ["extraFolders", "librarySort", "libraryLayout", "folderColors", "lastImportDest",
         "defaultPaper", "defaultPageSize", "libraryCoverStyle"].forEach { d.removeObject(forKey: $0) }
        d.set(true, forKey: "librarySidebarOpen")
        if TestMode.aiConsent != "keep" {
            d.set(TestMode.aiConsent == "granted" ? AIConsent.currentVersion : 0, forKey: AIConsent.storageKey)
        }

        let store = LibraryStore.shared
        guard store.notebooks.isEmpty else { return }
        if MarketingDemo.isOn {
            MarketingDemo.seed(store)
            return
        }
        let sample = SamplePDF.make()

        // Distinguishable handouts so previews (and screenshots) differ. Oldest first.
        let chem = SamplePDF.makeVariant(title: "Organic Chemistry", subtitle: "Reaction mechanisms, week 4",
                                         text: "Nucleophilic substitution proceeds by SN1 or SN2 pathways depending on the substrate, nucleophile, leaving group and solvent. Primary carbons favour SN2; tertiary carbons favour SN1.",
                                         pages: 6)
        let hist = SamplePDF.makeVariant(title: "World History", subtitle: "The age of revolutions",
                                         text: "The late eighteenth century saw upheaval across the Atlantic world: the American Revolution, the French Revolution and the Haitian Revolution each redefined citizenship and sovereignty.",
                                         pages: 5)
        let extras: [(String, URL, Theme.TileColor, String, String?)] = [
            ("Organic Chemistry", chem, .coral, "flask", "Chemistry"),
            ("Linear Algebra", sample, .plum, "function", nil),
            ("World History", hist, .sun, "globe.europe.africa", "History"),
        ]
        for (title, url, color, symbol, folder) in extras {
            if var nb = try? store.importPDF(from: url, title: title, folder: folder) {
                nb.color = color
                nb.symbol = symbol
                nb.openedAt = Date().addingTimeInterval(-Double.random(in: 90_000...900_000))
                store.update(nb)
            }
        }
        if var nb = try? store.createBlankNotebook(title: "Physics Notes", folder: "Physics",
                                                   paper: .lined, color: .lagoon, symbol: "atom") {
            nb.openedAt = Date().addingTimeInterval(-400_000)
            store.update(nb)
            store.setFavorite(true, for: nb.id)
        }
        if var nb = try? store.importPDF(from: sample, title: "Calculus Sample") {
            nb.color = .ink
            nb.symbol = "function"
            store.update(nb)
        }
        // A deleted one so "Recently Deleted" has content.
        if let nb = try? store.createBlankNotebook(title: "Old Scratch Pad", paper: .dotted) {
            store.moveToTrash(nb.id)
        }
    }
}
