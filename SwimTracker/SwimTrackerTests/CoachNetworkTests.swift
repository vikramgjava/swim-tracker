import XCTest
import SwiftData
@testable import SwimTracker

/// Feeds canned Messages API responses through AnthropicService (no network, no API key needed).
final class MockAPI: URLProtocol {
    nonisolated(unsafe) static var responses: [(status: Int, body: Any)] = []
    nonisolated(unsafe) static var requests: [[String: Any]] = []
    nonisolated(unsafe) static var failWith: URLError?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if let body = request.httpBodyStream.map(Self.read) ?? request.httpBody,
           let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            Self.requests.append(json)
        }
        if let err = Self.failWith {
            client?.urlProtocol(self, didFailWithError: err)
            return
        }
        let next: (status: Int, body: Any) = Self.responses.isEmpty ? (500, ["error": ["message": "no more"]] as Any) : Self.responses.removeFirst()
        let data = (next.body as? String).map { Data($0.utf8) } ?? (try! JSONSerialization.data(withJSONObject: next.body))
        let resp = HTTPURLResponse(url: request.url!, statusCode: next.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static func read(_ stream: InputStream) -> Data {
        stream.open(); defer { stream.close() }
        var data = Data(); var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
        return data
    }
}

@MainActor
final class CoachNetworkTests: XCTestCase {
    private var service: AnthropicService!
    private var container: ModelContainer!
    private var keychainBackup: KeychainStore!

    override func setUp() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAPI.self]
        service = AnthropicService()
        service.urlSession = URLSession(configuration: config)
        service.useStreaming = false
        MockAPI.responses = []; MockAPI.requests = []; MockAPI.failWith = nil
        container = try ModelContainer(for: SwimSession.self, Workout.self, SeasonPhase.self, CoachNote.self, ChatMessage.self, EnduranceTarget.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        keychainBackup = APIKeyStore.keychain
        APIKeyStore.keychain = KeychainStore(service: "test.coach.\(UUID().uuidString)")
        APIKeyStore.apiKey = "sk-ant-test"
    }

    override func tearDown() async throws {
        APIKeyStore.apiKey = ""
        APIKeyStore.keychain = keychainBackup
    }

    private var context: CoachContext {
        let p = AthleteProfile.default
        return CoachContext(profile: p, phases: SeasonPlanner.generate(profile: p), notes: [],
                            metrics: TrainingMetrics.compute(sessions: [], workouts: [], profile: p))
    }

    private func send(_ text: String = "Plan my week") async throws -> String {
        try await service.sendMessage(userContent: text, conversationHistory: [], swimContext: "", coachContext: context,
                                      modelContext: container.mainContext)
    }

    private func toolUse(_ name: String, _ input: Any, id: String = "t1") -> [String: Any] {
        ["type": "tool_use", "id": id, "name": name, "input": input]
    }

    func testStructuredReplyEndsInOneCall() async throws {
        MockAPI.responses = [(200, ["stop_reason": "tool_use", "content": [toolUse("reply", ["headline": "Swim 3x", "bullets": ["Mon", "Wed", "Sat", "extra"]])]])]
        let out = try await send()
        let reply = try XCTUnwrap(CoachReply.decode(out))
        XCTAssertEqual(reply.headline, "Swim 3x")
        XCTAssertEqual(reply.bullets.count, 3)
        XCTAssertEqual(MockAPI.requests.count, 1)
        XCTAssertEqual(MockAPI.requests.first?["model"] as? String, AthleteProfile.defaultModel)
    }

    func testAnExtraSwimIsProposedAsAnAddition() async throws {
        let extra: [String: Any] = ["add_to_plan": true,
                                    "workouts": [["title": "Easy extra", "date": "2099-01-05", "focus": "Technique", "effort_level": "4/10",
                                                  "sets": [["type": "Main", "reps": 4, "distance": 100, "rest": 30, "instructions": "x"]]]]]
        MockAPI.responses = [
            (200, ["stop_reason": "tool_use", "content": [toolUse("update_workouts", extra)]]),
            (200, ["stop_reason": "tool_use", "content": [toolUse("reply", ["headline": "Added"], id: "t2")]])
        ]
        _ = try await send()
        XCTAssertTrue(service.proposalAddsOnly)
        XCTAssertEqual(service.lastProposal?.addsOnly, true)
    }

    func testWorkoutsThenReply() async throws {
        let workouts: [String: Any] = ["workouts": [["title": "Tech", "date": "2099-01-05", "focus": "Technique", "effort_level": "5/10",
                                                      "sets": [["type": "Main", "reps": 4, "distance": 100, "rest": 30, "instructions": "x"]]]]]
        MockAPI.responses = [
            (200, ["stop_reason": "tool_use", "content": [toolUse("update_workouts", workouts)]]),
            (200, ["stop_reason": "tool_use", "content": [toolUse("reply", ["headline": "Here's your week"], id: "t2")]])
        ]
        let out = try await send()
        XCTAssertEqual(CoachReply.decode(out)?.headline, "Here's your week")
        XCTAssertEqual(service.proposedWorkouts.count, 1)
        XCTAssertEqual(service.proposedWorkouts.first?.totalDistance, 400)
        XCTAssertFalse(service.proposalAddsOnly, "a plan replaces the open swims unless it says otherwise")
        // The second request must answer the first tool call.
        let second = MockAPI.requests[1]["messages"] as! [[String: Any]]
        let results = second.last!["content"] as! [[String: Any]]
        XCTAssertEqual(results.first?["tool_use_id"] as? String, "t1")
    }

    func testMalformedToolInputGetsErrorResultAndNoCrash() async throws {
        MockAPI.responses = [
            (200, ["stop_reason": "tool_use", "content": [toolUse("update_workouts", "not an object"), ["type": "tool_use", "name": "reply"]]]),
            (200, ["stop_reason": "end_turn", "content": [["type": "text", "text": "Sorry, try again."]]])
        ]
        let out = try await send()
        XCTAssertEqual(out, "Sorry, try again.")
        let msgs = MockAPI.requests[1]["messages"] as! [[String: Any]]
        let assistant = msgs[msgs.count - 2]["content"] as! [[String: Any]]
        XCTAssertFalse(assistant.contains { $0["type"] as? String == "tool_use" && $0["id"] == nil }, "id-less tool call must be dropped")
        let results = msgs.last!["content"] as! [[String: Any]]
        XCTAssertEqual(results.first?["is_error"] as? Bool, true)
    }

    func testTruncatedReplyIsRejectedWithoutSideEffects() async throws {
        MockAPI.responses = [(200, ["stop_reason": "max_tokens", "content": [toolUse("update_workouts", ["workouts": [["title": "half"]]])]])]
        do {
            _ = try await send()
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("cut off"))
        }
        XCTAssertTrue(service.proposedWorkouts.isEmpty)
    }

    func testEmptyHeadlineFallsBackToText() async throws {
        MockAPI.responses = [(200, ["stop_reason": "end_turn", "content": [["type": "text", "text": "Plain answer"], toolUse("reply", ["headline": ""])]])]
        let out = try await send()
        XCTAssertFalse(out.hasPrefix(CoachReply.marker))
        XCTAssertEqual(out, "Plain answer")
    }

    func testFriendlyErrors() async throws {
        for (status, expected) in [(401, "rejected"), (429, "Too many"), (529, "busy"), (404, "model")] {
            MockAPI.responses = [(status, ["error": ["message": "x"]])]
            do { _ = try await send(); XCTFail("expected error for \(status)") }
            catch { XCTAssertTrue(error.localizedDescription.contains(expected), "\(status): \(error.localizedDescription)") }
        }
        MockAPI.responses = [(200, "{not json")]
        do { _ = try await send(); XCTFail() } catch { XCTAssertTrue(error.localizedDescription.contains("garbled")) }
        MockAPI.failWith = URLError(.notConnectedToInternet)
        do { _ = try await send(); XCTFail() } catch { XCTAssertTrue(error.localizedDescription.contains("offline")) }
    }

    func testMissingKey() async throws {
        APIKeyStore.apiKey = ""
        do { _ = try await send(); XCTFail() } catch { XCTAssertTrue(error.localizedDescription.contains("API key")) }
    }

    // MARK: Post-swim analysis

    private func analyze() async throws -> WorkoutAnalysis? {
        let session = SwimSession(date: .now, distance: 1150, duration: 30, notes: "", difficulty: 5)
        container.mainContext.insert(session)
        return try await service.analyzeWorkout(session: session, recentSessions: [])
    }

    func testAnalysisLeavesRoomForThinkingAndDecodes() async throws {
        let answer = #"{"performanceScore": 7, "planCompletion": "unplanned", "planSummary": "No plan.", "insights": ["a", "b", "c"], "recommendation": "Rest less.", "swolfTrend": "stable", "paceTrend": "consistent", "effortVsPerformance": "efficient"}"#
        MockAPI.responses = [(200, ["stop_reason": "end_turn", "content": [["type": "thinking", "thinking": "", "signature": "s"], ["type": "text", "text": answer]]])]
        let analysis = try await analyze()
        XCTAssertEqual(analysis?.performanceScore, 7)
        let request = try XCTUnwrap(MockAPI.requests.first)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(request["max_tokens"] as? Int), 8192, "thinking counts toward max_tokens")
        let format = (request["output_config"] as? [String: Any])?["format"] as? [String: Any]
        XCTAssertEqual(format?["type"] as? String, "json_schema")
    }

    func testAnalysisCutOffDuringThinkingSaysSo() async throws {
        MockAPI.responses = [(200, ["stop_reason": "max_tokens", "content": [["type": "thinking", "thinking": "", "signature": "s"]]])]
        do { _ = try await analyze(); XCTFail("expected an error") }
        catch { XCTAssertTrue(error.localizedDescription.contains("cut off"), error.localizedDescription) }
    }

    // MARK: Streaming

    private func sse(_ events: [[String: Any]]) -> String {
        events.map { "event: x\ndata: " + String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) + "\n" }.joined(separator: "\n")
    }

    private func replyStream(headline: String, cutAt: Int? = nil, stop: String = "tool_use") -> String {
        let input = #"{"headline": "\#(headline)", "bullets": ["Mon technique", "Sat long"]}"#
        var chunks = [String(input.prefix(20)), String(input.dropFirst(20).prefix(25)), String(input.dropFirst(45))]
        if let cutAt { chunks = [String(input.prefix(cutAt))] }
        var events: [[String: Any]] = [["type": "message_start", "message": [:] as [String: Any]],
                                       ["type": "content_block_start", "index": 0, "content_block": ["type": "tool_use", "id": "t1", "name": "reply", "input": [:] as [String: Any]]]]
        events += chunks.map { ["type": "content_block_delta", "index": 0, "delta": ["type": "input_json_delta", "partial_json": $0]] }
        if cutAt == nil {
            events += [["type": "content_block_stop", "index": 0], ["type": "message_delta", "delta": ["stop_reason": stop]], ["type": "message_stop"]]
        }
        return sse(events)
    }

    func testStreamedReplyAssembles() async throws {
        service.useStreaming = true
        MockAPI.responses = [(200, replyStream(headline: "Swim 3x \\\"easy\\\""))]
        let out = try await send()
        let reply = try XCTUnwrap(CoachReply.decode(out))
        XCTAssertEqual(reply.headline, "Swim 3x \"easy\"")
        XCTAssertEqual(reply.bullets, ["Mon technique", "Sat long"])
        XCTAssertEqual(MockAPI.requests.first?["stream"] as? Bool, true)
    }

    func testInterruptedStreamFallsBackToNonStreaming() async throws {
        service.useStreaming = true
        MockAPI.responses = [
            (200, replyStream(headline: "Cut", cutAt: 30)),
            (200, ["stop_reason": "tool_use", "content": [["type": "tool_use", "id": "t1", "name": "reply", "input": ["headline": "Recovered"]]]])
        ]
        let out = try await send()
        XCTAssertEqual(CoachReply.decode(out)?.headline, "Recovered")
        XCTAssertNil(MockAPI.requests.last?["stream"])
    }

    func testStreamErrorEventIsFriendly() async throws {
        service.useStreaming = true
        MockAPI.responses = [(200, sse([["type": "message_start", "message": [:] as [String: Any]], ["type": "error", "error": ["type": "overloaded_error", "message": "Overloaded"]]]))]
        do { _ = try await send(); XCTFail() } catch { XCTAssertTrue(error.localizedDescription.contains("busy")) }
    }

    /// The follow-up request after a tool call must return thinking blocks exactly as received, signature included.
    func testStreamedThinkingIsSentBackIntact() async throws {
        service.useStreaming = true
        func start(_ i: Int, _ block: [String: Any]) -> [String: Any] { ["type": "content_block_start", "index": i, "content_block": block] }
        func delta(_ i: Int, _ d: [String: Any]) -> [String: Any] { ["type": "content_block_delta", "index": i, "delta": d] }
        func stop(_ i: Int) -> [String: Any] { ["type": "content_block_stop", "index": i] }
        let events: [[String: Any]] = [
            ["type": "message_start", "message": [:] as [String: Any]],
            // Thinking text omitted (the default): only a signature arrives.
            start(0, ["type": "thinking", "thinking": "", "signature": ""]),
            delta(0, ["type": "signature_delta", "signature": "sig-A"]),
            stop(0),
            start(1, ["type": "thinking", "thinking": "", "signature": ""]),
            delta(1, ["type": "thinking_delta", "thinking": "Check the "]),
            delta(1, ["type": "thinking_delta", "thinking": "last swim."]),
            delta(1, ["type": "signature_delta", "signature": "sig-B"]),
            stop(1),
            start(2, ["type": "tool_use", "id": "n1", "name": "save_coach_note", "input": [:] as [String: Any]]),
            delta(2, ["type": "input_json_delta", "partial_json": #"{"text": "Swam 450 yd nonstop", "category": "general"}"#]),
            stop(2),
            ["type": "message_delta", "delta": ["stop_reason": "tool_use"]],
            ["type": "message_stop"]
        ]
        MockAPI.responses = [(200, sse(events)), (200, replyStream(headline: "On track"))]
        let out = try await send("Am I on track?")
        XCTAssertEqual(CoachReply.decode(out)?.headline, "On track")
        XCTAssertEqual(MockAPI.requests.count, 2)
        let messages = try XCTUnwrap(MockAPI.requests.last?["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 3)
        let sent = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
        XCTAssertEqual(sent.map { $0["type"] as? String }, ["thinking", "thinking", "tool_use"])
        XCTAssertEqual(sent[0]["thinking"] as? String, "")
        XCTAssertEqual(sent[0]["signature"] as? String, "sig-A")
        XCTAssertEqual(sent[1]["thinking"] as? String, "Check the last swim.")
        XCTAssertEqual(sent[1]["signature"] as? String, "sig-B")
    }

    func testPartialPreviewParsing() {
        XCTAssertEqual(StreamAssembler.partialString(after: "headline", in: #"{"headline": "Swim thr"#), "Swim thr")
        XCTAssertEqual(StreamAssembler.partialArray(after: "bullets", in: #"{"headline":"x","bullets":["one","tw"#), ["one", "tw"])
        XCTAssertNil(StreamAssembler.partialString(after: "headline", in: #"{"bul"#))
    }

    func testStreamCutAtMaxTokensDoesNotRetryOrAct() async throws {
        service.useStreaming = true
        let events: [[String: Any]] = [
            ["type": "message_start", "message": [:] as [String: Any]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "tool_use", "id": "t1", "name": "update_workouts", "input": [:] as [String: Any]]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "input_json_delta", "partial_json": #"{"workouts": [{"title": "Tech"#]],
            ["type": "content_block_stop", "index": 0],
            ["type": "message_delta", "delta": ["stop_reason": "max_tokens"]],
            ["type": "message_stop"]
        ]
        MockAPI.responses = [(200, sse(events))]
        do { _ = try await send(); XCTFail("expected cut-off error") } catch { XCTAssertTrue(error.localizedDescription.contains("cut off")) }
        XCTAssertEqual(MockAPI.requests.count, 1, "no silent retry")
        XCTAssertTrue(service.proposedWorkouts.isEmpty)
    }
}
