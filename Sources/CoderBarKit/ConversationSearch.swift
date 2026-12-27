import Foundation

import CryptoKit
public actor ConversationSearch {
    public static let shared = ConversationSearch(directory: FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("dev.coderbar.app/History-v1", isDirectory: true))
    private let directory: URL?
    public private(set) var persistenceFailed = false

    public init(directory: URL? = nil) {
        self.directory = directory
        if let directory {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch { persistenceFailed = true }
        }
    }

    private func cacheURL(_ file: URL) -> URL? {
        guard let directory else { return nil }
        let hash = SHA256.hash(data: Data(file.path.utf8))
        return directory.appendingPathComponent(hash.map { String(format: "%02x", $0) }.joined() + ".idx")
    }

    private struct Document: Codable {
        let date: Date
        let size: Int
        let compressed: Data
        let folded: Data
    }
    private var documents: [URL: Document] = [:]

    public func prepare(_ entries: [HistoryEntry]) -> [HistoryEntry] {
        let paths = Set(entries.compactMap(\.transcript))
        documents = documents.filter { paths.contains($0.key) }
        if let directory, let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            let keep = Set(paths.compactMap { cacheURL($0)?.lastPathComponent })
            for name in files where name.hasSuffix(".idx") && !keep.contains(name) {
                do { try FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
                catch { persistenceFailed = true }
            }
        }
        var pending: [HistoryEntry] = []
        for entry in entries {
            guard let file = entry.transcript else { continue }
            if documents[file] == nil, let url = cacheURL(file),
               let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
                documents[file] = try? PropertyListDecoder().decode(Document.self, from: data)
            }
            guard let doc = documents[file],
                  let values = try? URL(fileURLWithPath: file.path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  doc.date == values.contentModificationDate, doc.size == values.fileSize else {
                documents[file] = nil
                pending.append(entry)
                continue
            }
        }
        return pending
    }

    public func index(_ entry: HistoryEntry) async -> Bool {
        guard let file = entry.transcript, let doc = await Self.document(entry) else { return false }
        documents[file] = doc
        if let url = cacheURL(file) {
            do {
                let data = try PropertyListEncoder().encode(doc)
                try data.write(to: url, options: .atomic)
            } catch { persistenceFailed = true }
        }
        return true
    }

    // Limit simultaneous decompression processes and leave the actor free for queries.
    public func indexBatch(_ entries: ArraySlice<HistoryEntry>) async -> Int {
        await withTaskGroup(of: Bool.self) { group in
            for entry in entries {
                group.addTask(priority: .utility) { await self.index(entry) }
            }
            var failures = 0
            for await ok in group where !ok { failures += 1 }
            return failures
        }
    }

    private nonisolated static func document(_ entry: HistoryEntry) async -> Document? {
        guard let file = entry.transcript,
              let values = try? URL(fileURLWithPath: file.path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = values.contentModificationDate, let size = values.fileSize,
              let text = Self.read(file, codex: entry.id.scheme == "codex") else { return nil }
        return autoreleasepool {
            guard let compressed = try? (Data(text.utf8) as NSData).compressed(using: .lz4) else { return nil }
            return Document(date: date, size: size, compressed: compressed as Data,
                            folded: Data(HistoryEntry.fold(text).utf8))
        }
    }

    public func search(_ entries: [HistoryEntry], query: String) -> [HistoryEntry] {
        let words = HistoryEntry.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        if words.isEmpty { return entries }
        let terms = words.map { ($0, Data($0.utf8)) }
        var results = [HistoryEntry]()
        for var entry in entries {
            if Task.isCancelled { return [] }
            let doc = entry.transcript.flatMap { documents[$0] }
            let missing = terms.filter { !entry.searchable.contains($0.0) }
            if !missing.isEmpty {
                guard let doc, missing.allSatisfy({ doc.folded.range(of: $0.1) != nil }) else { continue }
                entry.excerpt = autoreleasepool {
                    guard let data = try? (doc.compressed as NSData).decompressed(using: .lz4) else { return nil }
                    return Self.excerpt(String(decoding: data as Data, as: UTF8.self), word: missing[0].0)
                }
            }
            results.append(entry)
        }
        return results
    }

    private static func excerpt(_ text: String, word: String) -> String? {
        guard let hit = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let start = text.index(hit.lowerBound, offsetBy: -45, limitedBy: text.startIndex) ?? text.startIndex
        return (start == text.startIndex ? "" : "…") + text[start...].prefix(170)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // Stream JSONL so even very large transcripts only need one line buffered.
    private static func read(_ file: URL, codex: Bool) -> String? {
        let handle: FileHandle
        var process: Process?
        if file.pathExtension == "zst" {
            guard let binary = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"]
                .first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
            let child = Process()
            let pipe = Pipe()
            child.executableURL = URL(fileURLWithPath: binary)
            child.arguments = ["-dcq", "--", file.path]
            child.standardOutput = pipe
            child.standardError = FileHandle.nullDevice
            do { try child.run() } catch { return nil }
            process = child
            handle = pipe.fileHandleForReading
        } else {
            guard let input = try? FileHandle(forReadingFrom: file) else { return nil }
            handle = input
        }
        defer { try? handle.close() }
        guard let stream = fdopen(dup(handle.fileDescriptor), "r") else { return nil }
        var line: UnsafeMutablePointer<CChar>?
        var capacity = 0
        defer { free(line); fclose(stream) }
        var text = ""
        while true {
            let count = getline(&line, &capacity, stream)
            guard count > 0, let line else { break }
            if Task.isCancelled { process?.terminate(); return nil }
            if codex {
                guard strstr(line, "\"response_item\"") != nil, strstr(line, "\"message\"") != nil else { continue }
            } else if strstr(line, "\"message\"") == nil { continue }
            autoreleasepool {
                let data = Data(bytesNoCopy: line, count: count, deallocator: .none)
                guard let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let message = row[codex ? "payload" : "message"] as? [String: Any],
                      let role = message["role"] as? String, role == "user" || role == "assistant" else { return }
                if codex {
                    guard row["type"] as? String == "response_item", message["type"] as? String == "message" else { return }
                } else {
                    guard row["type"] as? String == role, row["isMeta"] as? Bool != true else { return }
                }
                let blocks = message["content"] as? [[String: Any]] ?? []
                let parts = (message["content"] as? String).map { [$0] } ?? blocks.compactMap { block -> String? in
                    guard let type = block["type"] as? String, ["text", "input_text", "output_text"].contains(type) else { return nil }
                    return block["text"] as? String
                }
                for part in parts {
                    if role == "user" && (part.hasPrefix("<environment_context>") || part.hasPrefix("# AGENTS.md instructions")
                        || part.hasPrefix("<turn_aborted>") || part.hasPrefix("<subagent_notification>")) { continue }
                    text += part + "\n"
                }
            }
        }
        process?.waitUntilExit()
        guard ferror(stream) == 0, process == nil || process?.terminationStatus == 0 else { return nil }
        return text
    }
}
