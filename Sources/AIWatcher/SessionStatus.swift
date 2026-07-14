import Foundation

enum NotificationType: String, Codable {
    case permissionPrompt = "permission_prompt"
    case idlePrompt = "idle_prompt"
    case authSuccess = "auth_success"
    case elicitationDialog = "elicitation_dialog"
    case unknown

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = NotificationType(rawValue: value) ?? .unknown
    }
}

enum AgentKind: String, Codable, Equatable {
    case claude
    case codex
    case unknown

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = AgentKind(rawValue: value.lowercased()) ?? .unknown
    }

    var displayName: String {
        switch self {
        case .claude:
            return "Claude"
        case .codex:
            return "Codex"
        case .unknown:
            return "AI"
        }
    }

    var processNames: [String] {
        switch self {
        case .claude:
            return ["claude"]
        case .codex:
            return ["codex"]
        case .unknown:
            return ["claude", "codex"]
        }
    }

    var processPatterns: [String] {
        switch self {
        case .claude:
            return ["(^|/)claude([[:space:]]|$)"]
        case .codex:
            return ["(^|/)codex([[:space:]]|$)"]
        case .unknown:
            return ["(^|/)claude([[:space:]]|$)", "(^|/)codex([[:space:]]|$)"]
        }
    }
}

/// Status written by the hook script to ~/.ai-watcher/sessions/<agent>-<session_id>.json
struct HookStatus: Codable {
    let sessionId: String
    let agent: AgentKind?
    let cwd: String?
    let timestamp: Double
    let hookEventName: String?
    let status: String? // "idle", "working", "permission_prompt", "elicitation_dialog", etc.
    let notificationType: String?
    let message: String?
    let title: String?
    let toolName: String?

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case agent
        case cwd
        case timestamp
        case hookEventName = "hook_event_name"
        case status
        case notificationType = "notification_type"
        case message
        case title
        case toolName = "tool_name"
    }
}

struct SessionInfo: Identifiable, Equatable {
    let id: String
    var agent: AgentKind
    var statusFile: URL
    var projectPath: String
    var projectName: String
    var sessionSlug: String?
    var title: String?
    var status: SessionStatus
    var statusDetail: String?
    var lastUpdated: Date
    var isRunning: Bool

    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        if let slug = sessionSlug, !slug.isEmpty { return slug }
        return "session \(String(id.prefix(8)))"
    }

    var needsAttention: Bool {
        guard isRunning else { return false }
        switch status {
        case .permissionNeeded, .hasQuestion, .idle:
            return true
        default:
            return false
        }
    }

    var statusLabel: String {
        guard isRunning else { return "exited" }
        switch status {
        case .permissionNeeded:
            return "needs permission"
        case .hasQuestion:
            return "has a question"
        case .idle:
            return "waiting for input"
        case .working:
            if let detail = statusDetail {
                return detail
            }
            return "working"
        case .unknown:
            return "running"
        }
    }
}

enum SessionStatus: Equatable {
    case idle
    case working
    case permissionNeeded
    case hasQuestion
    case unknown

    static func from(hookStatus: HookStatus) -> SessionStatus {
        switch hookStatus.status {
        case "idle":
            return .idle
        case "working":
            return .working
        case "permission_prompt":
            return .permissionNeeded
        case "elicitation_dialog":
            return .hasQuestion
        case "idle_prompt":
            return .idle
        default:
            return .unknown
        }
    }
}

struct CodexUsageLimits: Equatable {
    let fiveHour: UsageWindow?
    let weekly: UsageWindow?
}

struct UsageWindow: Equatable {
    let usedPercent: Double
    let resetsAt: Date
    let durationMinutes: Int

    var remainingPercent: Double {
        max(0, 100 - usedPercent)
    }
}
