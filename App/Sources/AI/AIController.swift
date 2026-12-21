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
    /// Real progress before the first token.
    @Published fileprivate(set) var stage: AIStage = .preparing
    /// Bumped when the open thread's crop JPEG becomes available (header thumbnail).
    @Published fileprivate(set) var imagesVersion = 0
    /// One-shot command for the answer web view.
    @Published fileprivate(set) var jsCommand: AIJSCommand?
    /// Request to open the reply canvas (from "I'll write it" on a guided step).
    @Published fileprivate(set) var drawRequest: AIDrawRequest?
    /// Second opinion: which variant of the latest answer is shown (0 = first, 1 = second).
    @Published var variant = 1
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
    @Published private(set) var threads: [AIThread] = [] {
        didSet { notePageIDs = Array(Set(threads.flatMap { ($0.notes ?? []).map(\.pageID) })) }
    }
    /// Pages that carry AI notes (cached; read by the viewport tracker every frame).
    private(set) var notePageIDs: [UUID] = []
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
    /// What the pre-pass read in the current selection (nil until it arrives / offline).
    @Published private(set) var reading: AIReading?
    /// True while the reading pre-pass for the current selection is in flight (the tray reserves
    /// the "I read" row from the start so nothing moves when it lands).
    @Published private(set) var readingPending = false
    /// The tray shows the "I read" row for this selection (decided when the tray opens, so the
    /// row never appears or disappears under the student's finger).
    @Published private(set) var readingRowReserved = false
    /// The student's correction of `reading` ("Fix").
    @Published private(set) var readingOverride: String?
    /// Status pins for the open line-by-line check.
    @Published private(set) var checkPins: [AICheckPin] = []
    /// Questions asked offline, waiting for the connection.
    @Published private(set) var queuedCount = 0
    /// "Try first": steps reveal one at a time, final answer hidden until asked.
    @Published var tryFirst: Bool = UserDefaults.standard.bool(forKey: "aiTryFirst") {
        didSet { UserDefaults.standard.set(tryFirst, forKey: "aiTryFirst") }
    }

    /// The AI permission sheet is showing (presented by AIOverlay).
    @Published var consentPresented = false
    /// What the student was doing when the sheet came up; runs after "Allow".
    private var afterConsent: (@MainActor () -> Void)?
    private var consentObserver: NSObjectProtocol?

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
    /// Request options for the stream in flight.
    private var pendingGuided = false
    private var pendingCheck = false
    private var pendingSecond = false
    /// Resume after a dropped stream: the partial text the continuation is appended to.
    private var pendingResumePrefix: String?
    /// Images rendered at selection time (reused by the first request on that selection).
    private var prefetched: (selection: AISelection, images: AIImages)?
    private var readingTask: Task<Void, Never>?
    private var queueTask: Task<Void, Never>?
    /// NWPathMonitor briefly reports "unsatisfied" on Wi-Fi hand-offs: only treat the device as
    /// offline after this long continuously offline. Back online is applied immediately.
    private static let offlineDebounce: UInt64 = 2_500_000_000
    private var offlineDebounceTask: Task<Void, Never>?
    private var jsCounter = 0

    init() {
        if TestMode.isUITest {
            // Deterministic UI tests: start docked, default card position.
            AppSettings.shared.answerMode = .panel
            UserDefaults.standard.removeObject(forKey: "aiCardX")
            UserDefaults.standard.removeObject(forKey: "aiCardY")
            UserDefaults.standard.removeObject(forKey: "aiSheetExpanded")
        }
        answerMode = AppSettings.shared.answerMode
        monitor.pathUpdateHandler = Self.pathHandler { [weak self] offline in
            self?.pathChanged(offline: offline)
        }
        monitor.start(queue: DispatchQueue(label: "flowpen.ai.path"))
        consentObserver = NotificationCenter.default.addObserver(
            forName: AIConsent.withdrawn, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.consentWithdrawn() }
            }
        #if DEBUG
        let latexFailures = AIMathText.selfCheckFailures()
        if !latexFailures.isEmpty { print("AIMathText self-check failed:\n" + latexFailures.joined(separator: "\n")) }
        #endif
    }

    /// Debounced connectivity: offline only after `offlineDebounce` without a path; online at once.
    private func pathChanged(offline: Bool) {
        if offline {
            guard !isOffline, offlineDebounceTask == nil else { return }
            offlineDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: Self.offlineDebounce)
                guard let self, !Task.isCancelled else { return }
                self.offlineDebounceTask = nil
                self.isOffline = true
            }
        } else {
            offlineDebounceTask?.cancel()
            offlineDebounceTask = nil
            let wasOffline = isOffline
            if wasOffline { isOffline = false }
            if wasOffline { sendQueued(resetBackoff: true) }
        }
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
        if let consentObserver { NotificationCenter.default.removeObserver(consentObserver) }
        offlineDebounceTask?.cancel()
        streamTask?.cancel()
        flushTask?.cancel()
    }

    // MARK: Permission

    /// Runs `action` now if the student allowed sending pages to the AI; otherwise asks first and
    /// runs it after "Allow". "Not now" drops it, so callers must not clear any input before this.
    func withConsent(_ action: @escaping @MainActor () -> Void) {
        if AIConsent.isGranted { action(); return }
        afterConsent = action
        consentPresented = true
    }

    func allowConsent() {
        AIConsent.grant()
        let action = afterConsent
        afterConsent = nil
        consentPresented = false
        action?()
        sendQueued(resetBackoff: true)
    }

    /// "Not now", or the sheet was swiped away.
    func declineConsent() {
        afterConsent = nil
        consentPresented = false
    }

    /// Withdrawn in Settings, possibly over an open notebook: stop whatever is in flight.
    private func consentWithdrawn() {
        readingTask?.cancel()
        readingPending = false
        queueTask?.cancel()
        queueRetryTask?.cancel()
        queueRetryTask = nil
        cancel()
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
        prepareSelection()
    }

    func didRequestFullPage(pageID: UUID) {
        if isOffline { offlineNudge += 1; warn() }
        let size = provider?.pageSize(of: pageID) ?? CGSize(width: 612, height: 792)
        selection = AISelection(pageID: pageID, region: CGRect(origin: .zero, size: size), isFullPage: true)
        UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.7)
        showChips()
        prepareSelection()
    }

    // MARK: Selection pre-pass ("I read…" + context-ranked actions)

    /// Renders the selection images right away (the answer starts faster) and asks the cheap
    /// reading pre-pass what the selection contains. Never blocks the tray.
    private func prepareSelection() {
        readingTask?.cancel()
        reading = nil
        readingOverride = nil
        prefetched = nil
        let storedTryFirst = UserDefaults.standard.bool(forKey: "aiTryFirst")
        if storedTryFirst != tryFirst { tryFirst = storedTryFirst }
        guard AIConsent.isGranted else {
            // Ask first. "Not now" leaves the circle and the tray, without the "I read" row.
            readingPending = false
            readingRowReserved = false
            withConsent { [weak self] in self?.prepareSelection() }
            return
        }
        readingPending = selection != nil && !isOffline
        readingRowReserved = readingPending
        guard let sel = selection else { return }
        Task { [weak self] in await self?.refreshQuota() }
        readingTask = Task { [weak self, weak provider] in
            let r = await self?.readSelection(sel, provider: provider)
            guard let self, !Task.isCancelled, self.selection == sel else { return }
            self.readingPending = false
            // The tray reserved this row: only the text fades in, nothing moves.
            if let r { withAnimation(Theme.Motion.fade) { self.reading = r } }
        }
    }

    /// Renders the selection images (kept for the first request) and runs the reading pre-pass.
    private func readSelection(_ sel: AISelection, provider: AIPageProvider?) async -> AIReading? {
        let imgs = await AIRequestBuilder.makeImages(provider: provider, pageID: sel.pageID,
                                                     region: sel.region, isFullPage: sel.isFullPage,
                                                     outline: sel.outline)
        guard !Task.isCancelled, let imgs, self.selection == sel else { return nil }
        self.prefetched = (sel, imgs)
        guard !self.isOffline else { return nil }
        let pageText = provider?.pageText(sel.pageID)
        let text = "Read the selection (image 1). Do not solve it." +
            (pageText.map { "\nExtracted page text (may be imperfect):\n" + String($0.prefix(1500)) } ?? "")
        let messages: [[String: Any]] = [["role": "user", "content": [
            AIRequestBuilder.imageBlock(imgs.crop), ["type": "text", "text": text]]]]
        var body = AIRequestBuilder.body(mode: "read", tier: "haiku", pageInfo: self.pageInfoText(sel.pageID),
                                         messages: messages)
        body["followups"] = false
        var raw = ""
        do {
            for try await event in AIClient.shared.ask(body: body) {
                if Task.isCancelled { return nil }
                if case .text(let t) = event { raw += t }
            }
        } catch { return nil }
        guard !Task.isCancelled else { return nil }
        return AIReading.parse(raw)
    }

    /// "Fix": the student's own reading of the selection, sent with the question.
    func setReadingOverride(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        readingOverride = t.isEmpty ? nil : t
    }

    /// Tray actions in a fixed order (never reordered when the reading lands).
    var rankedActions: (main: [AIQuickAction], rest: [AIQuickAction]) {
        AIActionRanking.ordered(isFullPage: selection?.isFullPage ?? false)
    }

    /// The action to emphasize once the reading is known (highlight only; positions don't change).
    var recommendedAction: AIQuickAction? {
        AIActionRanking.recommended(for: reading, isFullPage: selection?.isFullPage ?? false)
    }

    /// Requests left today (nil until known).
    var remainingQuestions: Int? {
        if let q = quota, q.limitTotal > 0 { return max(0, q.limitTotal - q.usedTotal) }
        return remaining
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
        phase = t.messages.last?.role == .assistant ? .done : (t.queued == true ? .failed(.offline) : .idle)
        status.variant = 1
        updateCheckPins()
        status.imagesVersion += 1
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
        guard AIConsent.isGranted else {
            withConsent { [weak self] in self?.run(action, question: question, tier: tier) }
            return
        }
        guard let sel = selection, let provider else { return }
        readingTask?.cancel()
        cancelStream()
        speaker.stop()
        withAnimation(.easeOut(duration: 0.15)) { chipsVisible = false }

        var t = AIThread(pageID: sel.pageID, region: CodableRect(sel.region), isFullPage: sel.isFullPage)
        t.outline = AISelection.flatten(sel.outline)
        let q = question?.trimmingCharacters(in: .whitespacesAndNewlines)
        let userText = (action == .custom && !(q ?? "").isEmpty) ? q! : action.label
        t.messages.append(AIMessage(role: .user, text: userText, mode: action.rawValue))
        checkPins = []
        status.variant = 1
        status.stage = .preparing
        thread = t
        liveText = ""
        model = nil
        downgraded = false
        phase = .thinking
        withAnimation(Theme.Motion.smooth) { answerVisible = true }

        let threadID = t.id
        let pageText = provider.pageText(sel.pageID)
        let pageNumber = provider.pageNumber(of: sel.pageID)
        var firstText = AIRequestBuilder.firstTurnText(action: action, pageNumber: pageNumber,
                                                       isFullPage: sel.isFullPage, pageText: pageText,
                                                       question: action == .custom ? q : (q?.isEmpty == false ? q : nil))
        if let fix = readingOverride {
            firstText += "\nThe student says the selection reads: \(fix) (trust this over your own reading)."
        }
        firstTexts[threadID] = firstText
        pendingMode = action.rawValue
        pendingTier = tier ?? defaultTier
        pendingGuided = tryFirst && [.solve, .method, .custom].contains(action)
        pendingCheck = action == .check
        pendingSecond = false
        pendingResumePrefix = nil
        let ready = prefetched?.selection == sel ? prefetched?.images : nil

        // Keep only the open thread's images in memory.
        images = images.filter { $0.key == threadID }
        streamTask = Task { [weak self, weak provider] in
            // `provider` is only borrowed for the duration of the render call.
            var imgs = ready
            if imgs == nil {
                imgs = await AIRequestBuilder.makeImages(provider: provider, pageID: sel.pageID,
                                                         region: sel.region, isFullPage: sel.isFullPage,
                                                         outline: sel.outline)
            }
            guard !Task.isCancelled, let self else { return }
            guard let imgs else { self.fail(.server); return }
            self.images[threadID] = imgs
            self.storeImages(imgs, for: threadID)
            self.status.imagesVersion += 1
            if self.isOffline {
                self.enqueueOffline()
                return
            }
            await self.stream()
        }
    }

    /// Sends a follow-up question on the open thread.
    func sendFollowup(_ text: String, display: String? = nil) {
        guard AIConsent.isGranted else {
            withConsent { [weak self] in self?.sendFollowup(text, display: display) }
            return
        }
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
        pendingGuided = false
        pendingCheck = false
        pendingSecond = false
        pendingResumePrefix = nil
        status.stage = .sending
        startStream()
    }

    func sendFollowup(_ f: AIFollowup) {
        sendFollowup(f.prompt, display: f.label)
    }

    // MARK: Quote & ask

    func setQuote(_ text: String) {
        let clean = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Always focus the field ("No, fix it" may carry an empty quote): the student replies.
        if clean.count >= 2 { pendingQuote = clean.count > 600 ? String(clean.prefix(600)) + "…" : clean }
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
    func sendDrawing(jpeg: Data, thumbnail: String?, text: String, context: String? = nil) {
        guard AIConsent.isGranted else {
            withConsent { [weak self] in
                self?.sendDrawing(jpeg: jpeg, thumbnail: thumbnail, text: text, context: context)
            }
            return
        }
        guard var t = thread, !isStreaming else { return }
        speaker.stop()
        if case .failed = phase, t.messages.last?.role == .user { t.messages.removeLast() }
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let msg = AIMessage(role: .user, text: typed.isEmpty ? AIL.a("Handwritten reply") : typed, mode: "followup")
        let file = "\(t.id.uuidString)-hand-\(msg.id.uuidString).jpg"
        var map = t.attachments ?? [:]
        map[msg.id.uuidString] = file
        t.attachments = map
        attachmentData[msg.id] = jpeg
        if let thumbnail { attachmentThumbs[msg.id] = thumbnail }
        var prompt = AIL.answerLanguage == "tr" ? "İşte el yazısı cevabım/sorum." : "Here is my handwritten reply/question."
        if let c = context?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty {
            // "Send and check": the drawing answers a specific guided step.
            prompt = "Here is my handwritten work for this step: \"\(c.prefix(300))\". Check whether it is correct; if not, say where it goes wrong, briefly. Then tell me what the next step is, without solving it for me."
        }
        followupPrompts[msg.id] = typed.isEmpty ? prompt : prompt + "\n\n" + typed
        if let folder = aiFolder { Self.writeData(jpeg, to: folder.appendingPathComponent(file), folder: folder) }
        t.messages.append(msg)
        thread = t
        liveText = ""
        phase = .thinking
        pendingMode = "followup"
        pendingTier = defaultTier
        pendingGuided = false
        pendingCheck = false
        pendingSecond = false
        pendingResumePrefix = nil
        status.stage = .sending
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

    /// The other model for a second opinion (Sonnet ↔ Opus).
    var secondOpinionTier: String {
        let last = thread?.messages.last(where: { $0.role == .assistant })?.model
        return last == "opus" ? "sonnet" : "opus"
    }

    /// Whether the latest answer already has a second opinion.
    var hasSecondOpinion: Bool {
        guard let m = thread?.messages.last else { return false }
        return m.role == .assistant && AIAnswerFlags.has(AIAnswerFlags.second, m.mode)
    }

    /// Second opinion ("Stronger solve"): asks the other model the same question and KEEPS the
    /// first answer, so both can be compared side by side.
    func strongerSolve() {
        guard AIConsent.isGranted else { withConsent { [weak self] in self?.strongerSolve() }; return }
        guard let t = thread, !isStreaming, !hasSecondOpinion,
              t.messages.last?.role == .assistant,
              let lastUser = t.messages.last(where: { $0.role == .user }) else { return }
        speaker.stop()
        liveText = ""
        phase = .thinking
        status.stage = .sending
        pendingMode = lastUser.mode == "followup" ? "followup" : (lastUser.mode ?? "solve")
        pendingTier = TestMode.forcedTier ?? secondOpinionTier
        pendingGuided = AIAnswerFlags.has(AIAnswerFlags.guided, t.messages.last?.mode)
        pendingCheck = lastUser.mode == AIQuickAction.check.rawValue
        pendingSecond = true
        pendingResumePrefix = nil
        startStream()
    }

    /// The first and second answers of the latest question, when a second opinion exists.
    var opinionPair: (first: AIMessage, second: AIMessage)? {
        guard let t = thread, t.messages.count >= 2 else { return nil }
        let a = t.messages[t.messages.count - 2], b = t.messages[t.messages.count - 1]
        guard a.role == .assistant, b.role == .assistant, AIAnswerFlags.has(AIAnswerFlags.second, b.mode) else { return nil }
        return (a, b)
    }

    /// Resume a dropped stream: keeps the partial text and asks the model to continue from there.
    /// The worker does not count it against the daily questions.
    var canResume: Bool {
        if case .failed(let f) = phase, f == .server || f == .offline {
            return !liveText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return false
    }

    func resume() {
        guard AIConsent.isGranted else { withConsent { [weak self] in self?.resume() }; return }
        guard canResume, thread != nil else { return }
        pendingResumePrefix = liveText
        phase = .streaming
        status.stage = .sending
        startStream()
    }

    func retry() {
        guard AIConsent.isGranted else { withConsent { [weak self] in self?.retry() }; return }
        guard let t = thread, t.messages.last?.role == .user else { return }
        if images[t.id] == nil && t.cropFile == nil {
            // Images never got made (e.g. a failed render): start the thread over.
            let action = AIQuickAction.from(t.messages.first?.mode) ?? .solve
            run(action, question: action == .custom ? t.messages.first?.text : nil, tier: pendingTier)
            return
        }
        liveText = ""
        phase = .thinking
        status.stage = .sending
        pendingResumePrefix = nil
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
        checkPins = []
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
        // A line-by-line check leads with its verdict ("Almost — one step missing").
        if first.mode == AIQuickAction.check.rawValue,
           let answer = thread?.messages.first(where: { $0.role == .assistant }),
           let check = AICheckResult.parse(answer.text), !check.summary.isEmpty { return check.summary }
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
        declineConsent()
        cancelStream()
        queueTask?.cancel()
        queueTask = nil
        queueRetryTask?.cancel()
        queueRetryTask = nil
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
            if t.messages.count == 1 && pendingResumePrefix == nil { enqueueOffline(); return }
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
        // Second opinion: ask the same question again without the first answer.
        if pendingSecond, sendThread.messages.last?.role == .assistant { sendThread.messages.removeLast() }
        let firstText = firstTexts[t.id] ?? fallbackFirstText(for: t)
        let drawings = await loadAttachments(for: t)
        guard !Task.isCancelled else { return }
        var messages = AIRequestBuilder.messages(for: sendThread, images: imgs, firstText: firstText,
                                                 attachments: drawings)
        let resumePrefix = pendingResumePrefix
        if let prefix = resumePrefix {
            messages.append(["role": "assistant", "content": prefix.trimmingCharacters(in: .whitespacesAndNewlines)])
            messages.append(["role": "user", "content":
                "Your answer was cut off. Continue exactly where you stopped, without repeating anything you already wrote."])
        }
        var body = AIRequestBuilder.body(mode: pendingMode, tier: pendingTier, pageInfo: pageInfo(for: t),
                                         messages: messages)
        if pendingGuided { body["guided"] = true }
        if pendingCheck { body["check"] = true }
        if resumePrefix != nil { body["resume"] = true }
        buffer = resumePrefix.map { $0.hasSuffix(" ") || $0.hasSuffix("\n") ? $0 : $0 + " " } ?? ""
        if resumePrefix == nil { status.stage = .sending }
        var stopReason: String?
        do {
            for try await event in AIClient.shared.ask(body: body) {
                if Task.isCancelled { return }
                switch event {
                case let .meta(m, d, r):
                    if status.stage.rawValue < AIStage.reading.rawValue { status.stage = .reading }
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
                    if status.stage != .writing { status.stage = .writing }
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
            case .server, .consentRequired: fail(.server)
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
            let note = AIL.a("I can't help with this one. Try circling a different part of the page, or ask in another way.")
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
        let flags = AIAnswerFlags.make(guided: pendingGuided, second: pendingSecond)
        t.messages.append(AIMessage(role: .assistant, text: text, mode: flags, model: model))
        pendingResumePrefix = nil
        pendingSecond = false
        status.variant = 1
        thread = t
        updateCheckPins()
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
        pendingResumePrefix = nil
        phase = .failed(f)
        if f == .offline { offlineNudge += 1 }
        warn()
    }

    private func warn() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    private func pageInfo(for t: AIThread) -> String { pageInfoText(t.pageID) }

    private func pageInfoText(_ pageID: UUID) -> String {
        var info = provider?.documentInfo ?? ""
        if let n = provider?.pageNumber(of: pageID) {
            info += info.isEmpty ? "Page \(n)" : " — page \(n)"
        }
        return info
    }

    // MARK: Answer surface helpers

    /// The answer in flight is a guided ("Try first") answer.
    var isGuidedInFlight: Bool { pendingGuided }

    private var cropWebCache: [UUID: (String, CGFloat)] = [:]
    private var cropWebLoading: Set<UUID> = []

    /// A ~900 px data URL of the selection crop for the renderer (check-line ink snippets).
    func cropForWeb(_ t: AIThread) -> (url: String, aspect: CGFloat)? {
        if let c = cropWebCache[t.id] { return (c.0, c.1) }
        guard !cropWebLoading.contains(t.id) else { return nil }
        let data = images[t.id]?.crop
        let url = t.cropFile.flatMap { name in aiFolder?.appendingPathComponent(name) }
        guard data != nil || url != nil else { return nil }
        cropWebLoading.insert(t.id)
        let id = t.id
        Task { [weak self] in
            let out = await Task.detached(priority: .utility) { () -> (String, CGFloat)? in
                guard let bytes = data ?? url.flatMap({ try? Data(contentsOf: $0) }),
                      let img = UIImage(data: bytes), img.size.width > 0 else { return nil }
                let k = min(1, 900 / max(img.size.width, img.size.height))
                let size = CGSize(width: max(1, img.size.width * k), height: max(1, img.size.height * k))
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                format.opaque = true
                let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    img.draw(in: CGRect(origin: .zero, size: size))
                }
                guard let jpeg = small.jpegData(compressionQuality: 0.7) else { return nil }
                return ("data:image/jpeg;base64," + jpeg.base64EncodedString(), img.size.height / img.size.width)
            }.value
            guard let self else { return }
            self.cropWebLoading.remove(id)
            if let out { self.cropWebCache = [id: out]; self.status.imagesVersion += 1 }
        }
        return nil
    }

    /// "Note on page" from the action row: the final answer if marked, else the opening of the answer.
    func addAnswerNote() {
        guard let t = thread, let a = t.messages.last(where: { $0.role == .assistant }) else { return }
        let text = a.text
        let finalRE = "(?im)^\\s*\\*\\*(final answer|the answer|answer|result|son cevap|nihai cevap|cevap|sonuç|yanıt)\\s*:?\\*\\*\\s*:?(.*)$"
        if let r = text.range(of: finalRE, options: .regularExpression) {
            addNote(title: AIL.a("Final answer"), markdown: String(text[r]))
        } else {
            let body = AIAnswerText.plain(text)
            addNote(title: title, markdown: String(body.prefix(400)))
        }
    }

    /// Compares the final answers of a second opinion: true same, false different, nil unknown.
    func opinionsAgree() -> Bool? {
        guard let pair = opinionPair else { return nil }
        func final(_ s: String) -> String? {
            let re = "(?im)^\\s*\\*\\*(final answer|the answer|answer|result|son cevap|nihai cevap|cevap|sonuç|yanıt)\\s*:?\\*\\*\\s*:?(.*)$"
            guard let r = s.range(of: re, options: .regularExpression) else { return nil }
            var line = String(s[r])
            if let colon = line.range(of: "**", options: .backwards) { line = String(line[colon.upperBound...]) }
            let norm = line.lowercased().replacingOccurrences(of: "[^a-z0-9=<>.,()+\\-−]", with: "", options: .regularExpression)
            return norm.isEmpty ? nil : norm
        }
        guard let a = final(pair.first.text), let b = final(pair.second.text) else { return nil }
        return a == b
    }

    // MARK: Line-by-line check pins

    /// Maps the open answer's ```check lines (boxes in crop fractions) to page coordinates.
    private func updateCheckPins() {
        guard let t = thread,
              let answer = t.messages.last(where: { $0.role == .assistant }),
              let result = AICheckResult.parse(answer.text),
              let size = provider?.pageSize(of: t.pageID) else {
            if !checkPins.isEmpty { checkPins = [] }
            return
        }
        let crop = t.isFullPage ? CGRect(origin: .zero, size: size)
                                : AIRequestBuilder.cropRect(region: t.region.cgRect, pageSize: size)
        let pins = result.lines.compactMap { l -> AICheckPin? in
            guard let b = l.box else { return nil }
            let r = CGRect(x: crop.minX + b.minX * crop.width, y: crop.minY + b.minY * crop.height,
                           width: b.width * crop.width, height: b.height * crop.height)
            return AICheckPin(index: l.index, status: l.status, pageID: t.pageID, rect: r)
        }
        if pins != checkPins { checkPins = pins }
    }

    /// Pin tapped on the page: scroll the answer to that line.
    func focusCheckLine(_ n: Int) {
        runJS("fpFocusCheckLine(\(n))")
    }

    private func runJS(_ js: String) {
        jsCounter += 1
        status.jsCommand = AIJSCommand(id: jsCounter, js: js)
    }

    // MARK: Messages from the answer page

    /// "I'll write it" on a guided step: open the reply canvas with that step as context.
    func requestDrawing(context: String?) {
        jsCounter += 1
        status.drawRequest = AIDrawRequest(id: jsCounter, context: context)
    }

    /// Variant shown for a second opinion (0 first, 1 second).
    func showVariant(_ v: Int) {
        if status.variant != v { status.variant = v }
    }

    // MARK: Notes on the page

    /// All notes on a page (from every thread of this notebook).
    func notes(on pageID: UUID) -> [(threadID: UUID, note: AIPageNote)] {
        threads.flatMap { t in (t.notes ?? []).filter { $0.pageID == pageID }.map { (t.id, $0) } }
    }

    var allNotes: [(threadID: UUID, note: AIPageNote)] {
        threads.flatMap { t in (t.notes ?? []).map { (t.id, $0) } }
    }

    /// Drops a step / the final answer onto the page, just below the selection.
    func addNote(title: String, markdown: String) {
        guard var t = thread, threads.contains(where: { $0.id == t.id }) else { return }
        let r = t.region.cgRect
        let existing = (t.notes ?? []).count
        let size = provider?.pageSize(of: t.pageID) ?? CGSize(width: 612, height: 792)
        let x = min(max(16, r.minX), max(16, size.width - 300))
        let y = min(t.isFullPage ? 60 + Double(existing) * 70 : r.maxY + 12 + Double(existing) * 64,
                    Double(size.height) - 60)
        let note = AIPageNote(pageID: t.pageID, x: Double(x), y: y,
                              title: String(title.prefix(80)), markdown: String(markdown.prefix(1200)))
        t.notes = (t.notes ?? []) + [note]
        UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.6)
        upsert(t)
    }

    func updateNote(_ id: UUID, in threadID: UUID, _ change: (inout AIPageNote) -> Void) {
        guard let i = threads.firstIndex(where: { $0.id == threadID }),
              let j = threads[i].notes?.firstIndex(where: { $0.id == id }) else { return }
        var t = threads[i]
        change(&t.notes![j])
        upsert(t)
    }

    func deleteNote(_ id: UUID, in threadID: UUID) {
        guard let i = threads.firstIndex(where: { $0.id == threadID }) else { return }
        var t = threads[i]
        t.notes?.removeAll { $0.id == id }
        if t.notes?.isEmpty == true { t.notes = nil }
        upsert(t)
    }

    // MARK: Offline queue

    /// Saves the question (with its images) and shows it as queued; it is sent when online.
    private func enqueueOffline() {
        guard var t = thread else { return }
        t.queued = true
        upsert(t)
        queuedCount = threads.filter { $0.queued == true }.count
        offlineNudge += 1
        phase = .failed(.offline)
    }

    private var queueRetryTask: Task<Void, Never>?
    private var queueBackoff = 0
    private static let queueRetryDelays: [UInt64] = [30, 120, 600]

    /// Sends queued questions one at a time when the connection returns. A failure stops the
    /// loop and retries later with backoff (30 s → 2 min → 10 min), or on the next path change.
    func sendQueued(resetBackoff: Bool = false) {
        if resetBackoff {
            queueBackoff = 0
            queueRetryTask?.cancel()
            queueRetryTask = nil
        }
        guard queueTask == nil, !isOffline, AIConsent.isGranted else { return }
        queueTask = Task { [weak self] in
            var failed = false
            while let self, !self.isOffline, !Task.isCancelled,
                  let next = self.threads.first(where: { $0.queued == true }) {
                if await self.answerQueued(next) {
                    self.queueBackoff = 0
                } else {
                    failed = true
                    break
                }
            }
            guard let self else { return }
            self.queueTask = nil
            if failed && !Task.isCancelled { self.scheduleQueueRetry() }
        }
    }

    private func scheduleQueueRetry() {
        queueRetryTask?.cancel()
        let delay = Self.queueRetryDelays[min(queueBackoff, Self.queueRetryDelays.count - 1)]
        queueBackoff = min(queueBackoff + 1, Self.queueRetryDelays.count - 1)
        queueRetryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.queueRetryTask = nil
            self.sendQueued()
        }
    }

    /// Applies a change to the CURRENT stored copy of a thread (never a stale snapshot).
    /// Returns false when the thread was deleted meanwhile.
    @discardableResult
    private func mergeThread(_ id: UUID, _ change: (inout AIThread) -> Void) -> Bool {
        guard var cur = threads.first(where: { $0.id == id }) else { return false }
        change(&cur)
        upsert(cur)
        queuedCount = threads.filter { $0.queued == true }.count
        return true
    }

    /// Answers one queued question. Returns false to stop the loop (network still failing).
    private func answerQueued(_ queued: AIThread) async -> Bool {
        let id = queued.id
        // The open answer shows it streaming like any other answer.
        if thread?.id == id {
            guard mergeThread(id, { $0.queued = nil }) else { return true }
            liveText = ""
            phase = .thinking
            pendingMode = queued.messages.first?.mode ?? "custom"
            pendingTier = defaultTier
            pendingResumePrefix = nil
            pendingSecond = false
            pendingCheck = queued.messages.first?.mode == AIQuickAction.check.rawValue
            pendingGuided = false
            status.stage = .sending
            startStream()
            await streamTask?.value
            if case .failed(let f) = phase, f == .offline || f == .server {
                // Still unreachable: back in the queue, retried later.
                if thread?.messages.last?.role == .user { mergeThread(id) { $0.queued = true } }
                return false
            }
            return true
        }
        guard let imgs = await loadImages(for: queued) else {
            // Images are gone: it can never be sent; take it out of the queue.
            mergeThread(id) { $0.queued = nil }
            return true
        }
        let first = firstTexts[id] ?? fallbackFirstText(for: queued)
        let messages = AIRequestBuilder.messages(for: queued, images: imgs, firstText: first)
        var body = AIRequestBuilder.body(mode: queued.messages.first?.mode ?? "custom", tier: defaultTier,
                                         pageInfo: pageInfo(for: queued), messages: messages)
        if queued.messages.first?.mode == AIQuickAction.check.rawValue { body["check"] = true }
        var text = ""
        var answeredBy: String?
        do {
            for try await event in AIClient.shared.ask(body: body) {
                switch event {
                case .meta(let m, _, _): answeredBy = m
                case .text(let s): text += s
                case .stop: break
                }
            }
        } catch {
            // Offline, worker down, captive portal, quota: stays queued; retried with backoff.
            return false
        }
        // Cancelled (permission withdrawn): the stream just ends, so keep the question queued.
        guard !Task.isCancelled else { return false }
        let (clean, suggestions) = AIAnswerText.extractFollowups(text)
        // Merge into the current copy: keeps notes/edits made meanwhile; dropped if deleted.
        let kept = mergeThread(id) { cur in
            cur.queued = nil
            guard !clean.isEmpty, cur.messages.last?.role == .user else { return }
            cur.messages.append(AIMessage(role: .assistant, text: clean, mode: nil, model: answeredBy))
            cur.followups = suggestions.isEmpty ? nil : suggestions
        }
        if kept { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        return true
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
            self.queuedCount = self.threads.filter { $0.queued == true }.count
            if self.queuedCount > 0 { self.sendQueued() }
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
