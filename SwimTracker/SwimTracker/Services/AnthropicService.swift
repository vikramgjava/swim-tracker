import Foundation
import SwiftData
import OSLog

enum AnthropicError: LocalizedError {
    case missingAPIKey
    case apiError(String)
    case invalidResponse
    case parseError

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "API key not set. Open Settings and add your Anthropic API key."
        case .apiError(let message):
            return message
        case .invalidResponse:
            return "No answer from the coach. Try again."
        case .parseError:
            return "The coach's answer came back garbled. Try again."
        }
    }
}

/// A short, structured coach answer rendered as a native card.
struct CoachReply: Codable, Equatable {
    var headline: String
    var bullets: [String]
    var detail: String?
    var choices: [String]? = nil
    var done: [String]? = nil
    /// Up to 3 numbers shown as chips, e.g. ("Longest this month", "500 yd").
    var stats: [Stat]? = nil
    /// A mini chart drawn from the athlete's own data: "longest", "weekly_yards" or "easy_pace".
    var chart: String? = nil
    /// 2-3 short next questions offered as chips.
    var followUps: [String]? = nil

    struct Stat: Codable, Equatable { var label: String; var value: String }

    static let marker = "§REPLY§"

    var encoded: String {
        guard let data = try? JSONEncoder().encode(self), let json = String(data: data, encoding: .utf8) else { return headline }
        return Self.marker + json
    }

    static func decode(_ content: String) -> CoachReply? {
        guard content.hasPrefix(marker), let data = content.dropFirst(marker.count).data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(CoachReply.self, from: data)
    }

    /// Plain text for history sent back to the model.
    var plainText: String {
        ([headline] + bullets.map { "- \($0)" } + (detail.map { [$0] } ?? [])).joined(separator: "\n")
    }
}

/// A choice the coach offered through the offer_choices tool.
struct OfferedChoice {
    var title: String
    var detail: String
}

@MainActor
@Observable
final class AnthropicService {
    var isLoading = false
    var isAnalyzing = false
    var errorMessage: String?
    var workoutsUpdated = false
    var proposedWorkouts: [Workout] = []
    /// True when the proposed workouts are extra swims: accepting them keeps the open ones.
    private(set) var proposalAddsOnly = false
    var pendingEnduranceTargets: [EnduranceTarget] = []
    /// Short descriptions of changes the coach made directly (plan edits, saved notes), shown in chat.
    var lastActions: [String] = []
    /// Text of the answer so far while it streams in (headline and bullets of the reply card, or plain text).
    var streamingPreview = ""
    /// Streaming can be turned off (tests, or if a proxy breaks server-sent events).
    var useStreaming = true

    private let log = Logger(subsystem: "com.vikramgjava.swimtracker", category: "Coach")
    private let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    private let maxToolRounds = 4
    /// Injectable for tests.
    var urlSession: URLSession = .shared

    static func friendly(_ error: URLError) -> AnthropicError {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dataNotAllowed:
            return .apiError("You're offline. The plan and Life happens buttons still work; ask again when you're connected.")
        case .timedOut:
            return .apiError("The coach took too long to answer. Try again.")
        default:
            return .apiError("Couldn't reach the coach (\(error.localizedDescription)).")
        }
    }

    static func friendlyMessage(status: Int, detail: String?) -> String {
        switch status {
        case 401, 403: return "Your API key was rejected. Check it in Settings → Coach."
        case 404: return "The coach model wasn't found. Pick a model in Settings → Coach."
        case 400: return "The coach couldn't read that request\(detail.map { ": \($0)" } ?? ".")"
        case 429: return "Too many requests right now. Wait a minute and try again."
        case 500...599: return "The coach service is busy. Try again in a moment."
        default: return "The coach returned an error (\(status))\(detail.map { ": \($0)" } ?? ".")"
        }
    }

    private var model: String {
        let m = ProfileStore.shared.profile.aiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return m.isEmpty ? AthleteProfile.defaultModel : m
    }

    // MARK: - Tool definitions

    static let workoutTool: [String: Any] = [
        "name": "update_workouts",
        "description": "Propose the athlete's next workouts. The athlete reviews and accepts them, then they appear in the Upcoming tab and replace any not-yet-done workouts. The athlete swims on any day they like, so dates are suggestions: plan whole weeks (Sunday to Saturday), start from the usual swim days, and give every week exactly one long swim with focus \"Long swim\". To add an extra swim and leave the planned ones alone, set add_to_plan to true and send only the extra swim.",
        "input_schema": [
            "type": "object",
            "properties": [
                "add_to_plan": ["type": "boolean", "description": "true: only add these workouts and keep every planned one. false or left out: these workouts replace all not-yet-done ones"],
                "workouts": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "title": ["type": "string", "description": "Short title, e.g. 'Technique: long exhale'"],
                            "date": ["type": "string", "description": "ISO date YYYY-MM-DD, today or later"],
                            "focus": ["type": "string", "description": "The swim's job: 'Technique', 'Steady intervals' or 'Long swim'"],
                            "effort_level": ["type": "string", "description": "e.g. '5-6/10'"],
                            "skill_goal": ["type": "string", "description": "One skill to think about during this swim"],
                            "short_version": ["type": "string", "description": "A ~25 minute version for busy or tired days"],
                            "notes": ["type": "string", "description": "Optional coach notes; for the long swim include the target in minutes"],
                            "sets": [
                                "type": "array",
                                "items": [
                                    "type": "object",
                                    "properties": [
                                        "type": ["type": "string", "enum": ["Warm-up", "KICK", "PULL", "Main", "Anaerobic", "Open Water", "Cool Down", "Drill"]],
                                        "reps": ["type": "integer"],
                                        "distance": ["type": "integer", "description": "Yards per rep, a multiple of the pool length"],
                                        "rest": ["type": "integer", "description": "Rest between reps in seconds"],
                                        "instructions": ["type": "string"]
                                    ] as [String: Any],
                                    "required": ["type", "reps", "distance", "rest", "instructions"]
                                ] as [String: Any]
                            ]
                        ] as [String: Any],
                        "required": ["title", "date", "focus", "effort_level", "sets"]
                    ] as [String: Any]
                ]
            ] as [String: Any],
            "required": ["workouts"]
        ] as [String: Any]
    ]

    static let enduranceTargetTool: [String: Any] = [
        "name": "set_endurance_targets",
        "description": "Set weekly targets for the longest continuous swim (yards). Week numbers are 0-based from the season start date given in the system prompt.",
        "input_schema": [
            "type": "object",
            "properties": [
                "targets": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "week_number": ["type": "integer"],
                            "target_distance": ["type": "number"],
                            "notes": ["type": "string"]
                        ] as [String: Any],
                        "required": ["week_number", "target_distance"]
                    ] as [String: Any]
                ]
            ] as [String: Any],
            "required": ["targets"]
        ] as [String: Any]
    ]

    static let seasonPlanTool: [String: Any] = [
        "name": "update_season_plan",
        "description": "Revise phases of the season plan (dates, focus, milestone, or mark a milestone as met). Only include phases that change.",
        "input_schema": [
            "type": "object",
            "properties": [
                "reason": ["type": "string", "description": "One sentence on why the plan changes"],
                "phases": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "phase": ["type": "string", "enum": ["Rebuild", "Base", "Build", "Open water", "Taper"]],
                            "start_date": ["type": "string", "description": "ISO date YYYY-MM-DD"],
                            "end_date": ["type": "string", "description": "ISO date YYYY-MM-DD"],
                            "focus": ["type": "string"],
                            "milestone": ["type": "string"],
                            "milestone_met": ["type": "boolean"]
                        ] as [String: Any],
                        "required": ["phase"]
                    ] as [String: Any]
                ]
            ] as [String: Any],
            "required": ["phases"]
        ] as [String: Any]
    ]

    static let coachNoteTool: [String: Any] = [
        "name": "save_coach_note",
        "description": "Save a short note to remember across conversations: injuries or pain, preferences, schedule constraints, what felt hard or easy.",
        "input_schema": [
            "type": "object",
            "properties": [
                "text": ["type": "string"],
                "category": ["type": "string", "enum": ["injury", "preference", "schedule", "feedback", "general"]]
            ] as [String: Any],
            "required": ["text"]
        ] as [String: Any]
    ]

    static let choicesTool: [String: Any] = [
        "name": "offer_choices",
        "description": "Show the athlete 2-4 tappable choices. Use this instead of listing options in your text.",
        "input_schema": [
            "type": "object",
            "properties": [
                "choices": [
                    "type": "array",
                    "minItems": 2,
                    "maxItems": 4,
                    "items": [
                        "type": "object",
                        "properties": [
                            "title": ["type": "string", "description": "2-4 words"],
                            "description": ["type": "string", "description": "One short sentence"]
                        ] as [String: Any],
                        "required": ["title"]
                    ] as [String: Any]
                ]
            ] as [String: Any],
            "required": ["choices"]
        ] as [String: Any]
    ]

    static let replyTool: [String: Any] = [
        "name": "reply",
        "description": "Your answer to the athlete, shown as a compact card on a phone. Call this exactly once, last, for every message. Never write the answer as plain text.",
        "input_schema": [
            "type": "object",
            "properties": [
                "headline": ["type": "string", "description": "The answer in 12 words or fewer. Numbers over adjectives."],
                "bullets": ["type": "array", "maxItems": 3, "items": ["type": "string"], "description": "Up to 3 bullets, about 12 words each."],
                "detail": ["type": "string", "description": "Optional longer explanation, hidden behind 'Why'. Plain sentences, no headings or emoji."],
                "stats": ["type": "array", "maxItems": 3, "description": "Up to 3 of the athlete's real numbers that support the answer.",
                          "items": ["type": "object", "properties": ["label": ["type": "string", "description": "2-4 words"], "value": ["type": "string", "description": "e.g. '500 yd' or '2:05/100'"]] as [String: Any], "required": ["label", "value"]] as [String: Any]],
                "chart": ["type": "string", "enum": ["longest", "weekly_yards", "easy_pace"], "description": "Optional mini chart from the athlete's data when the answer is about that trend."],
                "follow_ups": ["type": "array", "maxItems": 3, "items": ["type": "string"], "description": "2-3 short next questions or actions the athlete might tap, e.g. 'Make it longer'."]
            ] as [String: Any],
            "required": ["headline"]
        ] as [String: Any],
        "cache_control": ["type": "ephemeral"]
    ]

    private var allTools: [[String: Any]] {
        [Self.workoutTool, Self.enduranceTargetTool, Self.seasonPlanTool, Self.coachNoteTool, Self.choicesTool, Self.replyTool]
    }

    // MARK: - HTTP

    private func post(_ body: [String: Any], apiKey: String) async throws -> [String: Any] {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dataNotAllowed:
                throw AnthropicError.apiError("You're offline. The plan and Life happens buttons still work; ask again when you're connected.")
            case .timedOut:
                throw AnthropicError.apiError("The coach took too long to answer. Try again.")
            default:
                throw AnthropicError.apiError("Couldn't reach the coach (\(error.localizedDescription)).")
            }
        }
        guard let http = response as? HTTPURLResponse else { throw AnthropicError.invalidResponse }
        guard http.statusCode == 200 else {
            let detail = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])
                .flatMap { $0["error"] as? [String: Any] }?["message"] as? String
            throw AnthropicError.apiError(Self.friendlyMessage(status: http.statusCode, detail: detail))
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw AnthropicError.parseError
        }
        return json
    }

    // MARK: - Streaming

    /// Sends the request with `stream: true`, shows the answer as it arrives in `streamingPreview`, and returns a
    /// message rebuilt in the same shape as a non-streaming response. Throws `.parseError` if the stream can't be read.
    private func postStreaming(_ body: [String: Any], apiKey: String) async throws -> [String: Any] {
        var streamed = body
        streamed["stream"] = true
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: streamed)

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await urlSession.bytes(for: request)
        } catch let error as URLError {
            throw Self.friendly(error)
        }
        guard let http = response as? HTTPURLResponse else { throw AnthropicError.invalidResponse }
        if http.statusCode != 200 {
            var data = Data()
            for try await b in bytes { data.append(b) }
            let detail = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])
                .flatMap { $0["error"] as? [String: Any] }?["message"] as? String
            throw AnthropicError.apiError(Self.friendlyMessage(status: http.statusCode, detail: detail))
        }

        var assembler = StreamAssembler()
        do {
            for try await line in bytes.lines {
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                guard let data = payload.data(using: .utf8),
                      let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw AnthropicError.parseError }
                try assembler.consume(event)
                let preview = assembler.preview
                if preview != streamingPreview { streamingPreview = preview }
            }
        } catch let error as URLError {
            throw Self.friendly(error)
        }
        guard let message = assembler.message else { throw AnthropicError.parseError }
        return message
    }

    // MARK: - Chat

    /// The state of one answer in progress: the conversation sent so far and what the coach has produced. Codable, so
    /// an answer can continue in a background session after the app is suspended or relaunched.
    struct Run: Codable {
        var model: String
        var system: String
        var messagesJSON: Data
        var round = 0
        var finalText = ""
        var reply: CoachReply?
        var choices: [[String]] = []          // [title, detail]
        var actions: [String] = []
        var proposal: CoachProposal?

        var messages: [[String: Any]] {
            get { ((try? JSONSerialization.jsonObject(with: messagesJSON)) as? [[String: Any]]) ?? [] }
            set { messagesJSON = (try? JSONSerialization.data(withJSONObject: newValue)) ?? Data("[]".utf8) }
        }
    }

    /// The answer in progress (kept so the conversation can hand it to a background session).
    private(set) var currentRun: Run?
    /// The workout proposal of the last finished run.
    private(set) var lastProposal: CoachProposal?

    func startRun(userContent: String, conversationHistory: [ChatMessage], swimContext: String, coachContext: CoachContext) -> Run {
        var messages: [[String: Any]] = []
        for msg in conversationHistory.suffix(20) {
            // Strip internal formats so the model sees plain text.
            let text = CoachReply.decode(msg.content)?.plainText ?? stripChoicesBlock(msg.content)
            guard !text.isEmpty else { continue }
            messages.append(["role": msg.isUser ? "user" : "assistant", "content": text])
        }
        let fullUserContent = swimContext.isEmpty ? userContent : "\(userContent)\n\n---\nCURRENT DATA:\n\(swimContext)"
        messages.append(["role": "user", "content": fullUserContent])
        var run = Run(model: model, system: CoachPromptBuilder.systemPrompt(coachContext), messagesJSON: Data())
        run.messages = mergeConsecutiveRoles(messages)
        return run
    }

    func requestBody(for run: Run) -> [String: Any] {
        ["model": run.model, "max_tokens": 8192, "system": run.system, "tools": allTools, "messages": run.messages]
    }

    var maxRounds: Int { maxToolRounds }

    /// Applies one API response to the run (runs the tools). Returns true when the answer is complete.
    func step(_ run: inout Run, response json: [String: Any], modelContext: ModelContext) throws -> Bool {
        guard let rawBlocks = json["content"] as? [[String: Any]] else { throw AnthropicError.parseError }
        // A reply cut off by the token limit may hold half-written tool input; never act on it.
        if json["stop_reason"] as? String == "max_tokens" {
            proposedWorkouts = []
            run.proposal = nil
            throw AnthropicError.apiError("The coach's reply was too long and got cut off, so nothing was changed. Try again, or ask for fewer days at a time.")
        }
        // Drop tool calls without an id: they can't be answered and would make the next request invalid.
        let blocks = rawBlocks.filter { $0["type"] as? String != "tool_use" || $0["id"] is String }
        let round = run.round
        lastActions = run.actions

        var roundText = ""
        var toolResults: [[String: Any]] = []
        for block in blocks {
            let type = block["type"] as? String
            if type == "text", let text = block["text"] as? String {
                roundText += text
            } else if type == "tool_use", let id = block["id"] as? String {
                guard let name = block["name"] as? String, let input = block["input"] as? [String: Any] else {
                    toolResults.append(["type": "tool_result", "tool_use_id": id, "content": "Error: could not read the tool input.", "is_error": true])
                    continue
                }
                let result: String
                switch name {
                case "update_workouts":
                    result = processWorkoutTool(input: input)
                    if !proposedWorkouts.isEmpty { run.proposal = CoachProposal(workouts: proposedWorkouts, addsOnly: proposalAddsOnly) }
                case "set_endurance_targets":
                    result = processEnduranceTargetTool(input: input)
                    try? savePendingEnduranceTargets(modelContext: modelContext)
                case "update_season_plan": result = processSeasonPlanTool(input: input, modelContext: modelContext)
                case "save_coach_note": result = processCoachNoteTool(input: input, modelContext: modelContext)
                case "offer_choices":
                    let choices = parseChoices(input)
                    run.choices = choices.map { [$0.title, $0.detail] }
                    result = "Shown \(choices.count) choices to the athlete. Do not repeat them in text."
                case "reply":
                    let headline = (input["headline"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let bullets = ((input["bullets"] as? [Any]) ?? []).compactMap { $0 as? String }.prefix(3)
                    let detail = (input["detail"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    if !headline.isEmpty {
                        var r = CoachReply(headline: headline, bullets: Array(bullets), detail: detail)
                        let stats = ((input["stats"] as? [Any]) ?? []).compactMap { $0 as? [String: Any] }.compactMap { d -> CoachReply.Stat? in
                            guard let l = d["label"] as? String, let v = d["value"] as? String, !l.isEmpty, !v.isEmpty else { return nil }
                            return CoachReply.Stat(label: String(l.prefix(40)), value: String(v.prefix(20)))
                        }
                        if !stats.isEmpty { r.stats = Array(stats.prefix(3)) }
                        if let c = input["chart"] as? String, ["longest", "weekly_yards", "easy_pace"].contains(c) { r.chart = c }
                        let f = ((input["follow_ups"] as? [Any]) ?? []).compactMap { $0 as? String }.map { String($0.prefix(60)) }.filter { !$0.isEmpty }
                        if !f.isEmpty { r.followUps = Array(f.prefix(3)) }
                        run.reply = r
                    }
                    result = "Shown to the athlete."
                default: result = "Unknown tool: \(name)"
                }
                toolResults.append(["type": "tool_result", "tool_use_id": id, "content": result])
            }
        }
        run.actions = lastActions
        if !roundText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            run.finalText = run.finalText.isEmpty ? roundText : run.finalText + "\n\n" + roundText
            // A later round's own words supersede a reply card written before tool results were known.
            if round > 0 && !blocks.contains(where: { $0["name"] as? String == "reply" }) { run.reply = nil }
        }
        run.round += 1
        if toolResults.isEmpty || json["stop_reason"] as? String != "tool_use" || run.round >= maxToolRounds { return true }
        // The answer is in: no need for another round just to acknowledge display-only tools.
        let names = blocks.compactMap { $0["type"] as? String == "tool_use" ? $0["name"] as? String : nil }
        if run.reply != nil && names.allSatisfy({ $0 == "reply" || $0 == "offer_choices" }) { return true }
        log.debug("Tool round \(round + 1) handled \(toolResults.count) call(s)")
        var messages = run.messages
        messages.append(["role": "assistant", "content": blocks])
        messages.append(["role": "user", "content": toolResults])
        run.messages = messages
        return false
    }

    /// The stored message text for a finished run.
    func result(of run: Run) throws -> String {
        let choices = run.choices.map { OfferedChoice(title: $0.first ?? "", detail: $0.count > 1 ? $0[1] : "") }
        if var reply = run.reply {
            if choices.count >= 2 { reply.choices = choices.map(\.title) }
            if !run.actions.isEmpty { reply.done = run.actions }
            return reply.encoded
        }
        var finalText = run.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !finalText.isEmpty && !run.actions.isEmpty {
            finalText += "\n\n" + run.actions.map { "✓ \($0)" }.joined(separator: "\n")
        }
        if choices.count >= 2 {
            finalText += "\n\n" + Self.choicesBlock(choices)
        } else if let only = choices.first {
            finalText += "\n\n" + (only.detail.isEmpty ? only.title : "\(only.title): \(only.detail)")
        }
        if finalText.isEmpty {
            if run.proposal != nil {
                finalText = "Here are your next workouts. Review them below."
            } else if !run.actions.isEmpty {
                finalText = run.actions.joined(separator: "\n")
            } else {
                throw AnthropicError.parseError
            }
        }
        return finalText
    }

    func sendMessage(
        userContent: String,
        conversationHistory: [ChatMessage],
        swimContext: String,
        coachContext: CoachContext,
        modelContext: ModelContext
    ) async throws -> String {
        let run = startRun(userContent: userContent, conversationHistory: conversationHistory, swimContext: swimContext, coachContext: coachContext)
        return try await continueRun(run, modelContext: modelContext)
    }

    /// Runs (or continues) an answer in the foreground until it's complete.
    func continueRun(_ start: Run, modelContext: ModelContext) async throws -> String {
        let apiKey = APIKeyStore.apiKey
        guard !apiKey.isEmpty else { throw AnthropicError.missingAPIKey }

        isLoading = true
        errorMessage = nil
        workoutsUpdated = false
        lastActions = start.actions
        proposedWorkouts = []
        lastProposal = nil
        streamingPreview = ""
        currentRun = start
        defer { isLoading = false; streamingPreview = ""; currentRun = nil }

        var run = start
        while true {
            try Task.checkCancellation()
            let body = requestBody(for: run)
            let json: [String: Any]
            if useStreaming {
                do {
                    json = try await postStreaming(body, apiKey: apiKey)
                } catch AnthropicError.parseError {
                    // Stream couldn't be read cleanly: ask again without streaming.
                    streamingPreview = ""
                    json = try await post(body, apiKey: apiKey)
                }
            } else {
                json = try await post(body, apiKey: apiKey)
            }
            try Task.checkCancellation()
            let done = try step(&run, response: json, modelContext: modelContext)
            currentRun = run
            if done { break }
        }
        lastProposal = run.proposal
        return try result(of: run)
    }

    /// The Messages API needs alternating roles; merge any consecutive same-role text turns.
    private func mergeConsecutiveRoles(_ messages: [[String: Any]]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for m in messages {
            if let last = out.last, last["role"] as? String == m["role"] as? String,
               let a = last["content"] as? String, let b = m["content"] as? String {
                out[out.count - 1]["content"] = a + "\n\n" + b
            } else {
                out.append(m)
            }
        }
        // Must start with a user turn.
        while let first = out.first, first["role"] as? String != "user" { out.removeFirst() }
        return out
    }

    // MARK: - Choices (stored inside the message text so older messages keep rendering)

    static func choicesBlock(_ choices: [OfferedChoice]) -> String {
        var lines = ["OPTIONS_START"]
        for (i, c) in choices.enumerated() {
            let title = c.title.replacingOccurrences(of: " - ", with: " – ")
            lines.append(c.detail.isEmpty ? "Option \(i + 1): \(title)" : "Option \(i + 1): \(title) - \(c.detail)")
        }
        lines.append("OPTIONS_END")
        return lines.joined(separator: "\n")
    }

    private func parseChoices(_ input: [String: Any]) -> [OfferedChoice] {
        let raw = input["choices"] as? [[String: Any]] ?? []
        return raw.prefix(4).compactMap { item in
            guard let title = item["title"] as? String, !title.isEmpty else { return nil }
            return OfferedChoice(title: title, detail: (item["description"] as? String) ?? "")
        }
    }

    private func stripChoicesBlock(_ text: String) -> String {
        guard let parsed = parseCoachOptions(from: text) else { return text }
        let list = parsed.options.map { "- \($0.title)" }.joined(separator: "\n")
        return [parsed.textBefore, "(Choices offered:\n\(list))", parsed.textAfter]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    // MARK: - Tool processing

    static func parseISODate(_ string: String?) -> Date? {
        guard let string else { return nil }
        return CoachPromptBuilder.isoFormatter.date(from: String(string.prefix(10)))
    }

    /// Parses an update_workouts payload into workouts. Distances come from the sets; past dates move to tomorrow.
    static func parseWorkouts(input: [String: Any], today: Date = .now) -> [Workout] {
        guard let workoutsArray = input["workouts"] as? [[String: Any]] else { return [] }
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: today)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday

        var parsed: [Workout] = []
        for data in workoutsArray.prefix(60) {
            guard let title = data["title"] as? String,
                  let focus = data["focus"] as? String,
                  let setsArray = data["sets"] as? [[String: Any]] else { continue }
            let effort = data["effort_level"] as? String ?? ""

            var date = parseISODate(data["date"] as? String)
            if date == nil, let days = data["days_from_now"] as? Int {
                date = calendar.date(byAdding: .day, value: days, to: startOfToday)
            }
            var scheduled = date.map { calendar.startOfDay(for: $0) } ?? tomorrow
            if scheduled < startOfToday { scheduled = tomorrow }

            let sets: [WorkoutSet] = setsArray.compactMap { s in
                guard let type = s["type"] as? String,
                      let reps = intValue(s["reps"]),
                      let distance = intValue(s["distance"]) else { return nil }
                return WorkoutSet(type: String(type.prefix(40)), reps: min(max(reps, 1), 200), distance: min(max(distance, 0), 10_000),
                                  rest: min(max(intValue(s["rest"]) ?? 0, 0), 600), instructions: String((s["instructions"] as? String ?? "").prefix(500)))
            }
            let computedTotal = sets.reduce(0) { $0 + $1.reps * $1.distance }

            var notesParts: [String] = []
            if let skill = data["skill_goal"] as? String, !skill.isEmpty { notesParts.append("Skill goal: \(skill)") }
            if let notes = data["notes"] as? String, !notes.isEmpty { notesParts.append(notes) }
            if let short = data["short_version"] as? String, !short.isEmpty { notesParts.append("\(Workout.shortVersionPrefix) \(short)") }

            let workout = Workout(
                scheduledDate: scheduled,
                title: title,
                totalDistance: computedTotal,
                focus: focus,
                effortLevel: effort,
                sets: sets,
                notes: notesParts.isEmpty ? nil : notesParts.joined(separator: "\n\n")
            )
            workout.source = WorkoutSource.coach.rawValue
            parsed.append(workout)
        }
        return parsed.sorted { $0.scheduledDate < $1.scheduledDate }
    }

    /// Whole numbers from model output or a plan file, refusing anything non-finite or absurdly large.
    private static func intValue(_ any: Any?) -> Int? {
        if let i = any as? Int { return (-1_000_000...1_000_000).contains(i) ? i : nil }
        if let d = any as? Double, d.isFinite, abs(d) <= 1_000_000 { return Int(d) }
        if let s = any as? String, let i = Int(s), abs(i) <= 1_000_000 { return i }
        return nil
    }

    private func processWorkoutTool(input: [String: Any]) -> String {
        let parsed = Self.parseWorkouts(input: input)
        guard !parsed.isEmpty else { return "Error: no valid workouts found in the input." }
        proposedWorkouts = parsed
        proposalAddsOnly = input["add_to_plan"] as? Bool ?? false
        let summary = parsed.map { "\(CoachPromptBuilder.iso($0.scheduledDate)) \($0.title) \($0.totalDistance) yd" }
        return "Proposed \(parsed.count) workouts for the athlete to review (\(proposalAddsOnly ? "added to the plan, which stays as it is" : "replacing every not-yet-done workout")): " + summary.joined(separator: "; ")
    }

    private func processEnduranceTargetTool(input: [String: Any]) -> String {
        guard let targetsArray = input["targets"] as? [[String: Any]] else { return "Error: Invalid targets data" }
        var parsed: [EnduranceTarget] = []
        for t in targetsArray {
            guard let week = Self.intValue(t["week_number"]) else { continue }
            let distance = (t["target_distance"] as? Double) ?? Double(Self.intValue(t["target_distance"]) ?? 0)
            guard distance > 0 else { continue }
            parsed.append(EnduranceTarget(weekNumber: week, targetDistance: distance, coachNotes: t["notes"] as? String))
        }
        pendingEnduranceTargets = parsed
        return "Saved \(parsed.count) endurance targets."
    }

    private func processSeasonPlanTool(input: [String: Any], modelContext: ModelContext) -> String {
        guard let changes = input["phases"] as? [[String: Any]] else { return "Error: no phases given" }
        let phases = SeasonPlanStore.fetch(modelContext)
        let result = Self.applyPlanChanges(changes, to: phases.map(\.snapshot))
        switch result {
        case .failure(let message):
            return "Error: \(message) Nothing was changed."
        case .success(let (updated, changedNames)):
            guard !changedNames.isEmpty else { return "No matching phases were changed." }
            for spec in updated {
                guard let phase = phases.first(where: { $0.order == spec.order }) else { continue }
                phase.startDate = spec.startDate
                phase.endDate = spec.endDate
                phase.focus = spec.focus
                phase.milestone = spec.milestone
                phase.milestoneMet = spec.milestoneMet
                phase.updatedAt = .now
            }
            do {
                try modelContext.save()
            } catch {
                return "Error saving plan: \(error.localizedDescription)"
            }
            let reason = (input["reason"] as? String).map { " (\($0))" } ?? ""
            lastActions.append("Updated season plan: \(changedNames.joined(separator: ", "))\(reason)")
            return "Updated phases: \(changedNames.joined(separator: ", ")). Phases stay back to back; neighbours moved to fit."
        }
    }

    enum PlanChangeResult {
        case success(([PhaseSpec], [String]))
        case failure(String)
    }

    /// Applies coach edits to a copy of the plan. Neighbours are moved to keep phases back to back; edits that
    /// would put phases out of order are rejected as a whole.
    static func applyPlanChanges(_ changes: [[String: Any]], to original: [PhaseSpec]) -> PlanChangeResult {
        var specs = original.sorted { $0.order < $1.order }
        var changedOrders: Set<Int> = []
        var names: [String] = []
        for change in changes {
            guard let name = change["phase"] as? String, let kind = PhaseKind.from(name: name),
                  let i = specs.firstIndex(where: { $0.kind == kind }) else { continue }
            let newStart = parseISODate(change["start_date"] as? String) ?? specs[i].startDate
            let newEnd = parseISODate(change["end_date"] as? String) ?? specs[i].endDate
            guard newStart <= newEnd else { return .failure("\(specs[i].name) would end before it starts.") }
            specs[i].startDate = newStart
            specs[i].endDate = newEnd
            if let focus = change["focus"] as? String, !focus.isEmpty { specs[i].focus = focus }
            if let milestone = change["milestone"] as? String, !milestone.isEmpty { specs[i].milestone = milestone }
            if let met = change["milestone_met"] as? Bool { specs[i].milestoneMet = met }
            changedOrders.insert(specs[i].order)
            names.append(specs[i].name)
        }
        let fixed = SeasonPlanner.makeContiguous(specs, changed: changedOrders)
        for (a, b) in zip(fixed, fixed.dropFirst()) where !(a.startDate <= a.endDate && a.endDate < b.startDate && b.startDate <= b.endDate) {
            return .failure("That would make \(a.name) and \(b.name) overlap or go out of order. Move both phases.")
        }
        return .success((fixed, names))
    }

    private func processCoachNoteTool(input: [String: Any], modelContext: ModelContext) -> String {
        guard let text = input["text"] as? String, !text.isEmpty else { return "Error: empty note" }
        let category = input["category"] as? String ?? "general"
        modelContext.insert(CoachNote(text: text, category: category))
        do {
            try modelContext.save()
        } catch {
            return "Error saving note: \(error.localizedDescription)"
        }
        lastActions.append("Saved a coach note: \(text)")
        return "Note saved."
    }

    func savePendingEnduranceTargets(modelContext: ModelContext) throws {
        guard !pendingEnduranceTargets.isEmpty else { return }
        for target in pendingEnduranceTargets {
            let weekNum = target.weekNumber
            let descriptor = FetchDescriptor<EnduranceTarget>(predicate: #Predicate { $0.weekNumber == weekNum })
            if let existing = try modelContext.fetch(descriptor).first {
                existing.targetDistance = target.targetDistance
                existing.setDate = target.setDate
                existing.coachNotes = target.coachNotes
            } else {
                modelContext.insert(target)
            }
        }
        pendingEnduranceTargets = []
        try modelContext.save()
    }

    // MARK: - Post-swim analysis

    func analyzeWorkout(session: SwimSession, recentSessions: [SwimSession], plannedWorkout: Workout? = nil) async throws -> WorkoutAnalysis? {
        let apiKey = APIKeyStore.apiKey
        guard !apiKey.isEmpty else { throw AnthropicError.missingAPIKey }

        isAnalyzing = true
        defer { isAnalyzing = false }

        let profile = ProfileStore.shared.profile
        let continuousMinutes = session.longestSingleSet.map { $0.duration / 60 }
        let restMinutes = session.detailedData.map { data in data.sets.dropLast().reduce(0) { $0 + $1.restAfter } / 60 }

        var details = "SWIM TO REVIEW\n"
        details += "Date: \(session.date.formatted(date: .abbreviated, time: .omitted))\n"
        details += "Distance: \(Int(session.distance)) yd in \(Int(session.duration)) min, felt \(session.difficulty)/10\n"
        details += "Longest continuous: \(Int(session.longestContinuousDistance)) yd"
        if let mins = continuousMinutes { details += " (\(String(format: "%.1f", mins)) min)" }
        details += "\n"
        if let rest = restMinutes { details += "Total rest between sets: \(String(format: "%.1f", rest)) min\n" }
        if let reason = StopReason.describe(session.stopReason) { details += "What made the athlete stop or rest: \(reason)\n" }
        if session.isOpenWaterSwim {
            details += "Open water swim"
            if let t = session.waterTemperatureF { details += ", water \(Int(t))°F" }
            details += "\n"
        }
        if !session.notes.isEmpty { details += "Athlete notes: \(session.notes)\n" }
        if let data = session.detailedData {
            details += "Sets from Apple Watch:\n"
            for (i, set) in data.sets.enumerated() {
                details += "  \(i + 1). \(Int(set.totalDistance)) yd \(set.strokeType), \(Int(set.totalDuration)) s, then \(Int(set.restAfter)) s rest"
                if let hr = set.averageHeartRate { details += ", HR \(hr)" }
                details += "\n"
            }
            if let swolf = data.averageSWOLF { details += "Average SWOLF (minor detail): \(Int(swolf))\n" }
            if let pace = data.averagePace { details += "Average pace: \(formatPace(pace))/100yd\n" }
        }

        if let w = plannedWorkout {
            details += "\nPLANNED WORKOUT: \(w.title) (\(w.focus), \(w.actualTotalDistance) yd, effort \(w.effortLevel))\n"
            for set in w.sets {
                details += "  - \(set.type): \(set.reps)x\(set.distance) yd, \(set.rest)s rest. \(set.instructions)\n"
            }
            if let short = w.shortVersion { details += "  Short version: \(short)\n" }
        } else {
            details += "\nNo planned workout was linked to this swim.\n"
        }

        let history = recentSessions.filter { $0.persistentModelID != session.persistentModelID }.prefix(5)
        if !history.isEmpty {
            details += "\nRECENT SWIMS:\n"
            for s in history {
                details += "  \(s.date.formatted(date: .abbreviated, time: .omitted)): \(Int(s.distance)) yd in \(Int(s.duration)) min, longest \(Int(s.longestContinuousDistance)) yd, felt \(s.difficulty)/10\n"
            }
        }

        details += """

        Score this swim mainly against the plan: was the planned workout (or its short version) done, how long was the \
        continuous swim, and how much rest was taken. Turning up and finishing matters more than speed. SWOLF is a minor \
        detail; mention it at most once. Season goal: \(profile.formattedGoal).

        Respond with ONLY a JSON object, no markdown:
        {"performanceScore": 7, "planCompletion": "completed", "planSummary": "One sentence comparing the swim with the plan.", "insights": ["...", "...", "..."], "recommendation": "One clear focus for the next swim.", "swolfTrend": "stable", "paceTrend": "consistent", "effortVsPerformance": "efficient"}

        Rules:
        - performanceScore: integer 1-10 for how well the swim served the plan
        - planCompletion: one of "completed", "partial", "short_version", "unplanned"
        - insights: 3-4 short, specific observations
        - swolfTrend: "improving", "declining" or "stable"; paceTrend: "faster", "slower" or "consistent"
        - effortVsPerformance: "efficient", "hard_but_slow" or "easy_cruise"
        """

        let body: [String: Any] = [
            "model": model,
            // The model thinks before it answers, and thinking counts toward this limit. 1024 left no room for the answer.
            "max_tokens": 8192,
            "output_config": ["format": ["type": "json_schema", "schema": Self.analysisSchema] as [String: Any]],
            "system": "You are a supportive swim coach reviewing one swim for an athlete training for \(profile.eventName). Respond only with valid JSON.",
            "messages": [["role": "user", "content": details]]
        ]

        let json = try await post(body, apiKey: apiKey)
        let stopReason = json["stop_reason"] as? String
        if stopReason == "max_tokens" {
            log.error("Analysis cut off at max_tokens")
            throw AnthropicError.apiError("The coach's analysis got cut off before it finished. Try again.")
        }
        if stopReason == "refusal" {
            log.error("Analysis refused")
            throw AnthropicError.apiError("The coach couldn't review this swim. Try again, or pick another model in Settings → Coach.")
        }
        let blocks = json["content"] as? [[String: Any]] ?? []
        let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        guard var analysis = Self.decodeAnalysis(from: text) else {
            log.error("Could not decode analysis (stop reason \(stopReason ?? "none", privacy: .public)): \(text.prefix(300), privacy: .public)")
            throw AnthropicError.parseError
        }
        analysis.continuousMinutes = continuousMinutes
        analysis.restMinutes = restMinutes
        if plannedWorkout == nil, analysis.planCompletion == nil { analysis.planCompletion = "unplanned" }
        return analysis
    }

    /// The API holds the answer to this shape. Must match `WorkoutAnalysis` (minus the fields the app computes).
    static let analysisSchema: [String: Any] = {
        func oneOf(_ values: String...) -> [String: Any] { ["type": "string", "enum": values] }
        let properties: [String: Any] = [
            "performanceScore": ["type": "integer"],
            "planCompletion": oneOf("completed", "partial", "short_version", "unplanned"),
            "planSummary": ["type": "string"],
            "insights": ["type": "array", "items": ["type": "string"]] as [String: Any],
            "recommendation": ["type": "string"],
            "swolfTrend": oneOf("improving", "declining", "stable"),
            "paceTrend": oneOf("faster", "slower", "consistent"),
            "effortVsPerformance": oneOf("efficient", "hard_but_slow", "easy_cruise")
        ]
        return ["type": "object", "properties": properties, "required": properties.keys.sorted(), "additionalProperties": false]
    }()

    static func decodeAnalysis(from text: String) -> WorkoutAnalysis? {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[start...end])
        }
        guard let data = cleaned.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(WorkoutAnalysis.self, from: data)
    }

    // MARK: - Accept / decline

    func acceptWorkouts(modelContext: ModelContext) throws {
        // Replace only not-yet-done workouts from this week on; missed ones from earlier weeks stay for planned-vs-done history.
        let weekStart = SeasonCalendar.weekStart(for: .now)
        let fetchDescriptor = FetchDescriptor<Workout>(predicate: #Predicate { !$0.isCompleted && $0.scheduledDate >= weekStart })
        for workout in try modelContext.fetch(fetchDescriptor) where !proposalAddsOnly && WeekPlanner.isReplacedByNewPlan(workout) {
            modelContext.delete(workout)
        }
        for workout in proposedWorkouts {
            modelContext.insert(workout)
        }
        try modelContext.save()
        proposedWorkouts = []
        workoutsUpdated = true
    }

    func declineWorkouts() {
        proposedWorkouts = []
    }
}


/// Rebuilds a Messages API response from server-sent events.
struct StreamAssembler {
    private var blocks: [[String: Any]] = []
    private var partialJSON: [Int: String] = [:]
    private var stopReason: String?
    private var finished = false

    mutating func consume(_ event: [String: Any]) throws {
        switch event["type"] as? String {
        case "content_block_start":
            guard let index = event["index"] as? Int, var block = event["content_block"] as? [String: Any] else { throw AnthropicError.parseError }
            while blocks.count <= index { blocks.append([:]) }
            if block["type"] as? String == "tool_use" { block["input"] = [String: Any](); partialJSON[index] = "" }
            if block["type"] as? String == "text", block["text"] == nil { block["text"] = "" }
            blocks[index] = block
        case "content_block_delta":
            guard let index = event["index"] as? Int, index < blocks.count, let delta = event["delta"] as? [String: Any] else { throw AnthropicError.parseError }
            switch delta["type"] as? String {
            case "text_delta":
                blocks[index]["text"] = ((blocks[index]["text"] as? String) ?? "") + ((delta["text"] as? String) ?? "")
            case "input_json_delta":
                partialJSON[index, default: ""] += (delta["partial_json"] as? String) ?? ""
            // Thinking blocks go back to the API unchanged with the tool results; without their signature it rejects them.
            // The thinking text itself is often empty, which is fine as long as the signature is there.
            case "thinking_delta":
                blocks[index]["thinking"] = ((blocks[index]["thinking"] as? String) ?? "") + ((delta["thinking"] as? String) ?? "")
            case "signature_delta":
                blocks[index]["signature"] = ((blocks[index]["signature"] as? String) ?? "") + ((delta["signature"] as? String) ?? "")
            default:
                break // other deltas are ignored
            }
        case "content_block_stop":
            guard let index = event["index"] as? Int, index < blocks.count else { throw AnthropicError.parseError }
            if let json = partialJSON[index] {
                if json.isEmpty {
                    blocks[index]["input"] = [String: Any]()
                } else if let data = json.data(using: .utf8), let input = try? JSONSerialization.jsonObject(with: data) {
                    blocks[index]["input"] = input
                } else {
                    // Unfinished input (e.g. cut off at max_tokens): keep the block empty and let stop_reason decide.
                    blocks[index]["input"] = [String: Any]()
                }
                partialJSON[index] = nil
            }
        case "message_delta":
            if let delta = event["delta"] as? [String: Any], let reason = delta["stop_reason"] as? String { stopReason = reason }
        case "message_stop":
            finished = true
        case "error":
            let message = ((event["error"] as? [String: Any])?["message"] as? String) ?? "stream error"
            if message.lowercased().contains("overloaded") {
                throw AnthropicError.apiError("The coach service is busy. Try again in a moment.")
            }
            throw AnthropicError.apiError("The coach stopped mid-answer. Try again.")
        default:
            break // message_start, ping
        }
    }

    /// The finished message, or nil if the stream ended early.
    var message: [String: Any]? {
        guard finished, partialJSON.isEmpty else { return nil }
        return ["content": blocks.filter { !$0.isEmpty }, "stop_reason": stopReason ?? "end_turn"]
    }

    /// Readable progress: plain text so far, or the reply card's headline and bullets parsed from partial JSON.
    var preview: String {
        let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        for (index, json) in partialJSON {
            guard index < blocks.count, blocks[index]["name"] as? String == "reply" else { continue }
            var parts: [String] = []
            if let h = Self.partialString(after: "headline", in: json) { parts.append(h) }
            parts.append(contentsOf: Self.partialArray(after: "bullets", in: json).map { "• " + $0 })
            return parts.joined(separator: "\n")
        }
        if let reply = blocks.first(where: { $0["name"] as? String == "reply" }), let input = reply["input"] as? [String: Any],
           let h = input["headline"] as? String {
            return h
        }
        return ""
    }

    /// Value of a (possibly unfinished) JSON string field.
    static func partialString(after key: String, in json: String) -> String? {
        guard let keyRange = json.range(of: "\"\(key)\"") else { return nil }
        let rest = json[keyRange.upperBound...]
        guard let quote = rest.firstIndex(of: "\"") , rest[..<quote].contains(":") else { return nil }
        var out = ""
        var escaped = false
        for ch in rest[rest.index(after: quote)...] {
            if escaped { out.append(ch == "n" ? "\n" : ch); escaped = false; continue }
            if ch == "\\" { escaped = true; continue }
            if ch == "\"" { break }
            out.append(ch)
        }
        return out
    }

    /// Strings of a (possibly unfinished) JSON string array field.
    static func partialArray(after key: String, in json: String) -> [String] {
        guard let keyRange = json.range(of: "\"\(key)\""), let open = json[keyRange.upperBound...].firstIndex(of: "[") else { return [] }
        var items: [String] = []
        var current: String?
        var escaped = false
        for ch in json[json.index(after: open)...] {
            if var c = current {
                if escaped { c.append(ch); escaped = false; current = c; continue }
                if ch == "\\" { escaped = true; continue }
                if ch == "\"" { items.append(c); current = nil; continue }
                c.append(ch); current = c
            } else {
                if ch == "]" { break }
                if ch == "\"" { current = "" }
            }
        }
        if let c = current, !c.isEmpty { items.append(c) }
        return items
    }
}
