import SwiftUI

/// App root: the library, with the editor presented full screen over it.
@MainActor
struct RootView: View {
    @State private var opened: Notebook?
    @Namespace private var zoomNamespace

    var body: some View {
        LibraryView(zoomNamespace: zoomNamespace) { notebook in
            LibraryStore.shared.markOpened(notebook.id)
            opened = notebook
        }
        .fullScreenCover(item: $opened) { notebook in
            EditorView(notebook: notebook)
                .zoomDestination(id: notebook.id, in: zoomNamespace)
        }
    }
}
