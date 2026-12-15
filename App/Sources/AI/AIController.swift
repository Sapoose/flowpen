import SwiftUI
import UIKit
import Network

/// What the student selected.
struct AISelection: Equatable {
    var pageID: UUID
    /// Page overlay coordinates (see `AIPageProvider`).
    var region: CGRect
    var isFullPage: Bool
    /// Freehand lasso shape (page overlay coordinates), when the editor provides it.
    var outline: [CGPoint]? = nil

    /// Flattens a CGPath into ≤ 240 points (curve end points + control points are enough for display).
    static func points(from path: CGPath?) -> [CGPoint]? {
        guard let path else { return nil }
        var pts: [CGPoint] = []
        path.applyWithBlock { el in
            let e = el.pointee
            switch e.type {
            case .moveToPoint, .addLineToPoint: pts.append(e.points[0])
            case .addQuadCurveToPoint: pts.append(e.points[1])
            case .addCurveToPoint: pts.append(e.points[2])
            default: break
            }
        }
        guard pts.count >= 3 else { return nil }
        if pts.count > 240 {
            let step = Double(pts.count) / 240
            pts = (0..<240).map { pts[min(pts.count - 1, Int(Double($0) * step))] }
        }
        return pts
    }

    static func flatten(_ pts: [CGPoint]?) -> [Double]? {
        pts.map { $0.flatMap { [Double($0.x), Double($0.y)] } }
    }

    static func unflatten(_ v: [Double]?) -> [CGPoint]? {
        guard let v, v.count >= 6 else { return nil }
        return stride(from: 0, to: v.count - 1, by: 2).map { CGPoint(x: v[$0], y: v[$0 + 1]) }
    }
}

/// Lifecycle of the current answer.
enum AIPhase: Equatable {
    case idle
    case thinking            // request sent, no token yet
    case streaming
    case done
    case failed(AIFailure)
}

enum AIFailure: Equatable {
    case offline
    case quota(AIQuota?)
    case server
    case unauthorized
    case notConfigured
}

/// High-frequency streaming text. Observed ONLY by the answer body (the web view wrapper), so
/// tokens never invalidate the editor, toolbar or overlay.
@MainActor
final class AIStreamState: ObservableObject {
    @Published fileprivate(set) var liveText = ""
}

/// Answer lifecycle (a handful of changes per answer). Observed by the answer surface and the
/// selection outline, not by the editor.
@MainActor
final class AIAnswerStatus: ObservableObject {
    @Published fileprivate(set) var phase: AIPhase = .idle
    /// Model tier that is answering / answered the latest turn.
    @Published fileprivate(set) var model: String?
    @Published fileprivate(set) var downgraded = false
    /// Bumped when an attachment thumbnail finished loading (re-renders the answer body only).
    @Published fileprivate(set) var attachmentsVersion = 0
}

/// Central state of the AI layer for one open notebook. Created by the editor, which sets `provider`.
@MainActor
final class AIController: ObservableObject, AISelectionHandling {

    // MARK: Contract

    weak var provider: AIPageProvider? {
        didSet {
            if provider != nil { AIWebPool.warm() }
            guard provider?.notebookID != loadedNotebookID else { return }
            loadThreads()
        }
    }

    @Published private(set) var isBusy = false

    // MARK: Published UI state (coarse events only: open/close, thread finished, chips, threads list)

    @Published private(set) var selection: AISelection?
    @Published var chipsVisible = false
    @Published private(set) var answerVisible = false
    @Published private(set) var thread: AIThread?
    @Published private(set) var isOffline = false
    @Published private(set) var quota: AIQuota?
    private(set) var remaining: Int?
    @Published private(set) var threads: [AIThread] = []
    @Published var answerMode: AppSettings.AnswerMode
    /// AI history sheet (presented by AIOverlay; the editor may also present AIHistoryView itself).
    @Published var historyPresented = false
    /// Bumped every time the chip set is (re)shown, to restart the stagger animation.
    @Published private(set) var chipsGeneration = 0
    /// Short pulse when the user tries to use AI while offline (banner shakes).
    @Published private(set) var offlineNudge = 0
    /// Text the student selected in the answer ("Ask about this"); shown as a chip above the field.
    @Published private(set) var pendingQuote: String?
    /// Bumped to ask the follow-up field to take focus.
    @Published private(set) var focusFollowupTick = 0

    let speaker = AISpeaker()
    let stream = AIStreamState()
    let status = AIAnswerStatus()

    /// Streaming text of the answer in progress (lives in `stream`, flushed ~7×/s).
    var liveText: String {
        get { stream.liveText }
        set { if stream.liveText != newValue { stream.liveText = newValue } }
    }
    var phase: AIPhase {
        get { status.phase }
        set { if status.phase != newValue { status.phase = newValue } }
    }
    var model: String? {
        get { status.model }
        set { if status.model != newValue { status.model = newValue } }
    }
    var downgraded: Bool {
        get { status.downgraded }
        set { if status.downgraded != newValue { status.downgraded = newValue } }
    }

    // MARK: Private

    private var loadedNotebookID: UUID?
    private var streamTask: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?
    private var buffer = ""
    private var images: [UUID: AIImages] = [:]
    private var pendingMode: String = AIQuickAction.solve.rawValue
    private var pendingTier: String?
    private var thumbCache = NSCache<NSString, UIImage>()
    private let monitor = NWPathMonitor()

    init() {
        if TestMode.isUITest {
            // Deterministic UI tests: start docked, default card position.
            AppSettings.shared.answerMode = .panel
            UserDefaults.standard.removeObject(forKey: "aiCardX")
            UserDefaults.standard.removeObject(forKey: "aiCardY")
            UserDefaults.standard.removeObject(forKey: "aiSheetExpanded")
        }
        answerMode = AppSettings.shared.answerMode
        monitor.pathUpdateHandler = Self.pathHandler { [weak self] offline in self?.isOffline = offline }
        monitor.start(queue: DispatchQueue(label: "flowpen.ai.path"))
    }

    /// Built outside the main actor: NWPathMonitor calls it on its own queue.
    nonisolated private static func pathHandler(_ update: @escaping @MainActor (Bool) -> Void) -> (NWPath) -> Void {
        return { path in
            let offline = path.status != .satisfied
            Task { @MainActor in update(offline) }
        }
    }

    deinit {
        monitor.cancel()
        streamTask?.cancel()
        flushTask?.cancel()
    }

    // MARK: AISelectionHandling

    func didSelect(pageID: UUID, region: CGRect) {
        didSelect(pageID: pageID, region: region, outline: nil)
    }

    func didSelect(pageID: UUID, region: CGRect, outline: CGPath?) {
        guard region.width >= 4, region.height >= 4 else { return }
        if isOffline { offlineNudge += 1; warn() }
        selection = AISelection(pageID: pageID, region: region, isFullPage: false,
                                outline: AISelection.points(from: outline))
        showChips()
    }

    func didRequestFullPage(pageID: UUID) {
        if isOffline { offlineNudge += 1; warn() }
        let size = provider?.pageSize(of: pageID) ?? CGSize(width: 612, height: 792)
        selection = AISelection(pageID: pageID, region: CGRect(origin: .zero, size: size), isFullPage: true)
        UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.7)
        showChips()
    }

    func threads(on pageID: UUID) -> [AIThread] {
        threads.filter { $0.pageID == pageID }
    }

    func open(threadID: UUID) {
        guard let t = threads.first(where: { $0.id == threadID }) else { return }
        cancelStream()
        images = images.filter { $0.key == threadID }
        chipsVisible = false
        thread = t
        selection = AISelection(pageID: t.pageID, region: t.region.cgRect, isFullPage: t.isFullPage,
                                outline: AISelection.unflatten(t.outline))
        model = t.messages.last(where: { $0.role == .assistant })?.model
        downgraded = false
        liveText = ""
        phase = t.messages.last?.role == .assistant ? .done : .idle
        withAnimation(Theme.Motion.smooth) { answerVisible = true }
    }

    // MARK: Chips

    private func showChips() {
        speaker.stop()
        chipsGeneration += 1
        withAnimation(Theme.Motion.snappy) { chipsVisible = true }
    }

    func dismissChips() {
        withAnimation(.easeOut(duration: 0.15)) { chipsVisible = false }
        if !answerVisible { selection = nil }
    }

    // MARK: Actions

    /// Starts a new thread on the current selection.
    func run(_ action: AIQuickAction, question: String? = nil, tier: String? = nil) {
        guard let sel = selection, let provider else { return }
        cancelStream()
        speaker.stop()
        withAnimation(.easeOut(duration: 0.15)) { chipsVisible = false }

        var t = AIThread(pageID: sel.pageID, region: CodableRect(sel.region), isFullPage: sel.isFullPage)
        t.outline = AISelection.flatten(sel.outline)
        let q = question?.trimmingCharacters(in: .whitespacesAndNewlines)
        let userText = (action == .custom && !(q ?? "").isEmpty) ? q! : action.label
        t.messages.append(AIMessage(role: .user, text: userText, mode: action.rawValue))
        thread = t
        liveText = ""
        model = nil
        downgraded = false
        phase = .thinking
        withAnimation(Theme.Motion.smooth) { answerVisible = true }

        let threadID = t.id
        let pageText = provider.pageText(sel.pageID)
        let pageNumber = provider.pageNumber(of: sel.pageID)
        let firstText = AIRequestBuilder.firstTurnText(action: action, pageNumber: pageNumber,
                                                       isFullPage: sel.isFullPage, pageText: pageText,
                                                       question: action == .custom ? q : (q?.isEmpty == false ? q : nil))
        firstTexts[threadID] = firstText
        pendingMode = action.rawValue
        pendingTier = tier ?? defaultTier

        // Keep only the open thread's images in memory.
        images = images.filter { $0.key == threadID }
        streamTask = Task { [weak self, weak provider] in
            // `provider` is only borrowed for the duration of the render call.
            let imgs = await AIRequestBuilder.makeImages(provider: provider, pageID: sel.pageID,
                                                         region: sel.region, isFullPage: sel.isFullPage,
                                                         outline: sel.outline)
            guard !Task.isCancelled, let self else { return }
            guard let imgs else { self.fail(.server); return }
            self.images[threadID] = imgs
            self.storeImages(imgs, for: threadID)
            await self.stream()
        }
    }

    /// Sends a follow-up question on the open thread.
    func sendFollowup(_ text: String, display: String? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var t = thread, !isStreaming else { return }
        speaker.stop()
        if case .failed = phase, t.messages.last?.role == .user { t.messages.removeLast() }
        t.messages.append(AIMessage(role: .user, text: display ?? trimmed, mode: "followup"))
        if display != nil { followupPrompts[t.messages[t.messages.count - 1].id] = trimmed }
        thread = t
        liveText = ""
        phase = .thinking
        pendingMode = "followup"
        pendingTier = defaultTier
        startStream()
    }

    func sendFollowup(_ f: AIFollowup) {
        sendFollowup(f.prompt, display: f.label)
    }

    // MARK: Quote & ask

    func setQuote(_ text: String) {
        let clean = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 2 else { return }
        pendingQuote = clean.count > 600 ? String(clean.prefix(600)) + "…" : clean
        focusFollowupTick += 1
    }

    func clearQuote() { pendingQuote = nil }

    /// Sends what the student typed, prefixed with the pending quote as a Markdown blockquote.
    /// With a quote and no text, asks the default "Explain this part".
    func sendTyped(_ text: String) {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let q = pendingQuote {
            guard !isStreaming else { return }
            let question = typed.isEmpty ? AIL.a("Explain this part") : typed
            let quoted = q.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
            pendingQuote = nil
            sendFollowup(quoted + "\n\n" + question)
        } else {
            sendFollowup(typed)
        }
    }

    // MARK: Handwritten reply

    /// Sends a drawn reply (JPEG, white background) plus optional typed text as a follow-up turn.
    func sendDrawing(jpeg: Data, thumbnail: String?, text: String) {
        guard var t = thread, !isStreaming else { return }
        speaker.stop()
        if case .failed = phase, t.messages.last?.role == .user { t.messages.removeLast() }
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let msg = AIMessage(role: .user, text: typed.isEmpty ? AIL.t("Handwritten reply") : typed, mode: "followup")
        let file = "\(t.id.uuidString)-hand-\(msg.id.uuidString).jpg"
        var map = t.attachments ?? [:]
        map[msg.id.uuidString] = file
        t.attachments = map
        attachmentData[msg.id] = jpeg
        if let thumbnail { attachmentThumbs[msg.id] = thumbnail }
        let prompt = AIL.answerLanguage == "tr" ? "İşte el yazısı cevabım/sorum." : "Here is my handwritten reply/question."
        followupPrompts[msg.id] = typed.isEmpty ? prompt : prompt + "\n\n" + typed
        if let folder = aiFolder { Self.writeData(jpeg, to: folder.appendingPathComponent(file), folder: folder) }
        t.messages.append(msg)
        thread = t
        liveText = ""
        phase = .thinking
        pendingMode = "followup"
        pendingTier = defaultTier
        startStream()
    }

    /// Small data-URL thumbnail of a user turn's drawing; loads it in the background if needed.
    func attachmentThumbnail(for message: AIMessage, in t: AIThread) -> String? {
        if let s = attachmentThumbs[message.id] { return s }
        guard let file = t.attachments?[message.id.uuidString], let folder = aiFolder,
              !attachmentLoads.contains(message.id) else { return nil }
        attachmentLoads.insert(message.id)
        let url = folder.appendingPathComponent(file)
        let id = message.id
        Task { [weak self] in
            let thumb = await Task.detached(priority: .utility) { () -> String? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return AIDrawingRenderer.thumbnailDataURL(jpeg: data)
            }.value
            guard let self, let thumb else { return }
            self.attachmentThumbs[id] = thumb
            self.status.attachmentsVersion += 1
        }
        return nil
    }

    nonisolated private static func writeData(_ data: Data, to url: URL, folder: URL) {
        io.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Loads full-size drawing JPEGs for every user turn that has one (off the main thread).
    private func loadAttachments(for t: AIThread) async -> [UUID: Data] {
        var out: [UUID: Data] = [:]
        guard let map = t.attachments, !map.isEmpty else { return out }
        for m in t.messages where m.role == .user {
            guard let file = map[m.id.uuidString] else { continue }
            if let d = attachmentData[m.id] { out[m.id] = d; continue }
            guard let folder = aiFolder else { continue }
            let url = folder.appendingPathComponent(file)
            let data: Data? = await withCheckedContinuation { cont in
                Self.io.async { cont.resume(returning: try? Data(contentsOf: url)) }
            }
            if let data { attachmentData[m.id] = data; out[m.id] = data }
        }
        return out
    }

    /// Re-answers the last question with Opus.
    func strongerSolve() {
        guard var t = thread, !isStreaming else { return }
        if t.messages.last?.role == .assistant { t.messages.removeLast() }
        guard let lastUser = t.messages.last, lastUser.role == .user else { return }
        speaker.stop()
        thread = t
        liveText = ""
        phase = .thinking
        pendingMode = lastUser.mode == "followup" ? "followup" : (lastUser.mode ?? "solve")
        pendingTier = TestMode.forcedTier ?? "opus"
        startStream()
    }

    func retry() {
        guard let t = thread, t.messages.last?.role == .user else { return }
        if images[t.id] == nil && t.cropFile == nil {
            // Images never got made (e.g. a failed render): start the thread over.
            let action = AIQuickAction.from(t.messages.first?.mode) ?? .solve
            run(action, question: action == .custom ? t.messages.first?.text : nil, tier: pendingTier)
            return
        }
        liveText = ""
        phase = .thinking
        startStream()
    }

    func cancel() {
        cancelStream()
        if phase == .thinking || phase == .streaming {
            finishAnswer(stopReason: nil, cancelled: true)
        }
    }

    func closeAnswer() {
        cancelStream()
        if phase == .streaming { finishAnswer(stopReason: nil, cancelled: true) }
        speaker.stop()
        withAnimation(Theme.Motion.smooth) { answerVisible = false }
        selection = nil
        phase = .idle
    }

    func toggleAnswerMode() {
        withAnimation(Theme.Motion.smooth) {
            answerMode = answerMode == .panel ? .card : .panel
        }
        AppSettings.shared.answerMode = answerMode
    }

    /// Copies the latest answer. Default: readable plain text (Markdown stripped, LaTeX kept)
    /// with the Markdown source attached as a second representation; `asMarkdown` copies the source.
    func copyAnswer(asMarkdown: Bool = false) {
        guard let text = thread?.messages.last(where: { $0.role == .assistant })?.text else { return }
        if asMarkdown {
            UIPasteboard.general.string = text
        } else {
            UIPasteboard.general.items = [[
                "public.utf8-plain-text": AIAnswerText.plain(text),
                "net.daringfireball.markdown": text
            ]]
        }
    }

    func toggleSpeak() {
        if speaker.isSpeaking { speaker.stop(); return }
        guard let text = thread?.messages.last(where: { $0.role == .assistant })?.text else { return }
        speaker.speak(markdown: text, language: AIL.answerLanguage)
    }

    func deleteThread(_ id: UUID) {
        guard let t = threads.first(where: { $0.id == id }) else { return }
        threads.removeAll { $0.id == id }
        saveThreads()
        let folder = aiFolder
        for name in [t.cropFile, t.pageFile].compactMap({ $0 }) {
            if let folder { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        }
        images[id] = nil
        if thread?.id == id { closeAnswer(); thread = nil }
    }

    /// History tap: scroll the editor to the region and reopen the answer.
    func reveal(_ t: AIThread) {
        provider?.reveal(pageID: t.pageID, region: t.isFullPage ? nil : t.region.cgRect)
        open(threadID: t.id)
    }

    func refreshQuota() async {
        do {
            quota = try await AIClient.shared.fetchQuota()
        } catch {
            // Keep the cached value.
        }
    }

    // MARK: Derived

    var isStreaming: Bool { phase == .thinking || phase == .streaming }

    var defaultTier: String? {
        if let forced = TestMode.forcedTier { return forced }
        let tier = AppSettings.shared.modelTier
        return tier == .auto ? nil : tier.rawValue
    }

    /// Title for the answer header (chip name or the custom question).
    var title: String {
        guard let first = thread?.messages.first else { return "" }
        if let a = AIQuickAction.from(first.mode), a != .custom { return a.label }
        return first.text
    }

    /// Threads newest first.
    var sortedThreads: [AIThread] { threads.sorted { $0.createdAt > $1.createdAt } }

    var quotaLow: Bool {
        if let q = quota, q.limitTotal > 0 { return q.fraction >= 0.9 }
        if let r = remaining, let q = quota { return Double(r) <= Double(q.limitTotal) * 0.1 }
        return false
    }

    /// Cached crop thumbnail (no decoding here). Use `thumbnail(for:)` to load it.
    func cropImage(for t: AIThread) -> UIImage? {
        thumbCache.object(forKey: t.id.uuidString as NSString)
    }

    /// Loads, decodes and downsizes the crop thumbnail off the main thread; only the thumbnail is cached.
    func thumbnail(for t: AIThread) async -> UIImage? {
        let key = t.id.uuidString as NSString
        if let cached = thumbCache.object(forKey: key) { return cached }
        let data = images[t.id]?.crop
        let url = t.cropFile.flatMap { name in aiFolder?.appendingPathComponent(name) }
        let thumb: UIImage? = await Task.detached(priority: .utility) {
            guard let bytes = data ?? url.flatMap({ try? Data(contentsOf: $0) }),
                  let full = UIImage(data: bytes) else { return nil }
            let side: CGFloat = 168
            let k = side / max(1, max(full.size.width, full.size.height))
            let size = CGSize(width: max(1, full.size.width * k), height: max(1, full.size.height * k))
            return await full.byPreparingThumbnail(ofSize: size) ?? full
        }.value
        if let thumb { thumbCache.setObject(thumb, forKey: key) }
        return thumb
    }

    // MARK: Streaming

    private var streamGeneration = 0
    private var firstTexts: [UUID: String] = [:]
    private var followupPrompts: [UUID: String] = [:]
    /// Handwritten-reply JPEGs (full size, for the request) and their small data-URL thumbnails.
    private var attachmentData: [UUID: Data] = [:]
    private var attachmentThumbs: [UUID: String] = [:]
    private var attachmentLoads: Set<UUID> = []

    private func startStream() {
        cancelStream()
        streamTask = Task { [weak self] in await self?.stream() }
    }

    private func cancelStream() {
        streamTask?.cancel()
        streamTask = nil
        flushTask?.cancel()
        flushTask = nil
        streamGeneration += 1
        isBusy = false
    }

    /// Cancels everything and drops the provider. Called by the editor on disappear.
    func teardown() {
        cancelStream()
        speaker.stop()
        chipsVisible = false
        answerVisible = false
        historyPresented = false
        selection = nil
        phase = .idle
        liveText = ""
        buffer = ""
        images = [:]
        thumbCache.removeAllObjects()
        provider = nil
    }

    private func stream() async {
        guard let t = thread, !Task.isCancelled else { return }
        if isOffline {
            fail(.offline); return
        }
        guard let imgs = await loadImages(for: t) else {
            if !Task.isCancelled { fail(.server) }
            return
        }
        guard !Task.isCancelled else { return }
        streamGeneration += 1
        let generation = streamGeneration
        isBusy = true
        // A cancelled older stream must not clear the busy flag of a newer one.
        defer { if generation == streamGeneration { isBusy = false } }

        var sendThread = t
        for i in sendThread.messages.indices {
            if let p = followupPrompts[sendThread.messages[i].id] { sendThread.messages[i].text = p }
        }
        let firstText = firstTexts[t.id] ?? fallbackFirstText(for: t)
        let drawings = await loadAttachments(for: t)
        guard !Task.isCancelled else { return }
        let messages = AIRequestBuilder.messages(for: sendThread, images: imgs, firstText: firstText,
                                                 attachments: drawings)
        let body = AIRequestBuilder.body(mode: pendingMode, tier: pendingTier, pageInfo: pageInfo(for: t),
                                         messages: messages)
        buffer = ""
        var stopReason: String?
        do {
            for try await event in AIClient.shared.ask(body: body) {
                if Task.isCancelled { return }
                switch event {
                case let .meta(m, d, r):
                    model = m
                    downgraded = d
                    remaining = r
                    if let r, var q = quota {
                        q.usedTotal = max(0, q.limitTotal - r)
                        if m == "opus" { q.usedOpus += 1 }
                        quota = q
                    }
                case .text(let s):
                    buffer += s
                    scheduleFlush()
                case .stop(let r):
                    stopReason = r
                }
            }
            if Task.isCancelled { return }
            finishAnswer(stopReason: stopReason, cancelled: false)
        } catch is CancellationError {
            return
        } catch let e as AIError {
            if Task.isCancelled { return }
            switch e {
            case .offline: fail(.offline)
            case .quota(let q):
                if let q { quota = q }
                fail(.quota(q))
            case .unauthorized: fail(.unauthorized)
            case .notConfigured: fail(.notConfigured)
            case .server: fail(.server)
            }
        } catch {
            if Task.isCancelled { return }
            fail(.server)
        }
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            // ~7 Hz: coalesces many tokens into one UI update.
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard let self, !Task.isCancelled else { return }
            self.flushTask = nil
            self.liveText = self.buffer
            if self.phase == .thinking { self.phase = .streaming }
        }
    }

    private func finishAnswer(stopReason: String?, cancelled: Bool) {
        flushTask?.cancel()
        flushTask = nil
        var text = buffer
        if stopReason == "refusal" {
            let note = AIL.t("I can't help with this one. Try circling a different part of the page, or ask in another way.")
            text = text.isEmpty ? "_\(note)_" : text + "\n\n_\(note)_"
        } else if stopReason == "max_tokens" {
            text += "\n\n…"
        }
        guard var t = thread else { return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if cancelled { phase = .idle; liveText = ""; return }
            fail(.server); return
        }
        // Model-suggested follow-ups arrive as a trailing ```followups block: keep them apart.
        let (clean, suggestions) = AIAnswerText.extractFollowups(text)
        text = clean
        t.followups = suggestions.isEmpty ? nil : suggestions
        t.messages.append(AIMessage(role: .assistant, text: text, mode: nil, model: model))
        thread = t
        liveText = ""
        buffer = ""
        phase = .done
        upsert(t)
        if !cancelled {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if AppSettings.shared.speakAnswers { speaker.speak(markdown: text, language: AIL.answerLanguage) }
        }
    }

    private func fail(_ f: AIFailure) {
        flushTask?.cancel()
        flushTask = nil
        liveText = buffer
        phase = .failed(f)
        if f == .offline { offlineNudge += 1 }
        warn()
    }

    private func warn() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    private func pageInfo(for t: AIThread) -> String {
        var info = provider?.documentInfo ?? ""
        if let n = provider?.pageNumber(of: t.pageID) {
            info += info.isEmpty ? "Page \(n)" : " — page \(n)"
        }
        return info
    }

    private func fallbackFirstText(for t: AIThread) -> String {
        let action = AIQuickAction.from(t.messages.first?.mode) ?? .custom
        return AIRequestBuilder.firstTurnText(action: action, pageNumber: provider?.pageNumber(of: t.pageID),
                                              isFullPage: t.isFullPage, pageText: provider?.pageText(t.pageID),
                                              question: action == .custom ? t.messages.first?.text : nil)
    }

    // MARK: Persistence

    private var aiFolder: URL? {
        guard let id = provider?.notebookID ?? loadedNotebookID else { return nil }
        return LibraryStore.shared.aiFolder(for: id)
    }

    private var threadsURL: URL? { aiFolder?.appendingPathComponent("threads.json") }

    /// Serial queue for threads.json and JPEG IO (never on the main thread).
    private static let io = DispatchQueue(label: "flowpen.ai.io", qos: .utility)

    private func loadThreads() {
        let nb = provider?.notebookID
        loadedNotebookID = nb
        images = [:]
        thumbCache.removeAllObjects()
        if !threads.isEmpty { threads = [] }
        guard let url = threadsURL else { return }
        Self.readThreads(url) { [weak self] list in
            guard let self, self.loadedNotebookID == nb, !list.isEmpty else { return }
            // Keep anything created meanwhile (unlikely) on top of what was on disk.
            let fresh = self.threads.filter { t in !list.contains(where: { $0.id == t.id }) }
            self.threads = list + fresh
        }
    }

    nonisolated private static func readThreads(_ url: URL, done: @escaping @MainActor ([AIThread]) -> Void) {
        io.async {
            let list = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder.flowpen.decode([AIThread].self, from: $0) } ?? []
            Task { @MainActor in done(list) }
        }
    }

    /// Encodes and writes threads.json off the main thread (called once per finished answer / delete).
    private func saveThreads() {
        guard let folder = aiFolder, let url = threadsURL else { return }
        Self.writeThreads(threads, folder: folder, url: url)
    }

    nonisolated private static func writeThreads(_ list: [AIThread], folder: URL, url: URL) {
        io.async {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let data = try JSONEncoder.flowpen.encode(list)
                try data.write(to: url, options: .atomic)
            } catch {
                // Non-fatal: history just won't persist this time.
            }
        }
    }

    private func upsert(_ t: AIThread) {
        var t = t
        t.cropFile = t.cropFile ?? "\(t.id.uuidString)-crop.jpg"
        if images[t.id]?.page != nil || t.pageFile != nil {
            t.pageFile = t.pageFile ?? "\(t.id.uuidString)-page.jpg"
        }
        if thread?.id == t.id { thread = t }
        if let i = threads.firstIndex(where: { $0.id == t.id }) { threads[i] = t } else { threads.append(t) }
        saveThreads()
    }

    private func storeImages(_ imgs: AIImages, for id: UUID) {
        guard let folder = aiFolder else { return }
        Self.writeImages(imgs, folder: folder, id: id)
    }

    nonisolated private static func writeImages(_ imgs: AIImages, folder: URL, id: UUID) {
        io.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? imgs.crop.write(to: folder.appendingPathComponent("\(id.uuidString)-crop.jpg"), options: .atomic)
            if let p = imgs.page {
                try? p.write(to: folder.appendingPathComponent("\(id.uuidString)-page.jpg"), options: .atomic)
            }
        }
    }

    /// Reads a saved thread's JPEGs off the main thread (follow-ups on threads from history).
    private func loadImages(for t: AIThread) async -> AIImages? {
        if let cached = images[t.id] { return cached }
        guard let folder = aiFolder, let name = t.cropFile else { return nil }
        let cropURL = folder.appendingPathComponent(name)
        let pageURL = t.pageFile.map { folder.appendingPathComponent($0) }
        let imgs: AIImages? = await withCheckedContinuation { cont in
            Self.io.async {
                guard let crop = try? Data(contentsOf: cropURL) else { cont.resume(returning: nil); return }
                let page = pageURL.flatMap { try? Data(contentsOf: $0) }
                cont.resume(returning: AIImages(crop: crop, page: page))
            }
        }
        if let imgs { images = images.filter { $0.key == t.id }; images[t.id] = imgs }
        return imgs
    }
}
