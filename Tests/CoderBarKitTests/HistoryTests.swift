import Foundation

@main
struct HistoryTests {
    static func main() async throws {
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
        let archived = codex.appendingPathComponent("archived_sessions")
        let projects = home.appendingPathComponent(".claude/projects/demo")
        for folder in [archived, projects] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let rollout = archived.appendingPathComponent("rollout-\(id).jsonl")
        let messages = """
        {"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Pineapple"}]}}
        broken
        {"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Later résumé"}]}}
        """
        try messages.write(to: rollout, atomically: true, encoding: .utf8)
        let chat = """
        {"type":"user","message":{"role":"user","content":"Oranges"}}
        {"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Marmalade"},{"type":"tool_use","text":"excluded"}]}}
        """
        try chat.write(to: projects.appendingPathComponent("\(id).jsonl"), atomically: true, encoding: .utf8)
        let entries = HistoryEntry.load(home: home)
        precondition(entries.map(\.app) == ["Claude", "Codex"])
        precondition(HistoryEntry.matches(entries, query: "bar TEST").map(\.app) == ["Claude"])
        precondition(HistoryEntry.matches(entries, query: "search cafe").map(\.app) == ["Codex"])
        precondition(HistoryEntry.matches(entries, query: "missing").isEmpty)
        precondition(HistoryEntry.matches(entries, query: "").count == 2)
        let directory = home.appendingPathComponent("cache")
        let engine = ConversationSearch(directory: directory)
        let pending = await engine.prepare(entries)
        precondition(pending.count == 2)
        for entry in pending {
            let indexed = await engine.index(entry)
            precondition(indexed)
        }
        let codexHits = await engine.search(entries, query: "pineapple resume")
        precondition(codexHits.count == 1 && codexHits.first?.excerpt?.contains("Pineapple") == true)
        let reply = await engine.search(entries, query: "cafe resume")
        precondition(reply.first?.excerpt?.contains("Later résumé") == true)
        let claudeHits = await engine.search(entries, query: "bar oranges marmalade")
        precondition(claudeHits.map(\.app) == ["Claude"])
        let excluded = await engine.search(entries, query: "excluded")
        precondition(excluded.isEmpty)
        let restarted = ConversationSearch(directory: directory)
        let cached = await restarted.prepare(entries)
        let restored = await restarted.search(entries, query: "cafe resume")
        precondition(restored.first?.excerpt?.contains("Later résumé") == true)
        precondition(cached.isEmpty)
        try "".write(to: rollout, atomically: true, encoding: .utf8)
        let changed = await restarted.prepare(entries)
        precondition(changed.map(\.app) == ["Codex"])
        let staleHits = await restarted.search(entries, query: "pineapple")
        precondition(staleHits.isEmpty)
        _ = await restarted.prepare([])
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        precondition(remaining.isEmpty)
        if CommandLine.arguments.contains("--local") {
            let start = Date()
            let local = HistoryEntry.load()
            print(Dictionary(grouping: local, by: \.app).mapValues(\.count), Date().timeIntervalSince(start))
            let cache = home.appendingPathComponent("benchmark")
            let search = ConversationSearch(directory: cache)
            let pending = await search.prepare(local)
            print("Transcripts", Dictionary(grouping: pending, by: \.app).mapValues(\.count))
            var failed = 0
            for i in stride(from: 0, to: pending.count, by: 4) {
                failed += await search.indexBatch(pending[i..<min(i + 4, pending.count)])
            }
            print("Indexed in", Date().timeIntervalSince(start), "failures", failed)
            let warm = ConversationSearch(directory: cache)
            let beforeRestart = Date()
            let updates = await warm.prepare(local)
            print("Restart", Date().timeIntervalSince(beforeRestart), "changed", updates.count)
            for q in ["coderbar", "history search", "the"] {
                let before = Date()
                let hits = await warm.search(local, query: q)
                print(q, hits.count, hits.filter { $0.excerpt != nil }.count, Date().timeIntervalSince(before))
            }
        }
        print("History tests passed")
    }
}
