import CoderBarKit
import SwiftUI

@MainActor
final class HistoryCatalog: ObservableObject {
    static let shared = HistoryCatalog()
    @Published private(set) var entries: [HistoryEntry] = []
    @Published private(set) var loading = true
    @Published private(set) var remaining = 0
    @Published private(set) var unreadable = 0
    @Published private(set) var persistenceFailed = false
    @Published private(set) var revision = 0

    func start() {
        Task(priority: .utility) {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func refresh() async {
        let search = ConversationSearch.shared
        let loaded = await Task.detached(priority: .utility) { HistoryEntry.load() }.value
        let pending = await search.prepare(loaded)
        entries = loaded
        loading = false
        remaining = pending.count
        unreadable = 0
        revision += 1
        var lastUpdate = Date()
        for i in stride(from: 0, to: pending.count, by: 4) {
            let end = min(i + 4, pending.count)
            unreadable += await search.indexBatch(pending[i..<end])
            if Date().timeIntervalSince(lastUpdate) > 0.6 || end == pending.count {
                remaining = pending.count - end
                revision += 1
                lastUpdate = Date()
            }
        }
        persistenceFailed = await search.persistenceFailed
    }
}
