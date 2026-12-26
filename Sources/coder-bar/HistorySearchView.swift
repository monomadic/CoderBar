import SwiftUI
import CoderBarKit

struct HistorySearchView: View {
    @ObservedObject var island: NotchViewModel
    @State private var entries: [HistoryEntry] = []
    @State private var results: [HistoryEntry] = []
    @State private var query = ""
    @State private var loading = true
    @State private var revision = 0
    @State private var remaining = 0
    @State private var unreadable = 0
    @State private var displayedQuery = ""
    @State private var failed = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("Search session history", text: $query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit {
                        if displayedQuery == query, results.indices.contains(island.searchSelection) {
                            open(results[island.searchSelection])
                        }
                    }
                if loading {
                    ProgressView().controlSize(.small)
                } else {
                    Text("\(results.count)").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(9)
            .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
            if remaining > 0 {
                ProgressView("Searching conversations · \(remaining) left", value: Double(entries.count - remaining),
                             total: Double(entries.count)).font(.caption).foregroundStyle(.secondary)
            } else if unreadable > 0 {
                Text("Couldn’t read \(unreadable) transcripts").font(.caption).foregroundStyle(.secondary)
            }
            if failed { Text("Couldn’t open this session.").foregroundStyle(.orange) }
            if !loading && results.isEmpty {
                Text(remaining > 0 ? "Searching…" : entries.isEmpty ? "No local history found" : "No matching sessions")
                    .foregroundStyle(.secondary)
                    .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(results) { item in
                                Button { open(item) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title.isEmpty ? "Untitled session" : item.title)
                                            .lineLimit(2)
                                        if let excerpt = item.excerpt {
                                            Text(excerpt).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                                        }
                                        HStack {
                                            Text(item.app)
                                            Text(item.project).lineLimit(1).truncationMode(.head)
                                            Spacer()
                                            Text(item.date, style: .date)
                                        }
                                        .font(.caption).foregroundStyle(.secondary)
                                    }
                                    .padding(8)
                                    .background(selectedID == item.id ? Color.accentColor.opacity(0.35) : .clear,
                                                in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .onChange(of: selectedID) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 14)
        .environment(\.colorScheme, .dark)
        .onAppear { focused = true }
        .task(id: "\(revision):\(query)") {
            if query != displayedQuery {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled else { return }
            let hits = await ConversationSearch.shared.search(entries, query: query)
            guard !Task.isCancelled else { return }
            let previous = displayedQuery == query && island.searchSelection > 0 ? selectedID : nil
            displayedQuery = query
            failed = false
            results = hits
            island.searchCount = hits.count
            island.searchSelection = previous.flatMap { id in hits.firstIndex { $0.id == id } } ?? 0
        }
        .task {
            let loaded = await Task.detached(priority: .userInitiated) { HistoryEntry.load() }.value
            guard !Task.isCancelled else { return }
            entries = loaded
            loading = false
            revision += 1
            let search = ConversationSearch.shared
            let pending = await search.prepare(loaded)
            remaining = pending.count
            var lastUpdate = Date()
            for i in stride(from: 0, to: pending.count, by: 4) {
                guard !Task.isCancelled else { return }
                let end = min(i + 4, pending.count)
                unreadable += await search.indexBatch(pending[i..<end])
                if Date().timeIntervalSince(lastUpdate) > 0.6 || end == pending.count {
                    remaining = pending.count - end
                    if !query.isEmpty { revision += 1 }
                    lastUpdate = Date()
                }
            }
        }
    }

    private var selectedID: URL? {
        results.indices.contains(island.searchSelection) ? results[island.searchSelection].id : nil
    }

    private func open(_ item: HistoryEntry) {
        failed = island.controller?.openHistory(item.id) != true
    }
}
