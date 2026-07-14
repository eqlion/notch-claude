import Foundation
import Combine

@MainActor
final class SessionMonitor: ObservableObject {
    @Published var sessions: [SessionInfo] = []
    @Published var codexUsage: CodexUsageLimits?

    private let statusDirs: [URL]
    private let claudeProjectsDir: URL
    private let codexSessionIndexURL: URL
    private let codexSessionsDir: URL
    private var fileMonitors: [DispatchSourceFileSystemObject] = []
    private var fallbackTimer: Timer?

    var needsAttentionCount: Int {
        sessions.filter(\.needsAttention).count
    }

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        statusDirs = [
            home.appendingPathComponent(".ai-watcher/sessions"),
            home.appendingPathComponent(".notch-claude/sessions"),
        ]
        claudeProjectsDir = home.appendingPathComponent(".claude/projects")
        codexSessionIndexURL = home.appendingPathComponent(".codex/session_index.jsonl")
        codexSessionsDir = home.appendingPathComponent(".codex/sessions")
        for statusDir in statusDirs {
            try? FileManager.default.createDirectory(at: statusDir, withIntermediateDirectories: true)
        }
    }

    func start() {
        refresh()
        startWatchingStatusDir()
        // Fallback timer to clean up stale sessions
        fallbackTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    func stop() {
        for monitor in fileMonitors {
            monitor.cancel()
        }
        fileMonitors = []
        fallbackTimer?.invalidate()
        fallbackTimer = nil
    }

    func dismiss(_ session: SessionInfo) {
        try? FileManager.default.removeItem(at: session.statusFile)
        refresh()
    }

    func dismissAll() {
        for session in sessions {
            try? FileManager.default.removeItem(at: session.statusFile)
        }
        refresh()
    }

    // MARK: - FSEvents on status directory

    private func startWatchingStatusDir() {
        for statusDir in statusDirs {
            let fd = open(statusDir.path, O_EVTONLY)
            guard fd >= 0 else { continue }

            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .delete, .rename, .extend],
                queue: .main
            )

            source.setEventHandler { [weak self] in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }

            source.setCancelHandler {
                close(fd)
            }

            source.resume()
            fileMonitors.append(source)
        }
    }

    // MARK: - Refresh

    private func refresh() {
        let hookStatuses = readHookStatuses()
        let now = Date()
        let runningAgents = runningAgentKinds()
        codexUsage = readLatestCodexUsage()

        var updated: [String: SessionInfo] = [:]

        for (hookStatus, statusFile) in hookStatuses {
            let agent = hookStatus.agent ?? .unknown
            let sid = "\(agent.rawValue)-\(hookStatus.sessionId)"
            let age = now.timeIntervalSince1970 - hookStatus.timestamp

            // Clean up stale files when the owning agent is not running,
            // or when the file is very old (>10 min).
            if !isAgentRunning(agent, runningAgents: runningAgents) || age > 600 {
                try? FileManager.default.removeItem(at: statusFile)
                continue
            }

            let cwd = hookStatus.cwd ?? ""
            updated[sid] = SessionInfo(
                id: sid,
                agent: agent,
                statusFile: statusFile,
                projectPath: cwd,
                projectName: cwd.isEmpty ? "unknown" : projectName(from: cwd),
                sessionSlug: nil,
                title: hookStatus.title,
                status: SessionStatus.from(hookStatus: hookStatus),
                statusDetail: hookStatus.message,
                lastUpdated: Date(timeIntervalSince1970: hookStatus.timestamp),
                isRunning: true
            )
        }

        // Enrich with transcript data (project name, slug, title) for sessions we're showing
        let claudeSessions = updated.values.filter { $0.agent == .claude || $0.agent == .unknown }
        let transcriptInfo = scanClaudeTranscripts(for: claudeSessions)
        for (id, meta) in transcriptInfo {
            if var session = updated[id] {
                if session.projectName == "unknown" || session.projectName.isEmpty {
                    session.projectName = meta.projectName
                }
                session.sessionSlug = meta.slug
                session.title = meta.title
                if session.projectPath.isEmpty {
                    session.projectPath = meta.cwd
                }
                updated[id] = session
            }
        }

        let codexSessions = updated.values.filter { $0.agent == .codex }
        let codexTitles = readCodexSessionTitles(for: codexSessions)
        for id in updated.keys {
            guard var session = updated[id],
                  session.agent == .codex,
                  let title = codexTitles[rawSessionId(from: session.id)] else {
                continue
            }
            session.title = title
            updated[id] = session
        }

        sessions = Array(updated.values)
            .sorted { a, b in
                if a.needsAttention != b.needsAttention {
                    return a.needsAttention
                }
                return a.lastUpdated > b.lastUpdated
            }
    }

    private func runningAgentKinds() -> Set<AgentKind> {
        var running = Set<AgentKind>()
        for agent in [AgentKind.claude, .codex] {
            if agent.processNames.contains(where: isProcessRunning)
                || agent.processPatterns.contains(where: isCommandLineRunning) {
                running.insert(agent)
            }
        }
        return running
    }

    private func isAgentRunning(_ agent: AgentKind, runningAgents: Set<AgentKind>) -> Bool {
        switch agent {
        case .claude, .codex:
            return runningAgents.contains(agent)
        case .unknown:
            return !runningAgents.isEmpty
        }
    }

    /// Check if a CLI process is running by exact executable name.
    private func isProcessRunning(_ processName: String) -> Bool {
        return pgrep(arguments: ["-x", processName])
    }

    /// Check a process by full command line. This catches npm/shell launchers
    /// whose exact process name may be `node` or a shell rather than `codex`.
    private func isCommandLineRunning(_ pattern: String) -> Bool {
        return pgrep(arguments: ["-f", pattern])
    }

    private func pgrep(arguments: [String]) -> Bool {
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = Pipe()
        try? process.run()
        process.waitUntilExit()
        return !pipe.fileHandleForReading.readDataToEndOfFile().isEmpty
    }

    // MARK: - Read hook status files

    private func readHookStatuses() -> [(HookStatus, URL)] {
        let fm = FileManager.default
        let decoder = JSONDecoder()
        var statuses: [(HookStatus, URL)] = []
        for statusDir in statusDirs {
            guard let files = try? fm.contentsOfDirectory(at: statusDir, includingPropertiesForKeys: nil) else {
                continue
            }
            for url in files {
                guard url.pathExtension == "json",
                      let data = try? Data(contentsOf: url),
                      let status = try? decoder.decode(HookStatus.self, from: data) else {
                    continue
                }
                statuses.append((status, url))
            }
        }
        return statuses
    }

    // MARK: - Transcript scanning (for project name + slug only, not status)

    struct TranscriptMeta {
        let cwd: String
        let slug: String?
        let title: String?
        let projectName: String
        let lastModified: Date
    }

    private func scanClaudeTranscripts(for sessions: [SessionInfo]) -> [String: TranscriptMeta] {
        var result: [String: TranscriptMeta] = [:]
        let fm = FileManager.default
        let sessionsByHookId = Dictionary(uniqueKeysWithValues: sessions.map { session in
            (rawSessionId(from: session.id), session.id)
        })

        guard let projectDirs = try? fm.contentsOfDirectory(
            at: claudeProjectsDir, includingPropertiesForKeys: nil
        ) else {
            return result
        }

        for projectDir in projectDirs {
            guard projectDir.hasDirectoryPath else { continue }

            var cachedTitles: [String: String]?

            for (hookId, sessionId) in sessionsByHookId where result[sessionId] == nil {
                let transcriptURL = projectDir.appendingPathComponent("\(hookId).jsonl")
                guard fm.fileExists(atPath: transcriptURL.path) else { continue }

                let modDate = (try? fm.attributesOfItem(atPath: transcriptURL.path)[.modificationDate] as? Date) ?? Date()
                let meta = readTranscriptMeta(at: transcriptURL, projectDirName: projectDir.lastPathComponent)

                var title = meta.title
                if title == nil {
                    if cachedTitles == nil {
                        cachedTitles = readSessionCacheTitles(at: projectDir.appendingPathComponent(".session_cache.json"))
                    }
                    title = cachedTitles?[hookId]
                }

                result[sessionId] = TranscriptMeta(
                    cwd: meta.cwd,
                    slug: meta.slug,
                    title: title,
                    projectName: meta.projectName,
                    lastModified: modDate
                )
            }
        }

        return result
    }

    private func readCodexSessionTitles(for sessions: [SessionInfo]) -> [String: String] {
        let activeIds = Set(sessions.map { rawSessionId(from: $0.id) })
        guard !activeIds.isEmpty else {
            return [:]
        }

        var titles: [String: String] = [:]
        readCodexSessionIndexTitles(into: &titles)

        let missingIds = activeIds.subtracting(titles.keys)
        guard !missingIds.isEmpty else {
            return titles
        }

        readCodexRolloutTitles(for: missingIds, into: &titles)
        return titles
    }

    private func readLatestCodexUsage() -> CodexUsageLimits? {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: codexSessionsDir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var newestFiles: [(URL, Date)] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else {
                continue
            }
            newestFiles.append((url, values.contentModificationDate ?? .distantPast))
        }

        for (url, _) in newestFiles.sorted(by: { $0.1 > $1.1 }).prefix(10) {
            if let limits = readCodexUsage(at: url) {
                return limits
            }
        }
        return nil
    }

    private func readCodexUsage(at url: URL) -> CodexUsageLimits? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let fileSize = handle.seekToEndOfFile()
        let tailSize: UInt64 = 131_072
        handle.seek(toFileOffset: fileSize > tailSize ? fileSize - tailSize : 0)
        guard let data = try? handle.readToEnd(),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }

        for line in text.components(separatedBy: "\n").reversed() where !line.isEmpty {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let payload = json["payload"] as? [String: Any],
                  payload["type"] as? String == "token_count",
                  let limits = payload["rate_limits"] as? [String: Any] else {
                continue
            }

            let windows = [limits["primary"], limits["secondary"]].compactMap(usageWindow)
            let usage = CodexUsageLimits(
                fiveHour: windows.first { $0.durationMinutes == 300 },
                weekly: windows.first { $0.durationMinutes == 10_080 }
            )
            if usage.fiveHour != nil || usage.weekly != nil {
                return usage
            }
        }
        return nil
    }

    private func usageWindow(from value: Any?) -> UsageWindow? {
        guard let json = value as? [String: Any],
              let usedPercent = json["used_percent"] as? Double,
              let resetsAt = json["resets_at"] as? Double,
              let durationMinutes = json["window_minutes"] as? Int else {
            return nil
        }
        return UsageWindow(
            usedPercent: usedPercent,
            resetsAt: Date(timeIntervalSince1970: resetsAt),
            durationMinutes: durationMinutes
        )
    }

    private func readCodexSessionIndexTitles(into titles: inout [String: String]) {
        guard let text = readUTF8File(at: codexSessionIndexURL) else {
            return
        }

        for line in text.components(separatedBy: "\n") where !line.isEmpty {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = json["id"] as? String,
                  let title = json["thread_name"] as? String,
                  !title.isEmpty else {
                continue
            }
            titles[id] = title
        }
    }

    private func readCodexRolloutTitles(for sessionIds: Set<String>, into titles: inout [String: String]) {
        guard let enumerator = FileManager.default.enumerator(
            at: codexSessionsDir,
            includingPropertiesForKeys: nil
        ) else {
            return
        }

        var missingIds = sessionIds
        for case let url as URL in enumerator {
            guard url.pathExtension == "jsonl" else { continue }

            let filename = url.lastPathComponent
            guard let sessionId = missingIds.first(where: { filename.contains($0) }) else {
                continue
            }

            if let title = readCodexRolloutTitle(at: url, sessionId: sessionId) {
                titles[sessionId] = title
                missingIds.remove(sessionId)
                if missingIds.isEmpty { return }
            }
        }
    }

    private func readCodexRolloutTitle(at url: URL, sessionId: String) -> String? {
        guard let text = readUTF8File(at: url) else {
            return nil
        }

        var title: String?
        var firstUserMessage: String?
        for line in text.components(separatedBy: "\n") where !line.isEmpty {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let payload = json["payload"] as? [String: Any] else {
                continue
            }

            if payload["type"] as? String == "thread_name_updated",
               payload["thread_id"] as? String == sessionId,
               let threadName = payload["thread_name"] as? String,
               !threadName.isEmpty {
                title = threadName
            }

            if firstUserMessage == nil,
               payload["type"] as? String == "message",
               payload["role"] as? String == "user",
               let message = titleFromCodexMessagePayload(payload) {
                firstUserMessage = message
            }
        }
        return title ?? firstUserMessage
    }

    private func titleFromCodexMessagePayload(_ payload: [String: Any]) -> String? {
        guard let content = payload["content"] as? [[String: Any]] else {
            return nil
        }

        let textItems = content.compactMap { $0["text"] as? String }
        if isCodexSyntheticMessage(textItems) {
            return nil
        }

        for item in content {
            guard (item["type"] as? String) == "input_text",
                  let text = item["text"] as? String else {
                continue
            }

            let title = normalizedCodexTitle(from: text)
            if !title.isEmpty {
                return title
            }
        }
        return nil
    }

    private func isCodexSyntheticMessage(_ textItems: [String]) -> Bool {
        textItems.contains { text in
            text.hasPrefix("The following is the Codex agent history whose request action you are assessing.")
                || text.contains(">>> APPROVAL REQUEST START")
        }
    }

    private func normalizedCodexTitle(from text: String) -> String {
        var isInsideCodexBlock = false
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                guard !line.isEmpty else { return false }

                if isCodexSyntheticTitleLine(line) {
                    return false
                }

                if line.hasPrefix("<environment_context")
                    || line.hasPrefix("<INSTRUCTIONS")
                    || line == ">>> TRANSCRIPT START"
                    || line == ">>> APPROVAL REQUEST START" {
                    isInsideCodexBlock = true
                    return false
                }

                if line.hasPrefix("</environment_context")
                    || line.hasPrefix("</INSTRUCTIONS")
                    || line == ">>> TRANSCRIPT END"
                    || line == ">>> APPROVAL REQUEST END" {
                    isInsideCodexBlock = false
                    return false
                }

                if isInsideCodexBlock {
                    return false
                }

                return true
            }

        let collapsed = lines.joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard collapsed.count > 90 else {
            return collapsed
        }
        return String(collapsed.prefix(87)).trimmingCharacters(in: .whitespacesAndNewlines) + "..."
    }

    private func isCodexSyntheticTitleLine(_ line: String) -> Bool {
        line.hasPrefix("# AGENTS.md instructions for ")
            || line.hasPrefix("The following is the Codex agent history whose request action you are assessing.")
            || line.hasPrefix("Reviewed Codex session id:")
            || line == "Some conversation entries were omitted."
            || line == "The Codex agent has requested the following action:"
            || line == "Assess the exact planned action below. Use read-only tool checks when local state matters."
            || line == "Planned action JSON:"
    }

    private func readUTF8File(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func rawSessionId(from displayId: String) -> String {
        guard let separator = displayId.firstIndex(of: "-") else {
            return displayId
        }
        return String(displayId[displayId.index(after: separator)...])
    }

    /// Reads `.session_cache.json` inside a project dir and returns sessionId → summary.
    private func readSessionCacheTitles(at url: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["entries"] as? [String: Any] else {
            return [:]
        }
        var out: [String: String] = [:]
        for (_, value) in entries {
            guard let entry = value as? [String: Any],
                  let session = entry["session"] as? [String: Any] else { continue }
            guard let sid = session["actual_session_id"] as? String,
                  let summary = session["summary"] as? String,
                  !summary.isEmpty else { continue }
            out[sid] = summary
        }
        return out
    }

    private func readTranscriptMeta(at url: URL, projectDirName: String) -> (cwd: String, slug: String?, title: String?, projectName: String) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return ("", nil, nil, projectDirFromPath(projectDirName))
        }
        defer { handle.closeFile() }

        var cwd = ""
        var slug: String?
        var title: String?

        // Read first ~64KB for cwd / early slug / early ai-title
        if let data = try? handle.read(upToCount: 65536) {
            let text = String(data: data, encoding: .utf8) ?? ""
            for line in text.components(separatedBy: "\n") {
                guard !line.isEmpty else { continue }
                if let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] {
                    if cwd.isEmpty, let c = json["cwd"] as? String { cwd = c }
                    if slug == nil, let s = json["slug"] as? String { slug = s }
                    if (json["type"] as? String) == "ai-title",
                       let t = json["aiTitle"] as? String, !t.isEmpty {
                        title = t
                    }
                }
            }
        }

        // Read tail for most-recent ai-title (Claude rewrites it as context shifts)
        // and as a fallback source for slug / "summary" entries.
        let fileSize = handle.seekToEndOfFile()
        let tailSize: UInt64 = 65536
        let offset = fileSize > tailSize ? fileSize - tailSize : 0
        handle.seek(toFileOffset: offset)
        if let data = try? handle.read(upToCount: Int(tailSize)) {
            let text = String(data: data, encoding: .utf8) ?? ""
            var tailTitle: String?
            for line in text.components(separatedBy: "\n").reversed() {
                guard !line.isEmpty else { continue }
                guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                if tailTitle == nil {
                    if (json["type"] as? String) == "ai-title",
                       let t = json["aiTitle"] as? String, !t.isEmpty {
                        tailTitle = t
                    } else if (json["type"] as? String) == "summary",
                              let s = json["summary"] as? String, !s.isEmpty {
                        tailTitle = s
                    }
                }
                if slug == nil, let s = json["slug"] as? String { slug = s }
                if tailTitle != nil && slug != nil { break }
            }
            if let t = tailTitle { title = t }
        }

        let name = cwd.isEmpty ? projectDirFromPath(projectDirName) : projectName(from: cwd)
        return (cwd, slug, title, name)
    }

    private func projectDirFromPath(_ dirName: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let prefix = home.replacingOccurrences(of: "/", with: "-")
        if dirName.hasPrefix(prefix + "-") {
            return String(dirName.dropFirst(prefix.count + 1))
        }
        if dirName.hasPrefix(prefix) {
            return String(dirName.dropFirst(prefix.count))
        }
        return dirName
    }

    private func projectName(from path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}
