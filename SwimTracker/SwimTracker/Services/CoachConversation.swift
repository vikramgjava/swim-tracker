import Foundation
import SwiftData
import SwiftUI
import UIKit
import UserNotifications
import OSLog

/// What a timeline entry is.
enum CoachEntryKind: String {
    case question, answer
}

/// Life cycle of a question.
enum CoachQuestionStatus: String {
    /// Saved, waiting to be sent (also after the app was suspended or offline; sent again automatically).
    case pending
    case sending
    /// Handed to iOS's background session while the app is suspended; the answer arrives on a later wake.
    case background
    case answered
    /// Gave up with an error the athlete can see; Retry sends it again.
    case failed
}

/// Pure decisions of the conversation state machine (unit-tested).
enum CoachQueue {
    /// A question is a duplicate if the same text is already waiting or being sent, or was asked in the last 30 s.
    static func isDuplicate(_ text: String, existing: [(text: String, status: CoachQuestionStatus?, at: Date)], now: Date = .now) -> Bool {
        let t = normalized(text)
        return existing.contains { e in
            normalized(e.text) == t && (e.status == .pending || e.status == .sending || now.timeIntervalSince(e.at) < 30)
        }
    }

    static func normalized(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Errors worth retrying by themselves later (no network, timeout, the app was suspended) versus ones the athlete must fix.
    static func isTransient(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let u = error as? URLError {
            return [.cancelled, .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost,
                    .cannotFindHost, .dataNotAllowed, .backgroundSessionWasDisconnected].contains(u.code)
        }
        if case AnthropicError.apiError(let m) = error {
            return m.contains("offline") || m.contains("took too long") || m.contains("Couldn't reach")
        }
        return false
    }

    /// After a transient failure: try again automatically up to 3 times (on the next open), then show the error.
    static func statusAfterFailure(transient: Bool, attempts: Int) -> CoachQuestionStatus {
        transient && attempts < 3 ? .pending : .failed
    }

    /// What to do when an answer arrives for a question: only the first answer counts.
    static func shouldAccept(answerFor status: CoachQuestionStatus?) -> Bool {
        status == .sending || status == .pending || status == .background
    }

    /// A background response only counts while the background session still owns the question.
    static func shouldAcceptBackground(for status: CoachQuestionStatus?) -> Bool {
        status == .background
    }
}

/// Owns the coach conversation for the whole app: questions keep going when the Coach screen closes, are retried
/// after the app was suspended or offline, and the answer waits in the timeline (with a badge or notification).
@MainActor
@Observable
final class CoachConversation {
    static let shared = CoachConversation()

    let api = AnthropicService()
    /// Where requests go when the app is suspended (replaced by a fake in tests).
    var transport: CoachBackgroundSending = CoachBackgroundTransport.shared
    private var container: ModelContainer?
    /// Questions whose foreground request was handed to the background session (its result is ignored).
    private var handedOff: Set<UUID> = []
    /// The run the foreground request started from (used if it is handed off before its first response).
    private var activeRun: AnthropicService.Run?
    private var task: Task<Void, Never>?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private let log = Logger(subsystem: "com.vikramgjava.swimtracker", category: "CoachConversation")

    /// The question being answered right now.
    private(set) var activeQuestionId: UUID?
    /// True while the Coach tab is on screen (answers count as read).
    var isVisible = false {
        didSet { if isVisible { markAllRead() } }
    }
    private(set) var unreadCount = 0
    /// Questions currently owned by the background session.
    private(set) var backgroundCount = 0
    var isBusy: Bool { activeQuestionId != nil || backgroundCount > 0 }
    var isContinuingInBackground: Bool { activeQuestionId == nil && backgroundCount > 0 }
    var streamingPreview: String { api.streamingPreview }

    static let notifyKey = "coachReplyNotifications"
    static let migratedKey = "coachTimeline.v2.migrated"

    func configure(_ container: ModelContainer) {
        guard self.container == nil else { return }
        self.container = container
        let ctx = container.mainContext
        Self.archiveLegacy(in: ctx)
        // A question left "sending" by a terminated app goes back to the queue.
        for q in questions(in: ctx) where q.status == .sending { q.status = .pending }
        try? ctx.save()
        refreshUnread()
        refreshBackgroundCount()
        if UIApplication.shared.applicationState != .background { resumePending() }
    }

    // MARK: Legacy

    /// Messages from before the timeline (no kind) are kept but archived: shown collapsed, never sent to the model.
    static func archiveLegacy(in ctx: ModelContext, defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: migratedKey) else { return }
        let all = (try? ctx.fetch(FetchDescriptor<ChatMessage>())) ?? []
        for m in all where m.kindRaw == nil { m.isArchived = true }
        try? ctx.save()
        defaults.set(true, forKey: migratedKey)
    }

    // MARK: Asking

    /// Saves the question and starts it. Returns false (and does nothing) for an empty or duplicate question,
    /// or while another question is being answered.
    @discardableResult
    func ask(_ text: String) -> Bool {
        guard let ctx = container?.mainContext else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isBusy else { return false }
        let existing = questions(in: ctx).map { (text: $0.content, status: $0.status, at: $0.timestamp) }
        guard !CoachQueue.isDuplicate(trimmed, existing: existing) else { return false }
        let q = ChatMessage(content: trimmed, isUser: true)
        q.kind = .question
        q.status = .pending
        q.attempts = 0
        ctx.insert(q)
        try? ctx.save()
        Haptics.impact()
        requestNotificationPermissionIfNeeded()
        resumePending()
        return true
    }

    func retry(_ question: ChatMessage) {
        question.status = .pending
        question.errorText = nil
        question.attempts = 0
        try? container?.mainContext.save()
        resumePending()
    }

    /// Sends the oldest waiting question, if nothing is in flight. Called on launch, on foreground and after asking.
    /// Also takes back background questions iOS lost (no request left in the background session).
    func resumePending() {
        guard task == nil, let ctx = container?.mainContext else { return }
        let stale = questions(in: ctx).filter { $0.status == .background && Date.now.timeIntervalSince($0.timestamp) > 120 }
        if !stale.isEmpty {
            Task {
                let alive = await transport.inFlightQuestionIds()
                for q in stale where !alive.contains(q.id) && q.status == .background {
                    q.status = .pending
                    q.runJSON = nil
                }
                try? ctx.save()
                refreshBackgroundCount()
                if task == nil, backgroundCount == 0 { resumePending() }
            }
        }
        guard backgroundCount == 0 else { return }
        guard let next = questions(in: ctx).filter({ $0.status == .pending }).sorted(by: { $0.timestamp < $1.timestamp }).first else { return }
        guard !APIKeyStore.apiKey.isEmpty else {
            next.status = .failed
            next.errorText = "Add your Claude API key in Settings → Coach, then tap Retry."
            try? ctx.save()
            return
        }
        start(next, ctx: ctx)
    }

    private func start(_ q: ChatMessage, ctx: ModelContext) {
        q.status = .sending
        q.attempts = (q.attempts ?? 0) + 1
        try? ctx.save()
        activeQuestionId = q.id
        let qid = q.id
        beginBackgroundWindow()
        let history = self.history(before: q, in: ctx)
        let built = CoachContextFactory.make(ctx)
        let run = api.startRun(userContent: q.content, conversationHistory: history, swimContext: built.swimContext, coachContext: built.coach)
        activeRun = run
        task = Task { [weak self] in
            guard let self else { return }
            var outcome: Result<String, Error>
            do {
                outcome = .success(try await self.api.continueRun(run, modelContext: ctx))
            } catch {
                outcome = .failure(error)
            }
            // Handed to the background session meanwhile: that request owns the question now.
            if self.handedOff.contains(qid) { return }
            switch outcome {
            case .success(let text): self.finish(questionId: qid, answer: text, proposal: self.api.lastProposal, ctx: ctx)
            case .failure(let error): self.fail(questionId: qid, error: error, ctx: ctx)
            }
            self.task = nil
            self.activeQuestionId = nil
            self.endBackgroundWindow()
            // After a failure, wait for the next open, foreground or Retry instead of hammering a dead connection.
            if case .success = outcome { self.resumePending() }
        }
    }

    private func finish(questionId: UUID, answer: String, proposal: CoachProposal?, ctx: ModelContext) {
        guard let q = question(questionId, in: ctx), CoachQueue.shouldAccept(answerFor: q.status) else { return }
        let a = ChatMessage(content: answer, isUser: false)
        a.kind = .answer
        a.questionId = questionId
        a.isRead = isVisible && UIApplication.shared.applicationState == .active
        a.proposalJSON = proposal?.encoded
        api.declineWorkouts()
        ctx.insert(a)
        q.status = .answered
        q.errorText = nil
        q.runJSON = nil
        try? ctx.save()
        refreshUnread()
        refreshBackgroundCount()
        Haptics.success()
        if UIApplication.shared.applicationState != .active { notify(answer: a) }
    }

    // MARK: Suspended app

    /// Moves the question being answered to the background session: called when iOS is about to end the app's
    /// background time. The foreground request is cancelled and its result ignored; the round it was on is sent again.
    func handOffToBackground() {
        guard let qid = activeQuestionId, let ctx = container?.mainContext, let q = question(qid, in: ctx),
              let run = api.currentRun ?? activeRun, let json = try? JSONEncoder().encode(run) else { return }
        do {
            try transport.send(body: api.requestBody(for: run), apiKey: APIKeyStore.apiKey, questionId: qid)
        } catch {
            log.error("Background hand-off failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        handedOff.insert(qid)
        q.status = .background
        q.runJSON = String(data: json, encoding: .utf8)
        q.errorText = nil
        try? ctx.save()
        task?.cancel()
        task = nil
        activeQuestionId = nil
        refreshBackgroundCount()
    }

    /// A background request finished (possibly after iOS relaunched the app). Continues the tool chain or saves the answer.
    func handleBackgroundResponse(questionId: UUID, status: Int, data: Data?, error: Error?) {
        guard let ctx = container?.mainContext, let q = question(questionId, in: ctx),
              CoachQueue.shouldAcceptBackground(for: q.status),
              let runData = q.runJSON?.data(using: .utf8), var run = try? JSONDecoder().decode(AnthropicService.Run.self, from: runData) else { return }
        let window = UIApplication.shared.beginBackgroundTask(withName: "Coach answer (background)")
        defer { if window != .invalid { UIApplication.shared.endBackgroundTask(window) } }
        func giveUp(_ message: String, retryable: Bool) {
            q.status = retryable ? .pending : .failed
            q.runJSON = nil
            q.errorText = message
            try? ctx.save()
            refreshBackgroundCount()
        }
        if let error {
            giveUp(CoachQueue.isTransient(error) ? "Waiting to send. It goes out automatically when you open the app." : error.localizedDescription,
                   retryable: CoachQueue.isTransient(error))
            return
        }
        guard status == 200, let data, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            let detail = data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
                .flatMap { $0["error"] as? [String: Any] }?["message"] as? String
            giveUp(AnthropicService.friendlyMessage(status: status, detail: detail), retryable: status >= 500 || status == 429)
            return
        }
        do {
            if try api.step(&run, response: json, modelContext: ctx) {
                finish(questionId: questionId, answer: try api.result(of: run), proposal: run.proposal, ctx: ctx)
            } else {
                // A tool call needs a follow-up request: queue it on the same background session.
                try transport.send(body: api.requestBody(for: run), apiKey: APIKeyStore.apiKey, questionId: questionId)
                q.runJSON = (try? JSONEncoder().encode(run)).flatMap { String(data: $0, encoding: .utf8) }
                try? ctx.save()
            }
        } catch {
            giveUp(error.localizedDescription, retryable: false)
        }
    }

    func refreshBackgroundCount() {
        guard let ctx = container?.mainContext else { return }
        backgroundCount = questions(in: ctx).filter { $0.status == .background }.count
    }

    private func fail(questionId: UUID, error: Error, ctx: ModelContext) {
        guard let q = question(questionId, in: ctx) else { return }
        let transient = CoachQueue.isTransient(error)
        q.status = CoachQueue.statusAfterFailure(transient: transient, attempts: q.attempts ?? 1)
        q.errorText = q.status == .pending ? "Waiting to send. It goes out automatically when you're back online or open the app."
                                           : error.localizedDescription
        try? ctx.save()
        log.error("Question failed (\(transient ? "transient" : "final")): \(error.localizedDescription, privacy: .public)")
    }

    // MARK: Background

    /// iOS gives an app a short window (about 30 seconds) to finish work after it leaves the screen. If the answer
    /// isn't in by then, the request moves to the background session (see handOffToBackground).
    private func beginBackgroundWindow() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Coach answer") { [weak self] in
            // Called on the main thread shortly before iOS suspends the app: continue in the background session.
            MainActor.assumeIsolated {
                self?.handOffToBackground()
                self?.task?.cancel()
                self?.endBackgroundWindow()
            }
        }
    }

    private func endBackgroundWindow() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: Notifications and badge

    private func requestNotificationPermissionIfNeeded() {
        guard UserDefaults.standard.object(forKey: Self.notifyKey) as? Bool ?? true else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            if await center.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            }
        }
    }

    private func notify(answer: ChatMessage) {
        guard UserDefaults.standard.object(forKey: Self.notifyKey) as? Bool ?? true else { return }
        let content = UNMutableNotificationContent()
        content.title = "Your coach replied"
        content.body = CoachReply.decode(answer.content)?.headline ?? String(MarkdownBlocks.plain(answer.content).prefix(140))
        content.sound = .default
        content.userInfo = ["tab": AppTab.coach.rawValue, "message": answer.id.uuidString]
        let request = UNNotificationRequest(identifier: "coach-\(answer.id.uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    func markAllRead() {
        guard let ctx = container?.mainContext else { return }
        var changed = false
        for m in (try? ctx.fetch(FetchDescriptor<ChatMessage>())) ?? [] where m.kind == .answer && m.isRead == false {
            m.isRead = true
            changed = true
        }
        if changed { try? ctx.save() }
        refreshUnread()
    }

    func refreshUnread() {
        guard let ctx = container?.mainContext else { return }
        unreadCount = ((try? ctx.fetch(FetchDescriptor<ChatMessage>())) ?? []).filter { $0.kind == .answer && $0.isRead == false }.count
    }

    // MARK: Plan proposals

    /// Applies the proposal stored on an answer: replaces future undone workouts, remembering them for Undo.
    func apply(proposalOn answer: ChatMessage) {
        guard let ctx = container?.mainContext, var proposal = CoachProposal.decode(answer.proposalJSON), proposal.appliedAt == nil else { return }
        let all = (try? ctx.fetch(FetchDescriptor<Workout>())) ?? []
        let replaced = proposal.replacedOnApply(all)
        proposal.replaced = replaced.map(CoachProposal.Draft.init)
        replaced.forEach(ctx.delete)
        var inserted: [UUID] = []
        for d in proposal.drafts {
            let w = d.makeWorkout()
            w.source = WorkoutSource.coach.rawValue
            ctx.insert(w)
            inserted.append(w.id)
        }
        proposal.insertedIds = inserted
        proposal.appliedAt = .now
        answer.proposalJSON = proposal.encoded
        try? ctx.save()
        Haptics.success()
    }

    func undo(proposalOn answer: ChatMessage) {
        guard let ctx = container?.mainContext, var proposal = CoachProposal.decode(answer.proposalJSON), proposal.appliedAt != nil else { return }
        let all = (try? ctx.fetch(FetchDescriptor<Workout>())) ?? []
        for w in all where proposal.insertedIds.contains(w.id) && !w.isCompleted { ctx.delete(w) }
        for d in proposal.replaced { ctx.insert(d.makeWorkout()) }
        proposal.appliedAt = nil
        proposal.insertedIds = []
        proposal.replaced = []
        answer.proposalJSON = proposal.encoded
        try? ctx.save()
        Haptics.impact()
    }

    // MARK: Helpers

    private func questions(in ctx: ModelContext) -> [ChatMessage] {
        ((try? ctx.fetch(FetchDescriptor<ChatMessage>())) ?? []).filter { $0.kind == .question }
    }

    private func question(_ id: UUID, in ctx: ModelContext) -> ChatMessage? {
        questions(in: ctx).first { $0.id == id }
    }

    /// The timeline's questions and answers before this question (archived ones never go to the model).
    private func history(before q: ChatMessage, in ctx: ModelContext) -> [ChatMessage] {
        let all = (try? ctx.fetch(FetchDescriptor<ChatMessage>(sortBy: [SortDescriptor(\.timestamp)]))) ?? []
        return all.filter { m in
            m.isArchived != true && m.timestamp < q.timestamp
                && (m.kind == .answer || (m.kind == .question && m.status == .answered))
        }
    }
}

/// A workout proposal stored with the answer that made it, with what it replaced (for Undo).
struct CoachProposal: Codable {
    struct Draft: Codable {
        var date: Date
        var title: String
        var focus: String
        var effort: String
        var sets: [WorkoutSet]
        var notes: String?
        var source: String?
        var total: Int { sets.reduce(0) { $0 + $1.reps * $1.distance } }

        init(_ w: Workout) {
            date = w.scheduledDate; title = w.title; focus = w.focus; effort = w.effortLevel
            sets = w.sets; notes = w.notes; source = w.source
        }

        func makeWorkout() -> Workout {
            let w = Workout(scheduledDate: date, title: title, totalDistance: total, focus: focus, effortLevel: effort, sets: sets, notes: notes)
            w.source = source
            return w
        }
    }
    var drafts: [Draft]
    var replaced: [Draft] = []
    var insertedIds: [UUID] = []
    var appliedAt: Date?
    /// Extra swims: applying keeps the open ones. Nil on proposals saved before this existed.
    var addsOnly: Bool?

    init(workouts: [Workout], addsOnly: Bool = false) {
        drafts = workouts.map(Draft.init)
        self.addsOnly = addsOnly
    }

    /// The open swims that applying this takes the place of.
    func replacedOnApply(_ all: [Workout]) -> [Workout] {
        addsOnly == true ? [] : all.filter { WeekPlanner.isReplacedByNewPlan($0) }
    }

    var encoded: String? { (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } }
    static func decode(_ s: String?) -> CoachProposal? { s.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(Self.self, from: $0) } }
}

extension ChatMessage {
    var kind: CoachEntryKind? {
        get { kindRaw.flatMap(CoachEntryKind.init(rawValue:)) }
        set { kindRaw = newValue?.rawValue }
    }
    var status: CoachQuestionStatus? {
        get { statusRaw.flatMap(CoachQuestionStatus.init(rawValue:)) }
        set { statusRaw = newValue?.rawValue }
    }
}
