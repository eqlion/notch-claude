import Foundation
import Combine

@MainActor
final class SessionMonitor: ObservableObject {
    @Published var sessions: [SessionInfo] = []

    private let statusDir: URL
    private let claudeProjectsDir: URL
    private var fileMonitor: DispatchSourceFileSystemObject?
    private var fallbackTimer: Timer?

    var needsAttentionCount: Int {
        sessions.filter(\.needsAttention).count
    }

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        statusDir = home.appendingPathComponent(".notch-claude/sessions")
        claudeProjectsDir = home.appendingPathComponent(".claude/projects")
        try? FileManager.default.createDirectory(at: statusDir, withIntermediateDirectories: true)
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
        fileMonitor?.cancel()
        fileMonitor = nil
        fallbackTimer?.invalidate()
        fallbackTimer = nil
    }

    func dismiss(_ session: SessionInfo) {
        let file = statusDir.appendingPathComponent("\(session.id).json")
        try? FileManager.default.removeItem(at: file)
        refresh()
    }

    func dismissAll() {
        for session in sessions {
            let file = statusDir.appendingPathComponent("\(session.id).json")
            try? FileManager.default.removeItem(at: file)
        }
        refresh()
    }

    // MARK: - FSEvents on status directory

    private func startWatchingStatusDir() {
        let fd = open(statusDir.path, O_EVTONLY)
        guard fd >= 0 else { return }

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
        fileMonitor = source
    }

    // MARK: - Refresh

    private func refresh() {
        let hookStatuses = readHookStatuses()
        let now = Date()
        let hasClaude = isClaudeRunning()

        var updated: [String: SessionInfo] = [:]

        for hookStatus in hookStatuses {
            let sid = hookStatus.sessionId
            let age = now.timeIntervalSince1970 - hookStatus.timestamp

            // Clean up stale files when no claude process is running
            // or file is very old (>10 min)
            if !hasClaude || age > 600 {
                let file = statusDir.appendingPathComponent("\(sid).json")
                try? FileManager.default.removeItem(at: file)
                continue
            }

            let cwd = hookStatus.cwd ?? ""
            updated[sid] = SessionInfo(
                id: sid,
                projectPath: cwd,
                projectName: cwd.isEmpty ? "unknown" : projectName(from: cwd),
                sessionSlug: nil,
                title: nil,
                status: SessionStatus.from(hookStatus: hookStatus),
                statusDetail: hookStatus.message,
                lastUpdated: Date(timeIntervalSince1970: hookStatus.timestamp),
                isRunning: true
            )
        }

        // Enrich with transcript data (project name, slug, title) for sessions we're showing
        let transcriptInfo = scanTranscripts(for: Set(updated.keys))
        for (sid, meta) in transcriptInfo {
            if var session = updated[sid] {
                if session.projectName == "unknown" || session.projectName.isEmpty {
                    session.projectName = meta.projectName
                }
                session.sessionSlug = meta.slug
                session.title = meta.title
                if session.projectPath.isEmpty {
                    session.projectPath = meta.cwd
                }
                updated[sid] = session
            }
        }

        sessions = Array(updated.values)
            .sorted { a, b in
                if a.needsAttention != b.needsAttention {
                    return a.needsAttention
                }
                return a.lastUpdated > b.lastUpdated
            }
    }

    /// Check if any `claude` CLI process is running (exact match, won't match NotchClaude etc.)
    private func isClaudeRunning() -> Bool {
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-x", "claude"]
        process.standardOutput = pipe
        process.standardError = Pipe()
        try? process.run()
        process.waitUntilExit()
        return !pipe.fileHandleForReading.readDataToEndOfFile().isEmpty
    }

    // MARK: - Read hook status files

    private func readHookStatuses() -> [HookStatus] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: statusDir, includingPropertiesForKeys: nil) else {
            return []
        }
        let decoder = JSONDecoder()
        return files.compactMap { url in
            guard url.pathExtension == "json",
                  let data = try? Data(contentsOf: url),
                  let status = try? decoder.decode(HookStatus.self, from: data) else {
                return nil
            }
            return status
        }
    }

    // MARK: - Transcript scanning (for project name + slug only, not status)

    struct TranscriptMeta {
        let cwd: String
        let slug: String?
        let title: String?
        let projectName: String
        let lastModified: Date
    }

    private func scanTranscripts(for sessionIds: Set<String>) -> [String: TranscriptMeta] {
        var result: [String: TranscriptMeta] = [:]
        let fm = FileManager.default

        guard let projectDirs = try? fm.contentsOfDirectory(
            at: claudeProjectsDir, includingPropertiesForKeys: nil
        ) else {
            return result
        }

        for projectDir in projectDirs {
            guard projectDir.hasDirectoryPath else { continue }

            var cachedTitles: [String: String]?

            for sid in sessionIds where result[sid] == nil {
                let transcriptURL = projectDir.appendingPathComponent("\(sid).jsonl")
                guard fm.fileExists(atPath: transcriptURL.path) else { continue }

                let modDate = (try? fm.attributesOfItem(atPath: transcriptURL.path)[.modificationDate] as? Date) ?? Date()
                let meta = readTranscriptMeta(at: transcriptURL, projectDirName: projectDir.lastPathComponent)

                var title = meta.title
                if title == nil {
                    if cachedTitles == nil {
                        cachedTitles = readSessionCacheTitles(at: projectDir.appendingPathComponent(".session_cache.json"))
                    }
                    title = cachedTitles?[sid]
                }

                result[sid] = TranscriptMeta(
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

        // Read tail for most-recent ai-title (claude rewrites it as context shifts)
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
