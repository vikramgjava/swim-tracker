import Foundation
import UIKit
import OSLog

/// Sends one coach request so it can finish while the app is suspended or even after iOS ends it.
protocol CoachBackgroundSending: AnyObject {
    func send(body: [String: Any], apiKey: String, questionId: UUID) throws
    /// Questions with a request still in the background session.
    func inFlightQuestionIds() async -> Set<UUID>
}

/// A background URLSession: iOS performs the upload/download itself, then wakes (or relaunches) the app with the
/// response. Requests are plain (non-streaming) Messages API calls; the body is written to a file, as background
/// uploads require.
final class CoachBackgroundTransport: NSObject, CoachBackgroundSending, URLSessionDataDelegate, @unchecked Sendable {
    static let identifier = "com.vikramgjava.swimtracker.coach-background"
    static let shared = CoachBackgroundTransport()

    private let log = Logger(subsystem: "com.vikramgjava.swimtracker", category: "CoachBackground")
    private let lock = NSLock()
    private var buffers: [Int: Data] = [:]
    /// Set by the app delegate when iOS relaunches the app for this session; called once all events are delivered.
    var systemCompletionHandler: (() -> Void)?

    private(set) lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.timeoutIntervalForResource = 6 * 60 * 60 // keep waiting for a network for up to 6 hours
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    /// Reconnects to the session (on every launch) so finished requests are delivered.
    func reconnect() { _ = session }

    private var folder: URL {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("coach-background", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func send(body: [String: Any], apiKey: String, questionId: UUID) throws {
        var plain = body
        plain["stream"] = false
        let file = folder.appendingPathComponent("\(questionId.uuidString)-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: plain).write(to: file, options: .completeFileProtectionUntilFirstUserAuthentication)
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let task = session.uploadTask(with: request, fromFile: file)
        task.taskDescription = questionId.uuidString
        task.resume()
        log.info("Coach request handed to the background session")
    }

    func inFlightQuestionIds() async -> Set<UUID> {
        let tasks = await session.allTasks
        return Set(tasks.filter { $0.state == .running || $0.state == .suspended }.compactMap { $0.taskDescription.flatMap(UUID.init(uuidString:)) })
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); buffers[dataTask.taskIdentifier, default: Data()].append(data); lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); let data = buffers.removeValue(forKey: task.taskIdentifier); lock.unlock()
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        guard let id = task.taskDescription.flatMap(UUID.init(uuidString:)) else { return }
        // Remove the uploaded body file(s) for this question.
        if let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            for f in files where f.lastPathComponent.hasPrefix(id.uuidString) { try? FileManager.default.removeItem(at: f) }
        }
        Task { @MainActor in
            CoachConversation.shared.handleBackgroundResponse(questionId: id, status: status, data: data, error: error)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        // Called after every delegate message for the relaunch; let the main actor finish processing, then tell iOS.
        Task { @MainActor in
            self.systemCompletionHandler?()
            self.systemCompletionHandler = nil
        }
    }
}

/// Receives the background-session relaunch under the SwiftUI lifecycle.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == CoachBackgroundTransport.identifier else { completionHandler(); return }
        CoachBackgroundTransport.shared.systemCompletionHandler = completionHandler
        CoachBackgroundTransport.shared.reconnect()
    }
}
