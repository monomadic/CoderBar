import Foundation

@main
struct HistoryTests {
    static func main() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let codex = home.appendingPathComponent(".codex")
        let claude = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        for folder in [codex, claude] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let id = UUID().uuidString
        let index = """
        {"id":"\(id)","thread_name":"Old","updated_at":"2021-01-01T00:00:00Z"}
        broken
        {"id":"\(id)","thread_name":"Café search","updated_at":"2022-01-01T00:00:00.001Z"}
        """
        try index.write(to: codex.appendingPathComponent("session_index.jsonl"), atomically: true, encoding: .utf8)
        let record = """
        {"sessionId":"local_\(id)","title":"Search tests","cwd":"/src/Bar","isArchived":true,"createdAt":1700000000000}
        """
        try record.write(to: claude.appendingPathComponent("local_test.json"), atomically: true, encoding: .utf8)
        let entries = HistoryEntry.load(home: home)
        precondition(entries.map(\.app) == ["Claude", "Codex"])
        precondition(HistoryEntry.matches(entries, query: "bar TEST").map(\.app) == ["Claude"])
        precondition(HistoryEntry.matches(entries, query: "search cafe").map(\.app) == ["Codex"])
        precondition(HistoryEntry.matches(entries, query: "missing").isEmpty)
        precondition(HistoryEntry.matches(entries, query: "").count == 2)
        if CommandLine.arguments.contains("--local") {
            let start = Date()
            let local = HistoryEntry.load()
            print(Dictionary(grouping: local, by: \.app).mapValues(\.count), Date().timeIntervalSince(start))
            print("CoderBar matches", HistoryEntry.matches(local, query: "coderbar").count)
        }
        print("History tests passed")
    }
}
