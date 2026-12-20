import SwiftUI
import UniformTypeIdentifiers

struct PendingImport: Identifiable, Equatable {
    let id = UUID()
    var name: String
}

/// PDFs that arrived from another app and wait for a destination (non-modal picker).
struct IncomingPDFs: Equatable {
    var files: [URL]
    var title: String {
        files.count == 1 ? files[0].deletingPathExtension().lastPathComponent : "\(files.count) PDFs"
    }
}

/// Library home: sidebar of subjects + notebooks (grid or list), select mode, banners, import flows.
/// Split across LibraryView+Sidebar.swift, LibraryView+Detail.swift and LibraryView+Actions.swift;
/// members are internal (not private) so the extensions can reach them.
@MainActor
struct LibraryView: View {
    let zoomNamespace: Namespace.ID
    let onOpen: (Notebook) -> Void

    @ObservedObject var store = LibraryStore.shared

    // Navigation
    @State var selection: LibraryFilter = .all
    @State var columnVisibility: NavigationSplitViewVisibility = .all
    @AppStorage("librarySidebarOpen") var sidebarOpen = true
    @State var isCompact = false
    /// Status-bar inset of the whole split view. The detail column lays its header out against this
    /// instead of its own (navigation-controller) safe area, which briefly grows by the hidden nav
    /// bar's height while the editor's full-screen cover dismisses.
    @State var topInset: CGFloat = 0
    @State var appeared = false

    // Search
    @State var searchOpen = false
    @FocusState var searchFocused: Bool
    @State var query = ""

    // Import
    @State var showNewPopover = false
    @State var showImporter = false
    @State var showScanner = false
    @State var showPhotos = false
    @State var pendingImports: [PendingImport] = []
    @State var incoming: IncomingPDFs?
    @AppStorage("lastImportDest") var lastImportDest = ""

    // Drops
    @State var dropTargeted = false
    @State var dropTargetKey: String?

    // Banners
    @State var banner: LibraryBanner?
    @State var bannerExpanded = false
    @State var bannerTask: Task<Void, Never>?

    // Edit
    @State var renamingID: UUID?
    @State var renameText = ""
    @State var stylingID: UUID?

    // Subjects
    @State var creatingFolder = false
    @State var newFolderName = ""
    @State var newFolderColor: Theme.TileColor = .ink
    @State var pendingMove: [UUID] = []

    // Select mode
    @State var selecting = false
    @State var selectedIDs: Set<UUID> = []

    // Export
    @State var exportingTitle: String?
    @State var exportProgress = 0.0

    // Settings / onboarding
    @State var showSettings = false
    @AppStorage(OnboardingView.doneKey) var onboardingDone = false
    @State var showOnboarding = false
    @State var pendingStart: OnboardingView.Start?

    @AppStorage("libraryCoverStyle") var coverStyle = "pages"
    @AppStorage("extraFolders") var extraFoldersRaw = ""
    @AppStorage("folderColors") var folderColorsRaw = ""
    @AppStorage("librarySort") var sortRaw = LibrarySort.recent.rawValue
    @AppStorage("libraryLayout") var layoutRaw = "grid"

    var filter: LibraryFilter { selection }
    var sort: LibrarySort { LibrarySort(rawValue: sortRaw) ?? .recent }
    var isList: Bool { layoutRaw == "list" }
    var sidebarHidden: Bool { columnVisibility == .detailOnly }

    // MARK: Derived data

    var extraFolders: [String] {
        extraFoldersRaw.split(separator: "\n").map(String.init)
    }

    var allFolders: [String] {
        Array(Set(store.folders + extraFolders)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var recentNotebooks: [Notebook] {
        Array(LibrarySort.recent.apply(store.notebooks).prefix(12))
    }

    var scoped: [Notebook] {
        switch filter {
        case .all: return store.notebooks
        case .recent: return recentNotebooks
        case .favorites: return store.notebooks.filter { $0.favorite == true }
        case .unfiled: return store.notebooks.filter { $0.folder == nil }
        case .trash: return store.trashed
        case .folder(let name): return store.notebooks.filter { $0.folder == name }
        }
    }

    var visible: [Notebook] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = q.isEmpty ? scoped : scoped.filter { $0.title.localizedCaseInsensitiveContains(q) }
        return filter == .recent ? LibrarySort.recent.apply(base) : sort.apply(base)
    }

    var currentFolderName: String? {
        if case .folder(let n) = filter { return n }
        return nil
    }

    func count(in folder: String) -> Int {
        store.notebooks.reduce(0) { $0 + ($1.folder == folder ? 1 : 0) }
    }

    /// The last (up to 3) notebooks the user actually opened, for the Continue shelf.
    var continueNotebooks: [Notebook] {
        guard filter == .all, query.isEmpty, !searchOpen, !selecting, store.notebooks.count >= 2 else { return [] }
        return Array(LibrarySort.recent.apply(store.notebooks)
            .filter { abs($0.openedAt.timeIntervalSince($0.createdAt)) > 1 }
            .prefix(3))
    }

    var shouldShowOnboarding: Bool {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-onboarding") { return true }
        return !onboardingDone && !TestMode.isUITest
    }

    func folderColor(_ name: String) -> Theme.TileColor? {
        if let raw = FolderColors.decode(folderColorsRaw)[name], let c = Theme.TileColor(rawValue: raw) { return c }
        return store.notebooks.first(where: { $0.folder == name })?.color
    }

    func dotColor(for folder: String) -> Color {
        folderColor(folder)?.fill ?? Theme.Colors.textTertiary
    }

    var selectedNotebooks: [Notebook] {
        store.notebooks.filter { selectedIDs.contains($0.id) }
    }

    // MARK: Body

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 640
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebar
            } detail: {
                detail
            }
            .navigationSplitViewStyle(.balanced)
            .onAppear {
                isCompact = compact
                topInset = geo.safeAreaInsets.top
                columnVisibility = (sidebarOpen && !compact) ? .all : .detailOnly
            }
            .onChange(of: geo.safeAreaInsets.top) { _, new in topInset = new }
            .onChange(of: compact) { _, new in
                isCompact = new
                withAnimation(Theme.Motion.smooth) {
                    columnVisibility = (sidebarOpen && !new) ? .all : .detailOnly
                }
            }
            .onChange(of: columnVisibility) { _, new in
                guard !isCompact else { return }
                if new == .detailOnly { sidebarOpen = false }
                else if new == .all || new == .doubleColumn { sidebarOpen = true }
            }
        }
        .opacity(appeared ? 1 : 0)
        .task {
            withAnimation(.easeOut(duration: 0.18)) { appeared = true }
            Task.detached(priority: .utility) { TempFiles.purgeOld() }
            // Let the first frame settle before presenting the one-time welcome.
            try? await Task.sleep(nanoseconds: 350_000_000)
            if shouldShowOnboarding { showOnboarding = true }
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.pdf],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): importURLs(urls, folder: currentFolderName)
            case .failure(let error): showError(String(localized: "Couldn't open this PDF", table: "Library"), detail: error.localizedDescription)
            }
        }
        .onOpenURL { url in handleIncoming(url) }
        .fullScreenCover(isPresented: $showSettings, onDismiss: {
            // "Show welcome again" in Settings clears the flag; present it once Settings is gone.
            if shouldShowOnboarding { showOnboarding = true }
        }) {
            SettingsView()
        }
        .fullScreenCover(isPresented: $showOnboarding, onDismiss: runPendingStart) {
            OnboardingView { start in
                onboardingDone = true
                pendingStart = start
                showOnboarding = false
            }
        }
        .fullScreenCover(isPresented: $showScanner) {
            DocumentScanner(onFinish: { images in
                showScanner = false
                importImages(images, namePrefix: "Scan")
            }, onCancel: { showScanner = false })
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showPhotos) {
            PhotoPicker(onFinish: { images in
                showPhotos = false
                importImages(images, namePrefix: "Photos")
            }, onCancel: { showPhotos = false })
        }
        .overlay(alignment: .top) { topOverlays }
        .animation(Theme.Motion.smooth, value: banner?.id)
        .animation(Theme.Motion.smooth, value: selecting)
        .animation(Theme.Motion.smooth, value: incoming)
    }

    @ViewBuilder
    private var topOverlays: some View {
        VStack(spacing: 8) {
            if let b = banner {
                BannerView(banner: b, expanded: bannerExpanded,
                           onAction: { handleBannerAction($0) },
                           onDismiss: { dismissBanner() })
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if importingCount > 0 || exportingTitle != nil {
                progressPill.transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.top, 8)
    }

    var importingCount: Int { pendingImports.count }

    private var progressPill: some View {
        HStack(spacing: 10) {
            if let title = exportingTitle {
                ProgressView(value: exportProgress)
                    .progressViewStyle(.linear)
                    .tint(Theme.Colors.ruleStrong)
                    .frame(width: 90)
                L("Exporting PDF…").font(Theme.Font.footnote).foregroundStyle(Theme.Colors.textPrimary)
                Text(title).font(Theme.Font.footnote).foregroundStyle(Theme.Colors.textTertiary).lineLimit(1)
            } else {
                ProgressView()
                L("Importing…").font(Theme.Font.footnote).foregroundStyle(Theme.Colors.textPrimary)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .floatingChrome(radius: 10)
        .accessibilityIdentifier(exportingTitle != nil ? "exportProgress" : "importProgress")
    }

    /// Incoming-PDF picker and select-mode bar. Attached to the detail column (LibraryView+Detail),
    /// not the whole split view, so they never cover the sidebar's "Recently Deleted" row.
    @ViewBuilder
    var bottomOverlays: some View {
        VStack(spacing: 10) {
            if let incoming {
                IncomingPicker(
                    title: incoming.title,
                    subjects: allFolders,
                    last: lastImportDest,
                    onPick: { dest in
                        lastImportDest = dest
                        importURLs(incoming.files, folder: dest.isEmpty ? nil : dest)
                        self.incoming = nil
                    },
                    onCancel: {
                        incoming.files.forEach { TempFiles.cleanup($0) }
                        self.incoming = nil
                    })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if selecting { selectionBar.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .padding(.bottom, 12)
    }
}

// MARK: - Non-modal destination picker for PDFs that arrive from other apps

struct IncomingPicker: View {
    let title: String
    let subjects: [String]
    let last: String
    let onPick: (String) -> Void
    let onCancel: () -> Void

    private var ordered: [String] {
        // Last choice first; "" is "Other".
        var list = [""] + subjects
        if let i = list.firstIndex(of: last), i != 0 { list.swapAt(0, i) }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.doc").font(.system(size: 14, weight: .semibold))
                Text(String(localized: "Save “\(title)” to", table: "Library"))
                    .font(Theme.Font.footnote.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Button(action: onCancel) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.Colors.textTertiary).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("incomingCancel")
            }
            .foregroundStyle(Theme.Colors.textPrimary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ordered, id: \.self) { dest in
                        let isLast = dest == last
                        Button { onPick(dest) } label: {
                            Group {
                                if dest.isEmpty { L("Other") } else { Text(dest) }
                            }
                            .font(.system(size: 14, weight: isLast ? .semibold : .regular))
                            .foregroundStyle(isLast ? LibraryColors.onPrimary : Theme.Colors.textPrimary)
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .background(isLast ? LibraryColors.primaryFill : Theme.Colors.surface,
                                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .hairline(radius: 9)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("incoming-\(dest.isEmpty ? "other" : dest)")
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: 560)
        .background(Theme.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .hairline(radius: 14)
        .elevation(.high)
        .padding(.horizontal, Theme.Space.l)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("incomingPicker")
    }
}
