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

        func append(_ data: Data, to file: URL) throws {
            let writer = try FileHandle(forWritingTo: file)
            defer { try? writer.close() }
            try writer.seekToEnd()
            try writer.write(contentsOf: data)
        }

        func refresh(_ search: ConversationSearch, app: String, offset: Int) async {
            let updates = await search.prepare(entries)
            precondition(updates.map(\.app) == [app])
            let failures = await search.indexBatch(updates[...])
            let start = await search.lastReadOffset
            precondition(failures == 0 && start == UInt64(offset))
        }

        // Both original transcripts end with valid objects without newlines.
        let transcript = projects.appendingPathComponent("\(id).jsonl")
        let fruit = #"{"type":"user","message":{"role":"user","content":"Pêche"}}"#
        let bytes = Data((fruit + "\n").utf8)
        let split = bytes.firstIndex(of: 0xc3)! + 1
        try append(Data("\n".utf8) + bytes.prefix(split), to: transcript)
        await refresh(restarted, app: "Claude", offset: chat.split(separator: "\n")[0].utf8.count + 1)
        let incomplete = await restarted.search(entries, query: "peche")
        precondition(incomplete.isEmpty)
        try append(bytes.dropFirst(split), to: transcript)
        let resumed = ConversationSearch(directory: directory)
        await refresh(resumed, app: "Claude", offset: chat.utf8.count + 1)
        let combined = await resumed.search(entries, query: "peche marmalade oranges")
        precondition(combined.first?.excerpt?.contains("Pêche") == true)

        let newRow = messages.components(separatedBy: "\n")[0].replacingOccurrences(of: "Pineapple", with: "Kiwi")
        try append(Data(("\n" + newRow + "\n").utf8), to: rollout)
        await refresh(resumed, app: "Codex", offset: messages.utf8.count - messages.split(separator: "\n").last!.utf8.count)
        let across = await resumed.search(entries, query: "pineapple kiwi resume")
        precondition(across.map(\.app) == ["Codex"])

        // An in-place rewrite followed by growth must invalidate the old prefix.
        let writer = try FileHandle(forWritingTo: rollout)
        try writer.truncate(atOffset: 0)
        try writer.write(contentsOf: Data((String(repeating: "broken\n", count: 200) + newRow).utf8))
        try writer.close()
        await refresh(resumed, app: "Codex", offset: 0)
        let overwritten = await resumed.search(entries, query: "pineapple")
        precondition(overwritten.isEmpty)
        try (String(repeating: "broken\n", count: 300) + messages).write(to: rollout, atomically: true, encoding: .utf8)
        await refresh(resumed, app: "Codex", offset: 0)
        let replaced = await resumed.search(entries, query: "kiwi")
        precondition(replaced.isEmpty)
        let large = String(repeating: newRow + "\n", count: 10_000)
        try large.write(to: rollout, atomically: true, encoding: .utf8)
        await refresh(resumed, app: "Codex", offset: 0)
        try append(Data(messages.utf8), to: rollout)
        await refresh(resumed, app: "Codex", offset: large.utf8.count)
        let largeHits = await resumed.search(entries, query: "kiwi resume")
        precondition(largeHits.map(\.app) == ["Codex"])

        try "".write(to: rollout, atomically: true, encoding: .utf8)
        let changed = await resumed.prepare(entries)
        precondition(changed.map(\.app) == ["Codex"])
        let staleHits = await resumed.search(entries, query: "pineapple")
        precondition(staleHits.isEmpty)
        await refresh(resumed, app: "Codex", offset: 0)
        let emptyHits = await resumed.search(entries, query: "pineapple")
        precondition(emptyHits.isEmpty)
        _ = await resumed.prepare([])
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
