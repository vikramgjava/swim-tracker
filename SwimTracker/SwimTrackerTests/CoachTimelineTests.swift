import XCTest
import SwiftData
@testable import SwimTracker

final class CoachQueueTests: XCTestCase {
    func testDuplicates() {
        let now = Date()
        let old = now.addingTimeInterval(-600)
        XCTAssertTrue(CoachQueue.isDuplicate("Make the weekdays easier", existing: [("make the weekdays easier ", .sending, old)], now: now))
        XCTAssertTrue(CoachQueue.isDuplicate("Hi", existing: [("Hi", .pending, old)], now: now))
        XCTAssertTrue(CoachQueue.isDuplicate("Hi", existing: [("Hi", .answered, now.addingTimeInterval(-5))], now: now), "a double tap")
        XCTAssertFalse(CoachQueue.isDuplicate("Hi", existing: [("Hi", .answered, old)], now: now), "asking again later is fine")
        XCTAssertFalse(CoachQueue.isDuplicate("Hi", existing: [("Hello", .sending, now)], now: now))
    }

    func testTransientErrorsRetryThenFail() {
        XCTAssertTrue(CoachQueue.isTransient(URLError(.notConnectedToInternet)))
        XCTAssertTrue(CoachQueue.isTransient(URLError(.cancelled)), "iOS ended the background window")
        XCTAssertTrue(CoachQueue.isTransient(CancellationError()))
        XCTAssertFalse(CoachQueue.isTransient(AnthropicError.apiError("Your API key was rejected.")))
        XCTAssertEqual(CoachQueue.statusAfterFailure(transient: true, attempts: 1), .pending)
        XCTAssertEqual(CoachQueue.statusAfterFailure(transient: true, attempts: 3), .failed)
        XCTAssertEqual(CoachQueue.statusAfterFailure(transient: false, attempts: 1), .failed)
    }

    func testOnlyFirstAnswerCounts() {
        XCTAssertTrue(CoachQueue.shouldAccept(answerFor: .sending))
        XCTAssertTrue(CoachQueue.shouldAccept(answerFor: .pending))
        XCTAssertFalse(CoachQueue.shouldAccept(answerFor: .answered), "a duplicate completion is ignored")
        XCTAssertFalse(CoachQueue.shouldAccept(answerFor: nil))
    }
}

final class MarkdownBlocksTests: XCTestCase {
    func testOldCoachMessageRendersAsBlocks() {
        let text = """
        ---
        ## 🗺 New Endurance Roadmap
        Monday is now **1,200 yd**:
        - Warm-up 200 yd
        - 6 × 100 yd
        1. First
        2. Second

        Last paragraph
        continues here.
        """
        let blocks = MarkdownBlocks.parse(text)
        XCTAssertEqual(blocks.first, .rule)
        XCTAssertEqual(blocks[1], .heading("New Endurance Roadmap", level: 2), "emoji stripped from headings")
        XCTAssertEqual(blocks[2], .paragraph("Monday is now **1,200 yd**:"))
        XCTAssertEqual(blocks[3], .bullet("Warm-up 200 yd"))
        XCTAssertEqual(blocks[5], .numbered(1, "First"))
        XCTAssertEqual(blocks.last, .paragraph("Last paragraph continues here."))
        let plain = MarkdownBlocks.plain(text)
        XCTAssertFalse(plain.contains("##"))
        XCTAssertFalse(plain.contains("**"))
        XCTAssertTrue(plain.contains("1,200 yd"))
    }

    func testOptionsBlockRemoved() {
        XCTAssertEqual(ChatContent.stripChoices("Pick one\nOPTIONS_START\nOption 1: A\nOPTIONS_END"), "Pick one")
    }
}

@MainActor
final class CoachConversationTests: XCTestCase {
    private var container: ModelContainer!
    private var keychainBackup: KeychainStore!

    override func setUp() async throws {
        container = try ModelContainer(for: SwimSession.self, Workout.self, SeasonPhase.self, CoachNote.self, ChatMessage.self, EnduranceTarget.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        MockAPI.responses = []; MockAPI.requests = []; MockAPI.failWith = nil
        keychainBackup = APIKeyStore.keychain
        APIKeyStore.keychain = KeychainStore(service: "test.conv.\(UUID().uuidString)")
        APIKeyStore.apiKey = "sk-ant-test"
    }

    override func tearDown() async throws {
        APIKeyStore.apiKey = ""
        APIKeyStore.keychain = keychainBackup
    }

    private func makeConversation() -> CoachConversation {
        let c = CoachConversation()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAPI.self]
        c.api.urlSession = URLSession(configuration: config)
        c.api.useStreaming = false
        c.configure(container)
        return c
    }

    private func messages() -> [ChatMessage] {
        (try? container.mainContext.fetch(FetchDescriptor<ChatMessage>(sortBy: [SortDescriptor(\.timestamp)]))) ?? []
    }

    private func waitUntilIdle(_ c: CoachConversation) async {
        for _ in 0..<100 where c.isBusy { try? await Task.sleep(for: .milliseconds(50)) }
    }

    func testLegacyMessagesAreArchivedOnceAndNeverSent() async throws {
        let defaults = UserDefaults(suiteName: "legacy-\(UUID())")!
        let ctx = container.mainContext
        ctx.insert(ChatMessage(content: "## Old answer\n- one", isUser: false))
        CoachConversation.archiveLegacy(in: ctx, defaults: defaults)
        XCTAssertEqual(messages().first?.isArchived, true)

        MockAPI.responses = [(200, ["stop_reason": "tool_use", "content": [["type": "tool_use", "id": "t1", "name": "reply", "input": ["headline": "Fine"]]]])]
        let c = makeConversation()
        XCTAssertTrue(c.ask("Is 350 yd too light?"))
        await waitUntilIdle(c)
        let sent = MockAPI.requests.first?["messages"] as? [[String: Any]] ?? []
        XCTAssertEqual(sent.count, 1, "only the new question; the archived answer is not context")
        XCTAssertFalse((sent.first?["content"] as? String ?? "").contains("Old answer"))
    }

    /// The question is answered by the app-level service: no view is involved, so closing the Coach screen loses nothing.
    func testAnswerArrivesWithoutAnyViewAndIsUnread() async throws {
        MockAPI.responses = [(200, ["stop_reason": "tool_use", "content": [["type": "tool_use", "id": "t1", "name": "reply",
            "input": ["headline": "Yes, a bit light", "stats": [["label": "Best ever", "value": "2,000 yd"]], "chart": "longest",
                      "follow_ups": ["Make it longer"]]]]])]
        let c = makeConversation()
        c.isVisible = false
        XCTAssertTrue(c.ask("Is this week's long swim too light?"))
        XCTAssertFalse(c.ask("Is this week's long swim too light?"), "double send is ignored")
        await waitUntilIdle(c)
        let all = messages()
        XCTAssertEqual(all.filter { $0.kind == .question }.count, 1)
        XCTAssertEqual(all.first { $0.kind == .question }?.status, .answered)
        let answer = try XCTUnwrap(all.first { $0.kind == .answer })
        let reply = try XCTUnwrap(CoachReply.decode(answer.content))
        XCTAssertEqual(reply.stats?.first?.value, "2,000 yd")
        XCTAssertEqual(reply.chart, "longest")
        XCTAssertEqual(reply.followUps, ["Make it longer"])
        XCTAssertEqual(c.unreadCount, 1)
        c.isVisible = true
        XCTAssertEqual(c.unreadCount, 0)
    }

    func testOfflineQuestionStaysPendingAndSendsLater() async throws {
        MockAPI.failWith = URLError(.notConnectedToInternet)
        let c = makeConversation()
        XCTAssertTrue(c.ask("Plan my week"))
        await waitUntilIdle(c)
        let q = try XCTUnwrap(messages().first { $0.kind == .question })
        XCTAssertEqual(q.status, .pending, "kept for a retry, never dropped")
        XCTAssertNotNil(q.errorText)

        MockAPI.failWith = nil
        MockAPI.responses = [(200, ["stop_reason": "tool_use", "content": [["type": "tool_use", "id": "t1", "name": "reply", "input": ["headline": "Here it is"]]]])]
        c.resumePending()
        await waitUntilIdle(c)
        XCTAssertEqual(q.status, .answered)
        XCTAssertEqual(messages().filter { $0.kind == .answer }.count, 1)
    }

    func testKeyErrorFailsVisiblyAndRetryWorks() async throws {
        MockAPI.responses = [(401, ["error": ["message": "invalid x-api-key"]])]
        let c = makeConversation()
        XCTAssertTrue(c.ask("Hello"))
        await waitUntilIdle(c)
        let q = try XCTUnwrap(messages().first { $0.kind == .question })
        XCTAssertEqual(q.status, .failed)
        XCTAssertFalse((q.errorText ?? "").isEmpty)
        MockAPI.responses = [(200, ["stop_reason": "tool_use", "content": [["type": "tool_use", "id": "t1", "name": "reply", "input": ["headline": "Hi"]]]])]
        c.retry(q)
        await waitUntilIdle(c)
        XCTAssertEqual(q.status, .answered)
    }

    func testQuestionInterruptedByTerminationResumes() async throws {
        let ctx = container.mainContext
        let q = ChatMessage(content: "Plan my week", isUser: true)
        q.kind = .question
        q.status = .sending   // the app was killed mid-request
        ctx.insert(q)
        try ctx.save()
        MockAPI.responses = [(200, ["stop_reason": "tool_use", "content": [["type": "tool_use", "id": "t1", "name": "reply", "input": ["headline": "Done"]]]])]
        let c = makeConversation()   // app launch
        await waitUntilIdle(c)
        XCTAssertEqual(q.status, .answered)
    }

    func testProposalApplyAndUndo() async throws {
        let ctx = container.mainContext
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: .now))!
        let old = Workout(scheduledDate: tomorrow, title: "Old", totalDistance: 800, focus: "Long swim", effortLevel: "5/10",
                          sets: [WorkoutSet(type: "Main", reps: 1, distance: 350, rest: 0, instructions: "")])
        ctx.insert(old)
        let proposed = Workout(scheduledDate: tomorrow, title: "Longer", totalDistance: 0, focus: "Long swim", effortLevel: "5/10",
                               sets: [WorkoutSet(type: "Main", reps: 1, distance: 450, rest: 0, instructions: "")])
        let answer = ChatMessage(content: "x", isUser: false)
        answer.kind = .answer
        answer.proposalJSON = CoachProposal(workouts: [proposed]).encoded
        ctx.insert(answer)
        try ctx.save()
        let c = makeConversation()
        c.apply(proposalOn: answer)
        var titles = ((try? ctx.fetch(FetchDescriptor<Workout>())) ?? []).map(\.title)
        XCTAssertEqual(titles, ["Longer"])
        c.apply(proposalOn: answer)
        XCTAssertEqual(((try? ctx.fetch(FetchDescriptor<Workout>())) ?? []).count, 1, "applying twice does nothing")
        c.undo(proposalOn: answer)
        titles = ((try? ctx.fetch(FetchDescriptor<Workout>())) ?? []).map(\.title)
        XCTAssertEqual(titles, ["Old"])
    }

    func testAnExtraSwimKeepsThePlannedOnes() throws {
        let ctx = container.mainContext
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: .now))!
        func make(_ title: String, _ focus: String) -> Workout {
            Workout(scheduledDate: tomorrow, title: title, totalDistance: 600, focus: focus, effortLevel: "4/10",
                    sets: [WorkoutSet(type: "Main", reps: 1, distance: 600, rest: 0, instructions: "")])
        }
        let long = make("Longer swim", "Long swim")
        ctx.insert(long)
        let answer = ChatMessage(content: "x", isUser: false)
        answer.kind = .answer
        answer.proposalJSON = CoachProposal(workouts: [make("Easy extra", "Technique")], addsOnly: true).encoded
        ctx.insert(answer)
        try ctx.save()
        func titles() -> [String] { ((try? ctx.fetch(FetchDescriptor<Workout>())) ?? []).map(\.title).sorted() }
        let c = makeConversation()
        c.apply(proposalOn: answer)
        XCTAssertEqual(titles(), ["Easy extra", "Longer swim"])
        c.undo(proposalOn: answer)
        XCTAssertEqual(titles(), ["Longer swim"])
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<Workout>()).first?.id, long.id, "the planned swim was never touched")
    }

    func testProposalsSavedBeforeExtraSwimsStillReplace() throws {
        let p = try XCTUnwrap(CoachProposal.decode(#"{"drafts":[],"replaced":[],"insertedIds":[]}"#))
        XCTAssertNil(p.addsOnly)
        let open = Workout(scheduledDate: .now, title: "Open", totalDistance: 600, focus: "Technique", effortLevel: "4/10", sets: [])
        XCTAssertEqual(p.replacedOnApply([open]).count, 1)
    }
}

final class FastRebuildTests: XCTestCase {
    func testPreviousBestSpeedsUpTheLongSwimButNotTheStart() {
        let cal = Calendar.current
        func d(_ m: Int, _ day: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: m, day: day, hour: 9))! }
        var p = AthleteProfile.default
        p.currentLongestOverride = 350
        p.trainingStartDate = d(10, 4)
        let today = d(11, 29)
        var sessions: [SessionPoint] = []
        var day = d(10, 5)
        while day < today {
            sessions.append(SessionPoint(date: day, durationMinutes: 30, distance: 1200, longestContinuous: 400, longestContinuousSeconds: 520))
            day = cal.date(byAdding: .day, value: 3, to: day)!
        }
        let m = TrainingMetrics.compute(sessions: sessions, workouts: [], profile: p, today: today)
        func longMain(_ best: Double?) -> Int {
            WeekPlanner.plan(profile: p, phase: .base, metrics: m, currentLevel: 500, today: today, previousBest: best)
                .first { $0.kind == .long }?.sets.map(\.distance).max() ?? 0
        }
        XCTAssertEqual(longMain(nil), 550)    // 500 × 1.10
        XCTAssertEqual(longMain(2000), 575)   // 500 × 1.15 while below half the 2,000 yd best
        XCTAssertEqual(longMain(900), 550)    // best under twice the level: normal growth
    }
}

/// Records background sends instead of using a real background URLSession.
final class FakeTransport: CoachBackgroundSending {
    var sent: [(body: [String: Any], questionId: UUID)] = []
    var alive: Set<UUID> = []
    func send(body: [String: Any], apiKey: String, questionId: UUID) throws {
        sent.append((body, questionId))
        alive.insert(questionId)
    }
    func inFlightQuestionIds() async -> Set<UUID> { alive }
}

@MainActor
final class CoachBackgroundTests: XCTestCase {
    private var container: ModelContainer!
    private var keychainBackup: KeychainStore!
    private var fake: FakeTransport!

    override func setUp() async throws {
        container = try ModelContainer(for: SwimSession.self, Workout.self, SeasonPhase.self, CoachNote.self, ChatMessage.self, EnduranceTarget.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        MockAPI.responses = []; MockAPI.requests = []; MockAPI.failWith = nil
        keychainBackup = APIKeyStore.keychain
        APIKeyStore.keychain = KeychainStore(service: "test.bg.\(UUID().uuidString)")
        APIKeyStore.apiKey = "sk-ant-test"
        fake = FakeTransport()
    }

    override func tearDown() async throws {
        APIKeyStore.apiKey = ""
        APIKeyStore.keychain = keychainBackup
    }

    private func makeConversation() -> CoachConversation {
        let c = CoachConversation()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAPI.self]
        c.api.urlSession = URLSession(configuration: config)
        c.api.useStreaming = false
        c.transport = fake
        c.configure(container)
        return c
    }

    private func messages() -> [ChatMessage] {
        (try? container.mainContext.fetch(FetchDescriptor<ChatMessage>(sortBy: [SortDescriptor(\.timestamp)]))) ?? []
    }

    private func json(_ obj: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: obj) }

    private func waitUntilIdle(_ c: CoachConversation) async {
        for _ in 0..<100 where c.activeQuestionId != nil { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Ask, leave the app (hand-off), then two background wakes: a tool call that needs a follow-up, then the reply.
    func testHandOffThenToolChainAcrossWakes() async throws {
        MockAPI.responses = [(200, ["stop_reason": "tool_use", "content": [["type": "tool_use", "id": "f1", "name": "reply", "input": ["headline": "Foreground"]]]])]
        let c = makeConversation()
        XCTAssertTrue(c.ask("Plan my week"))
        c.handOffToBackground()
        let q = try XCTUnwrap(messages().first { $0.kind == .question })
        XCTAssertEqual(q.status, .background)
        XCTAssertEqual(fake.sent.count, 1)
        XCTAssertEqual(fake.sent[0].body["stream"] as? Bool ?? false, false)
        XCTAssertTrue(c.isBusy, "the composer stays disabled while the background request runs")
        // The foreground request finishes anyway: its answer must be ignored (the background session owns the question).
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(messages().filter { $0.kind == .answer }.count, 0)

        // Wake 1: the coach proposes workouts and needs a follow-up request.
        let workouts: [String: Any] = ["workouts": [["title": "Long swim", "date": "2099-01-05", "focus": "Long swim", "effort_level": "5/10",
                                                      "sets": [["type": "Main", "reps": 1, "distance": 450, "rest": 0, "instructions": "easy"]]]]]
        c.handleBackgroundResponse(questionId: q.id, status: 200,
                                   data: json(["stop_reason": "tool_use", "content": [["type": "tool_use", "id": "t1", "name": "update_workouts", "input": workouts]]]),
                                   error: nil)
        XCTAssertEqual(q.status, .background)
        XCTAssertEqual(fake.sent.count, 2, "follow-up queued on the background session")
        let followUp = fake.sent[1].body["messages"] as? [[String: Any]] ?? []
        XCTAssertEqual((followUp.last?["content"] as? [[String: Any]])?.first?["tool_use_id"] as? String, "t1")

        // Wake 2: the final reply.
        let reply = json(["stop_reason": "tool_use", "content": [["type": "tool_use", "id": "t2", "name": "reply", "input": ["headline": "Longer long swim on Saturday"]]]])
        c.handleBackgroundResponse(questionId: q.id, status: 200, data: reply, error: nil)
        XCTAssertEqual(q.status, .answered)
        let answers = messages().filter { $0.kind == .answer }
        XCTAssertEqual(answers.count, 1)
        XCTAssertEqual(CoachReply.decode(answers[0].content)?.headline, "Longer long swim on Saturday")
        XCTAssertNotNil(answers[0].proposalJSON, "the plan change waits for Apply")
        XCTAssertEqual(((try? container.mainContext.fetch(FetchDescriptor<Workout>())) ?? []).count, 0, "nothing applied automatically")
        XCTAssertFalse(c.isBusy)

        // A duplicate delivery of the last response changes nothing.
        c.handleBackgroundResponse(questionId: q.id, status: 200, data: reply, error: nil)
        XCTAssertEqual(messages().filter { $0.kind == .answer }.count, 1)
    }

    func testBackgroundErrorsKeepTheQuestion() throws {
        let c = makeConversation()
        let ctx = container.mainContext
        func backgroundQuestion() throws -> ChatMessage {
            let q = ChatMessage(content: "Hi \(UUID())", isUser: true)
            q.kind = .question
            q.status = .background
            let run = c.api.startRun(userContent: q.content, conversationHistory: [], swimContext: "", coachContext:
                CoachContext(profile: .default, phases: [], notes: [], metrics: TrainingMetrics.compute(sessions: [], workouts: [], profile: .default)))
            q.runJSON = String(data: try JSONEncoder().encode(run), encoding: .utf8)
            ctx.insert(q)
            try ctx.save()
            return q
        }
        let offline = try backgroundQuestion()
        c.handleBackgroundResponse(questionId: offline.id, status: 0, data: nil, error: URLError(.notConnectedToInternet))
        XCTAssertEqual(offline.status, .pending)
        XCTAssertNotNil(offline.errorText)

        let badKey = try backgroundQuestion()
        c.handleBackgroundResponse(questionId: badKey.id, status: 401, data: json(["error": ["message": "invalid x-api-key"]]), error: nil)
        XCTAssertEqual(badKey.status, .failed, "shown with Retry")

        let busy = try backgroundQuestion()
        c.handleBackgroundResponse(questionId: busy.id, status: 529, data: json(["error": ["message": "overloaded"]]), error: nil)
        XCTAssertEqual(busy.status, .pending)
    }

    func testForegroundAnswerWinsOverLateBackgroundResponse() async throws {
        MockAPI.responses = [(200, ["stop_reason": "tool_use", "content": [["type": "tool_use", "id": "f1", "name": "reply", "input": ["headline": "Quick answer"]]]])]
        let c = makeConversation()
        XCTAssertTrue(c.ask("Quick one"))
        await waitUntilIdle(c)
        let q = try XCTUnwrap(messages().first { $0.kind == .question })
        XCTAssertEqual(q.status, .answered)
        c.handleBackgroundResponse(questionId: q.id, status: 200,
                                   data: json(["stop_reason": "end_turn", "content": [["type": "text", "text": "late"]]]), error: nil)
        XCTAssertEqual(messages().filter { $0.kind == .answer }.count, 1)
    }

    func testRunSurvivesEncoding() throws {
        let api = AnthropicService()
        var run = api.startRun(userContent: "Hello", conversationHistory: [], swimContext: "", coachContext:
            CoachContext(profile: .default, phases: [], notes: [], metrics: TrainingMetrics.compute(sessions: [], workouts: [], profile: .default)))
        run.actions = ["Saved a note"]
        let back = try JSONDecoder().decode(AnthropicService.Run.self, from: JSONEncoder().encode(run))
        XCTAssertEqual(back.messages.count, 1)
        XCTAssertEqual(back.actions, ["Saved a note"])
        XCTAssertEqual(back.model, run.model)
    }
}
