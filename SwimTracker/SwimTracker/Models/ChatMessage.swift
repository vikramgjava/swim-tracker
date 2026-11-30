import Foundation
import SwiftData

@Model
final class ChatMessage {
    var id: UUID
    var content: String
    var isUser: Bool
    var timestamp: Date
    // Coach timeline (all optional: added without a migration).
    var kindRaw: String?
    var statusRaw: String?
    var isArchived: Bool?
    var isRead: Bool?
    var errorText: String?
    var attempts: Int?
    var questionId: UUID?
    var proposalJSON: String?
    /// An answer in progress handed to the background session (AnthropicService.Run as JSON).
    var runJSON: String?

    init(content: String, isUser: Bool, timestamp: Date = .now) {
        self.id = UUID()
        self.content = content
        self.isUser = isUser
        self.timestamp = timestamp
    }
}
