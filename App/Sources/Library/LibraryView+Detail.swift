import SwiftUI

extension LibraryView {

    // MARK: Detail

    var detail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if searchOpen {
                    searchField.padding(.top, 18)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if sidebarHidden {
                    if creatingFolder {
                        NewSubjectEditor(name: $newFolderName, color: $newFolderColor,
                                         onCommit: commitNewFolder, onCancel: cancelNewFolder)
                            .padding(.top, 14)
                    }
                    tabRow.padding(.top, 14)
                }
                if !continueNotebooks.isEmpty {
                    ContinueShelf(notebooks: continueNotebooks, compact: isCompact) { onOpen($0) }
                        .padding(.top, 24)
                        .transition(.opacity)
                }
                sectionHeader.padding(.top, 28)
                content.padding(.top, 20)
            }
            .padding(.horizontal, isCompact ? Theme.Space.l : Theme.Space.screenMargin)
            .padding(.top, topInset)
            .padding(.bottom, selecting ? 120 : Theme.Space.huge)
        }
        .scrollDismissesKeyboard(.interactively)
        // Pin the header to the status bar inset (see `topInset`) rather than the column's own top
        // safe area, which jumps by the hidden nav bar's height on return from the editor.
        .ignoresSafeArea(.container, edges: .top)
        .background(Theme.Colors.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .dropDestination(for: DroppedPDF.self) { items, _ in
            guard !items.isEmpty else { return false }
            importURLs(items.map(\.url), folder: currentFolderName)
            return true
        } isTargeted: { targeted in
            withAnimation(Theme.Motion.fade) { dropTargeted = targeted }
        }
        .overlay {
            if dropTargeted { dropOverlay }
        }
        .overlay(alignment: .bottom) { bottomOverlays }
    }

    private var dropOverlay: some View {
        ZStack {
            Theme.Colors.bg.opacity(0.55)
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.Colors.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            VStack(spacing: 8) {
                Image(systemName: "arrow.down.doc").font(.system(size: 30, weight: .light))
                if let f = currentFolderName {
                    Text(String(localized: "Drop to add to \(f)", table: "Library")).font(Theme.Font.serifHeadline)
                } else {
                    L("Drop PDFs to import").font(Theme.Font.serifHeadline)
                }
            }
            .foregroundStyle(Theme.Colors.textPrimary)
        }
        .padding(Theme.Space.m)
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    // MARK: Header

    var eyebrowText: String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return "FLOWPEN · " + f.string(from: Date()).uppercased(with: Locale.current)
    }

    func navIcon(_ name: String, id: String, label: LocalizedStringKey,
                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityIdentifier(id)
        .accessibilityLabel(Text(label, tableName: "Library"))
    }

    func textButton(_ key: LocalizedStringKey, id: String, bold: Bool = false,
                    action: @escaping () -> Void) -> some View {
        Button(action: action) {
            L(key)
                .font(.system(size: 15, weight: bold ? .semibold : .regular))
                .foregroundStyle(Theme.Colors.textPrimary)
                .padding(.horizontal, 8)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityIdentifier(id)
    }

    var navRow: some View {
        HStack(spacing: 2) {
            if selecting {
                textButton(selectedIDs.count == visible.count && !visible.isEmpty ? "Deselect all" : "Select all",
                           id: "selectAllButton") { selectAllVisible() }
                    .padding(.leading, -8)
                Spacer()
                Text(String(localized: "\(selectedIDs.count) selected", table: "Library"))
                    .font(Theme.Font.subhead)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .accessibilityIdentifier("selectionCount")
                Spacer()
                textButton("Done", id: "selectDoneButton", bold: true) { exitSelect() }
                    .padding(.trailing, -8)
            } else {
                if !isCompact {
                    navIcon("sidebar.left", id: "sidebarToggle", label: "Sidebar") {
                        withAnimation(Theme.Motion.smooth) {
                            columnVisibility = sidebarHidden ? .all : .detailOnly
                        }
                    }
                    .padding(.leading, -12)
                }
                Spacer()
                if filter != .trash && !store.notebooks.isEmpty {
                    textButton("Select", id: "selectButton") { enterSelect() }
                }
                navIcon(searchOpen ? "xmark" : "magnifyingglass",
                        id: "searchButton", label: "Search") { toggleSearch() }
                navIcon("gearshape", id: "settingsButton", label: "Settings") { showSettings = true }
                    .padding(.trailing, -12)
            }
        }
        .frame(height: 44)
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            navRow
            Text(eyebrowText)
                .font(Theme.Font.eyebrow)
                .tracking(0.8)
                .foregroundStyle(Theme.Colors.textTertiary)
                .lineLimit(1)
                .padding(.top, 2)
            HStack(alignment: .lastTextBaseline, spacing: Theme.Space.m) {
                L("Library")
                    .font(isCompact ? Theme.Font.display : Theme.Font.largeTitle)
                    .tracking(-0.6)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Theme.Space.m)
                newButton
            }
        }
    }

    var newButton: some View {
        Button { showNewPopover.toggle() } label: {
            PrimaryCapsuleLabel(key: "New", systemImage: "plus", showsChevron: !isCompact)
        }
        .buttonStyle(TilePressStyle())
        .hoverEffect(.lift)
        .accessibilityIdentifier("importButton")
        .popover(isPresented: $showNewPopover, arrowEdge: .top) {
            NewNotebookPopover(
                subjects: allFolders,
                initialSubject: currentFolderName,
                suggestedName: suggestedNotebookName(),
                subjectColor: { folderColor($0) },
                onCreate: { createNotebook($0) },
                onImport: { handlePopoverImport($0) })
            .presentationCompactAdaptation(.popover)
        }
    }

    var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Theme.Colors.textTertiary)
            TextField(text: $query) {
                L("Search notebooks")
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .foregroundStyle(Theme.Colors.textPrimary)
            .focused($searchFocused)
            .accessibilityIdentifier("searchField")
            Button { toggleSearch() } label: {
                if query.isEmpty {
                    L("Cancel").font(Theme.Font.footnote).foregroundStyle(Theme.Colors.textSecondary)
                } else {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.Colors.textTertiary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("searchCancel")
            .accessibilityLabel(Text("Clear", tableName: "Library"))
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(Theme.Colors.surface,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous))
        .hairline(radius: Theme.Radius.field)
    }

    // MARK: Tabs (sidebar hidden)

    var tabRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 22) {
                tab(title: L("All"), color: nil, selected: filter == .all, id: "chip-all", key: nil, folder: nil) { selection = .all }
                tab(title: L("Recent"), color: nil, selected: filter == .recent, id: "chip-recent", key: nil, folder: nil) { selection = .recent }
                tab(title: L("Favorites"), color: nil, selected: filter == .favorites, id: "chip-favorites", key: nil, folder: nil) { selection = .favorites }
                tab(title: L("Unfiled"), color: nil, selected: filter == .unfiled, id: "chip-unfiled", key: "tab-unfiled", folder: .some(nil)) { selection = .unfiled }
                ForEach(allFolders, id: \.self) { name in
                    tab(title: Text(name), color: dotColor(for: name),
                        selected: filter == .folder(name), id: "chip-\(name)",
                        key: "tab-\(name)", folder: .some(name)) {
                        selection = .folder(name)
                    }
                }
                tab(title: L("Recently Deleted"), color: nil, selected: filter == .trash, id: "chip-trash", key: nil, folder: nil) { selection = .trash }
                Button { startNewFolder() } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chip-new")
                .accessibilityLabel(Text("New Subject", tableName: "Library"))
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 44)
        .background(alignment: .bottom) {
            Rectangle().fill(Theme.Colors.rule).frame(height: Theme.Line.rule)
        }
    }

    func tab(title: Text, color: Color?, selected: Bool, id: String, key: String?, folder: String??,
             action: @escaping () -> Void) -> some View {
        let button = Button {
            withAnimation(Theme.Motion.snappy) { action() }
        } label: {
            HStack(spacing: 7) {
                if let color {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(color).frame(width: 8, height: 8)
                }
                title
                    .font(.system(size: 15, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                    .lineLimit(1)
            }
            .frame(height: 44)
            .overlay(alignment: .bottom) {
                if selected || (key != nil && dropTargetKey == key) {
                    Rectangle().fill(Theme.Colors.ruleStrong).frame(height: Theme.Line.section)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
        return Group {
            if let key, let folder {
                button.subjectDrop(key: key, folder: folder, view: self)
            } else {
                button
            }
        }
    }

    // MARK: Section header

    var sectionTitle: Text {
        switch filter {
        case .all: return L("All notebooks")
        case .recent: return L("Recent")
        case .favorites: return L("Favorites")
        case .unfiled: return L("Unfiled")
        case .trash: return L("Recently Deleted")
        case .folder(let n): return Text(n)
        }
    }

    var sectionHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(Theme.Colors.ruleStrong).frame(height: Theme.Line.section)
            HStack(alignment: .lastTextBaseline, spacing: 10) {
                sectionTitle
                    .font(Theme.Font.title)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(String(localized: "\(query.isEmpty ? scoped.count : visible.count) notebooks", table: "Library"))
                    .font(Theme.Font.number)
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if filter != .trash && !scoped.isEmpty {
                    if filter != .recent { sortMenu }
                    layoutToggle
                }
            }
        }
    }

    var sortMenu: some View {
        Menu {
            Picker(selection: $sortRaw) {
                ForEach(LibrarySort.allCases) { s in
                    Label { L(s.title) } icon: { Image(systemName: s.symbol) }
                        .tag(s.rawValue)
                }
            } label: {
                L("Sort by")
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                if isCompact {
                    Image(systemName: "arrow.up.arrow.down").font(.system(size: 14, weight: .medium))
                } else {
                    L("Sort:").foregroundStyle(Theme.Colors.textSecondary)
                    L(sort.title).fontWeight(.semibold).foregroundStyle(Theme.Colors.textPrimary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }
            .font(Theme.Font.footnote)
            .foregroundStyle(Theme.Colors.textPrimary)
            .lineLimit(1)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .hoverEffect(.highlight)
        .accessibilityIdentifier("sortButton")
        .accessibilityLabel(Text("Sort", tableName: "Library"))
    }

    var layoutToggle: some View {
        HStack(spacing: 0) {
            layoutButton("square.grid.2x2", "grid", "layoutGrid")
            layoutButton("list.bullet", "list", "layoutList")
        }
        .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .hairline(radius: 8)
    }

    private func layoutButton(_ symbol: String, _ value: String, _ id: String) -> some View {
        let selected = layoutRaw == value
        return Button { withAnimation(Theme.Motion.snappy) { layoutRaw = value } } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? Theme.Colors.textPrimary : Theme.Colors.textTertiary)
                .frame(width: 36, height: 32)
                .background(selected ? Theme.Colors.accentSoft : Color.clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .padding(2)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Content

    @ViewBuilder
    var content: some View {
        if filter == .trash {
            TrashManager(query: query)
        } else if store.notebooks.isEmpty && pendingImports.isEmpty {
            emptyLibrary
        } else if visible.isEmpty && pendingImports.isEmpty {
            emptyScope
        } else if isList {
            listContent
        } else {
            gridContent
        }
    }

    var dashedFrame: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
            .strokeBorder(Theme.Colors.rule, style: StrokeStyle(lineWidth: 1, dash: [6, 5]))
    }

    @ViewBuilder
    var emptyScope: some View {
        if !query.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 30, weight: .light))
                    .foregroundStyle(Theme.Colors.textTertiary)
                Text(String(localized: "No results for “\(query)”", table: "Library"))
                    .font(Theme.Font.serifHeadline)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .multilineTextAlignment(.center)
                if filter != .all {
                    Button { withAnimation(Theme.Motion.snappy) { selection = .all } } label: {
                        L("Search in all subjects")
                            .font(Theme.Font.subhead)
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .underline()
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("searchAllSubjects")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 36)
        } else {
            VStack(spacing: Theme.Space.s) {
                Image(systemName: emptyScopeSymbol)
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .padding(.bottom, 4)
                emptyScopeTitle
                    .font(Theme.Font.serifHeadline)
                    .foregroundStyle(Theme.Colors.textPrimary)
                emptyScopeHint
                    .font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                if let f = currentFolderName {
                    Button { showNewPopover = true } label: {
                        SecondaryButtonLabel(key: "New notebook", systemImage: "square.and.pencil")
                    }
                    .buttonStyle(TilePressStyle())
                    .padding(.top, Theme.Space.m)
                    .accessibilityIdentifier("emptySubjectNew-\(f)")
                }
            }
            .padding(.vertical, 56)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
            .background(dashedFrame)
        }
    }

    private var emptyScopeSymbol: String {
        switch filter {
        case .favorites: return "star"
        case .unfiled: return "tray"
        case .recent: return "clock"
        default: return "folder"
        }
    }

    private var emptyScopeTitle: Text {
        switch filter {
        case .favorites: return L("No favorites yet")
        case .unfiled: return L("Everything is filed")
        case .folder(let n): return Text(String(localized: "No notebooks in \(n)", table: "Library"))
        default: return L("Nothing here yet")
        }
    }

    private var emptyScopeHint: Text {
        switch filter {
        case .favorites: return L("Star a notebook from its long-press menu.")
        case .unfiled: return L("Notebooks without a subject show up here.")
        case .folder: return L("Drag a notebook or a PDF here, or start a new one.")
        default: return L("Move a notebook here with its long-press menu.")
        }
    }

    var emptyLibrary: some View {
        VStack(spacing: Theme.Space.xl) {
            ZStack {
                BookCover(color: .plum, symbol: "function")
                    .frame(width: 76).rotationEffect(.degrees(-8)).offset(x: -50, y: 6)
                BookCover(color: .lagoon, symbol: "atom")
                    .frame(width: 76).rotationEffect(.degrees(8)).offset(x: 50, y: 6)
                BookCover(color: .ink, symbol: "book.closed")
                    .frame(width: 76).offset(y: -6)
            }
            .frame(height: 136)
            .accessibilityHidden(true)

            VStack(spacing: Theme.Space.s) {
                L("No notebooks yet")
                    .font(Theme.Font.display)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .multilineTextAlignment(.center)
                L("Import a PDF and start studying with your Pencil.")
                    .font(Theme.Font.callout)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            VStack(spacing: Theme.Space.m) {
                Button { quickBlank() } label: {
                    PrimaryCapsuleLabel(key: "Blank notebook (Lined)", systemImage: "square.and.pencil")
                }
                .buttonStyle(TilePressStyle())
                .accessibilityIdentifier("emptyNewButton")
                Button { showImporter = true } label: {
                    SecondaryButtonLabel(key: "Import PDF", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(TilePressStyle())
                .accessibilityIdentifier("emptyImportButton")
            }
            HStack(spacing: 10) {
                Rectangle().fill(Theme.Colors.rule).frame(width: 28, height: 1)
                Eyebrow("Or drop PDFs anywhere on this page")
                Rectangle().fill(Theme.Colors.rule).frame(width: 28, height: 1)
            }
            .padding(.top, Theme.Space.xs)
        }
        .frame(maxWidth: 420)
        .padding(.vertical, 56)
        .padding(.horizontal, Theme.Space.xxl)
        .frame(maxWidth: .infinity)
        .background(dashedFrame)
    }

    func quickBlank() {
        do {
            let nb = try store.createBlankNotebook(title: suggestedNotebookName(), folder: nil, paper: .lined)
            after(120) { onOpen(nb) }
        } catch {
            showError(error.localizedDescription)
        }
    }

    // MARK: Grid / list

    var gridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: isCompact ? 130 : 150, maximum: 230), spacing: Theme.Space.gridGutter)]
    }

    @ViewBuilder
    func card(_ nb: Notebook) -> some View {
        NotebookCard(notebook: nb, env: env(for: nb), actions: actions(for: nb), renameText: $renameText)
            .popover(isPresented: stylePopoverBinding(nb), arrowEdge: .bottom) {
                ColorIconSheet(notebook: nb) { store.update($0) }
                    .presentationCompactAdaptation(.popover)
            }
    }

    @ViewBuilder
    func row(_ nb: Notebook) -> some View {
        NotebookListRow(notebook: nb, env: env(for: nb), actions: actions(for: nb), renameText: $renameText)
            .popover(isPresented: stylePopoverBinding(nb), arrowEdge: .bottom) {
                ColorIconSheet(notebook: nb) { store.update($0) }
                    .presentationCompactAdaptation(.popover)
            }
    }

    private var groups: [(String, [Notebook])] {
        var order: [String] = []
        var dict: [String: [Notebook]] = [:]
        for nb in visible {
            let key = nb.folder ?? ""
            if dict[key] == nil { order.append(key) }
            dict[key, default: []].append(nb)
        }
        return order.map { ($0, dict[$0] ?? []) }
    }

    @ViewBuilder
    var gridContent: some View {
        if sort == .subject && filter != .recent && currentFolderName == nil {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(groups, id: \.0) { group in
                    VStack(alignment: .leading, spacing: 12) {
                        Eyebrow(verbatim: group.0.isEmpty ? String(localized: "Unfiled", table: "Library") : group.0)
                        LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 28) {
                            ForEach(group.1) { nb in card(nb) }
                        }
                    }
                }
            }
        } else {
            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 28) {
                ForEach(pendingImports) { p in PendingCard(name: p.name) }
                ForEach(visible) { nb in card(nb) }
            }
            .animation(Theme.Motion.smooth, value: visible.map(\.id))
        }
    }

    @ViewBuilder
    var listContent: some View {
        LazyVStack(spacing: 0) {
            ForEach(pendingImports) { p in
                HStack(spacing: 12) {
                    ProgressView()
                    Text(p.name).font(Theme.Font.subhead).foregroundStyle(Theme.Colors.textSecondary)
                    Spacer()
                }
                .padding(.vertical, 14)
            }
            ForEach(visible) { nb in row(nb) }
        }
        .animation(Theme.Motion.smooth, value: visible.map(\.id))
    }

    // MARK: Selection bar

    var selectionBar: some View {
        HStack(spacing: 0) {
            Menu {
                Button { move(Array(selectedIDs), to: nil); exitSelect() } label: { LLabel("No Subject", "tray") }
                ForEach(allFolders, id: \.self) { name in
                    Button { move(Array(selectedIDs), to: name); exitSelect() } label: { Text(name) }
                }
                Divider()
                Button { pendingMove = Array(selectedIDs); startNewFolder(); exitSelect() } label: {
                    LLabel("New Subject…", "plus")
                }
            } label: {
                barItem("folder", "Move to…")
            }
            .accessibilityIdentifier("bulkMove")

            Button {
                let all = selectedNotebooks
                let makeFav = !all.allSatisfy { $0.favorite == true }
                all.forEach { store.setFavorite(makeFav, for: $0.id) }
                exitSelect()
            } label: { barItem("star", "Favorite") }
                .accessibilityIdentifier("bulkFavorite")

            Button { duplicate(selectedNotebooks); exitSelect() } label: { barItem("plus.square.on.square", "Duplicate") }
                .accessibilityIdentifier("bulkDuplicate")

            Button { export(selectedNotebooks); exitSelect() } label: { barItem("square.and.arrow.up", "Export") }
                .accessibilityIdentifier("bulkExport")

            Button { trash(selectedNotebooks); exitSelect() } label: { barItem("trash", "Delete", danger: true) }
                .accessibilityIdentifier("bulkDelete")
        }
        .buttonStyle(.plain)
        .disabled(selectedIDs.isEmpty)
        .opacity(selectedIDs.isEmpty ? 0.45 : 1)
        .padding(.horizontal, 6)
        .frame(maxWidth: 520)
        .floatingChrome(radius: Theme.Radius.toolbar)
        .padding(.horizontal, Theme.Space.l)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("selectionBar")
    }

    private func barItem(_ symbol: String, _ title: LocalizedStringKey, danger: Bool = false) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 18, weight: .regular))
            L(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(danger ? Theme.Colors.danger : Theme.Colors.textPrimary)
        .frame(maxWidth: .infinity)
        .frame(height: 56)
        .contentShape(Rectangle())
    }
}

/// Placeholder shown while a PDF is being imported.
struct PendingCard: View {
    let name: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Color(light: Color(hex: 0xFFFEFA), dark: Color(hex: 0xE9E5DC))
                ProgressView()
            }
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .hairline(radius: 5)
            .padding(.trailing, 5).padding(.bottom, 5)
            Text(name).font(Theme.Font.subhead).foregroundStyle(Theme.Colors.textSecondary).lineLimit(1)
            L("Importing…").font(Theme.Font.footnote).foregroundStyle(Theme.Colors.textTertiary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pendingImport")
    }
}
