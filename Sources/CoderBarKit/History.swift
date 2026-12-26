import Foundation
import SQLite3

public struct HistoryEntry: Identifiable, Sendable {
    public let id: URL
    public let title: String
    public let project: String
    public let date: Date
    public var app: String { id.scheme == "codex" ? "Codex" : "Claude" }
    var transcript: URL?
    public internal(set) var excerpt: String?
    let searchable: String

    init(link: URL, title: String, project: String, date: Date, prompt: String = "") {
        id = link
        self.title = title.isEmpty ? String(prompt.prefix(160)) : title
        self.project = project
        self.date = date
        searchable = Self.fold([title, project, prompt, link.scheme ?? ""].joined(separator: " "))
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    public static func matches(_ entries: [Self], query: String) -> [Self] {
        let words = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        return entries.filter { entry in words.allSatisfy { entry.searchable.contains($0) } }
    }

    public static func load(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Self] {
        var entries: [URL: Self] = [:]
        let codex = home.appendingPathComponent(".codex")
        let decoder = JSONDecoder()
        struct IndexRow: Decodable {
            let id, thread_name, updated_at: String
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions.insert(.withFractionalSeconds)
        let seconds = ISO8601DateFormatter()
        if let data = try? Data(contentsOf: codex.appendingPathComponent("session_index.jsonl")) {
            for line in data.split(separator: 10) {
                guard let row = try? decoder.decode(IndexRow.self, from: line),
                      let link = SessionDeepLink.codex(threadID: row.id) else { continue }
                let date = formatter.date(from: row.updated_at) ?? seconds.date(from: row.updated_at)
                entries[link] = Self(link: link, title: row.thread_name, project: "", date: date ?? .distantPast)
            }
        }
        for path in ["state_5.sqlite", "sqlite/state_5.sqlite"] {
            let file = codex.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { continue }
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            let sql = """
            SELECT id,title,cwd,updated_at,first_user_message FROM threads
            WHERE coalesce(thread_source,'user') IN ('user','chatgpt_handoff')
            AND source NOT LIKE '%subagent%'
            """
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { continue }
            func column(_ i: Int32) -> String {
                sqlite3_column_text(statement, i).map { String(cString: $0) } ?? ""
            }
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let link = SessionDeepLink.codex(threadID: column(0)) else { continue }
                let date = Date(timeIntervalSince1970: sqlite3_column_double(statement, 3))
                entries[link] = Self(link: link, title: entries[link]?.title ?? column(1),
                                     project: column(2), date: date, prompt: column(4))
            }
            break
        }
        let fm = FileManager.default
        for folder in ["sessions", "archived_sessions"] {
            guard let files = fm.enumerator(at: codex.appendingPathComponent(folder),
                                            includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in files {
                let plain = file.pathExtension == "zst" ? file.deletingPathExtension() : file
                guard plain.pathExtension == "jsonl",
                      let link = SessionDeepLink.codex(threadID: String(plain.deletingPathExtension().lastPathComponent.suffix(36))),
                      entries[link] != nil else { continue }
                if entries[link]?.transcript == nil || file == plain { entries[link]?.transcript = file }
            }
        }
        var transcripts: [String: URL] = [:]
        if let files = fm.enumerator(at: home.appendingPathComponent(".claude/projects"),
                                     includingPropertiesForKeys: nil) {
            for case let file as URL in files where file.pathExtension == "jsonl" {
                transcripts[file.deletingPathExtension().lastPathComponent] = file
            }
        }
        let support = home.appendingPathComponent("Library/Application Support/Claude")
        for name in ["claude-code-sessions", "local-agent-mode-sessions"] {
            guard let files = FileManager.default.enumerator(at: support.appendingPathComponent(name),
                includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for case let file as URL in files where file.pathExtension == "json" && file.lastPathComponent.hasPrefix("local_") {
                guard let record = try? decoder.decode(DesktopSessionDiscovery.ClaudeSessionRecord.self,
                                                       from: Data(contentsOf: file)),
                      let link = SessionDeepLink.claudeCode(sessionID: record.sessionId) else { continue }
                let time = record.lastActivityAt ?? record.createdAt ?? 0
                entries[link] = Self(link: link, title: record.title ?? "", project: record.cwd ?? "",
                                     date: Date(timeIntervalSince1970: Double(time) / 1000))
                entries[link]?.transcript = record.cliSessionId.flatMap { transcripts[$0] }
                    ?? transcripts[String(record.sessionId.dropFirst(6))]
            }
        }
        return entries.values.sorted { $0.date > $1.date }
    }
}
