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

    private struct Snapshot: Codable, Equatable {
        let inode: UInt64
        let created: Date?
        let date: Date
        let size: UInt64

        init?(_ file: URL) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
                  let number = attrs[.systemFileNumber] as? NSNumber,
                  let bytes = attrs[.size] as? NSNumber,
                  let modified = attrs[.modificationDate] as? Date else { return nil }
            inode = number.uint64Value
            created = attrs[.creationDate] as? Date
            date = modified
            size = bytes.uint64Value
        }

        func grew(from old: Snapshot) -> Bool {
            inode == old.inode && created == old.created && size > old.size
        }
    }

    // Every part ends at a message boundary, so a search word never spans parts.
    private struct Part: Codable {
        let compressed: Data
        let folded: Data

        init(_ text: String) throws {
            compressed = try (Data(text.utf8) as NSData).compressed(using: .lz4) as Data
            folded = Data(HistoryEntry.fold(text).utf8)
        }
    }

    private struct Document: Codable {
        let snapshot: Snapshot
        let offset: UInt64
        let signature: Data?
        var parts: [Part]
        // A valid final JSON object is searchable even before its newline arrives.
        let provisional: Bool
    }

    // Keep changed documents out of search until their append has been verified.
    private var bases: [URL: Document] = [:]
    private(set) var lastReadOffset: UInt64 = 0
    private var documents: [URL: Document] = [:]

    public func prepare(_ entries: [HistoryEntry]) -> [HistoryEntry] {
        let paths = Set(entries.compactMap(\.transcript))
        bases = bases.filter { paths.contains($0.key) }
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
            if documents[file] == nil, bases[file] == nil, let url = cacheURL(file),
               let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
                documents[file] = try? PropertyListDecoder().decode(Document.self, from: data)
            }
            let snapshot = Snapshot(file)
            if let doc = documents[file], doc.snapshot == snapshot { continue }
            let old = documents.removeValue(forKey: file) ?? bases[file]
            if let old, file.pathExtension != "zst", snapshot?.grew(from: old.snapshot) == true {
                bases[file] = old
            } else {
                bases[file] = nil
            }
            pending.append(entry)
        }
        return pending
    }

    public func index(_ entry: HistoryEntry) async -> Bool {
        guard let file = entry.transcript,
              let (doc, start) = await Self.document(entry, base: bases[file] ?? documents[file]),
              !Task.isCancelled, Snapshot(file) == doc.snapshot else { return false }
        lastReadOffset = start
        bases[file] = nil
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

    // Detect truncate-and-regrow on the same inode with bounded reads at both
    // ends of the previous file. Arbitrary middle edits are not append-only.
    private static func signature(_ handle: FileHandle, size: UInt64) throws -> Data {
        var sample = Data()
        for position: UInt64 in size > 512 ? [0, size - 512] : [0] {
            try handle.seek(toOffset: position)
            let count = Int(min(512, size - position))
            if count > 0 {
                guard let bytes = try handle.read(upToCount: count), bytes.count == count
                    else { throw CocoaError(.fileReadUnknown) }
                sample.append(bytes)
            }
        }
        return Data(SHA256.hash(data: sample))
    }

    private nonisolated static func document(_ entry: HistoryEntry, base: Document?) async -> (Document, UInt64)? {
        guard let file = entry.transcript, let snapshot = Snapshot(file) else { return nil }
        do {
            let input = file.pathExtension == "zst" ? nil : try FileHandle(forReadingFrom: file)
            defer { try? input?.close() }
            var parts = [Part]()
            var start: UInt64 = 0
            var digest: Data?
            if let input {
                if let base, snapshot.grew(from: base.snapshot), base.offset <= base.snapshot.size,
                   try signature(input, size: base.snapshot.size) == base.signature {
                    start = base.offset
                    parts = base.parts
                    if base.provisional { _ = parts.popLast() }
                }
                digest = try signature(input, size: snapshot.size)
                try input.seek(toOffset: start)
            }
            guard let result = read(file, input: input, codex: entry.id.scheme == "codex"),
                  input == nil || start + result.bytes == snapshot.size else { return nil }
            if !result.text.isEmpty { parts.append(try Part(result.text)) }
            if !result.tail.isEmpty { parts.append(try Part(result.tail)) }
            return (Document(snapshot: snapshot, offset: start + result.complete, signature: digest,
                             parts: parts, provisional: !result.tail.isEmpty), start)
        } catch { return nil }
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
                guard let doc,
                      let first = doc.parts.first(where: { $0.folded.range(of: missing[0].1) != nil }),
                      missing.dropFirst().allSatisfy({ term in
                          doc.parts.contains { $0.folded.range(of: term.1) != nil }
                      }) else { continue }
                entry.excerpt = autoreleasepool {
                    guard let data = try? (first.compressed as NSData).decompressed(using: .lz4) else { return nil }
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
    private static func read(_ file: URL, input: FileHandle?, codex: Bool)
        -> (text: String, tail: String, bytes: UInt64, complete: UInt64)? {
        let handle: FileHandle
        var process: Process?
        if let input {
            handle = input
        } else {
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
        }
        defer { if process != nil { try? handle.close() } }
        guard let stream = fdopen(dup(handle.fileDescriptor), "r") else { return nil }
        var line: UnsafeMutablePointer<CChar>?
        var capacity = 0
        defer { free(line); fclose(stream) }
        var text = ""
        var tail = ""
        var bytes: UInt64 = 0
        var complete: UInt64 = 0
        while true {
            let count = getline(&line, &capacity, stream)
            guard count > 0, let line else { break }
            bytes += UInt64(count)
            let terminated = line[count - 1] == 10 || input == nil
            if terminated { complete = bytes }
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
                    if terminated { text += part + "\n" }
                    else { tail += part + "\n" }
                }
            }
        }
        process?.waitUntilExit()
        guard ferror(stream) == 0, process == nil || process?.terminationStatus == 0 else { return nil }
        return (text, tail, bytes, complete)
    }
}
