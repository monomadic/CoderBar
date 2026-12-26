import SwiftUI
import CoderBarKit

struct HistorySearchView: View {
    @ObservedObject var island: NotchViewModel
    @State private var entries: [HistoryEntry] = []
    @State private var results: [HistoryEntry] = []
    @State private var query = ""
    @State private var loading = true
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
                        if results.indices.contains(island.searchSelection) {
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
            if failed { Text("Couldn’t open this session.").foregroundStyle(.orange) }
            if !loading && results.isEmpty {
                Text(entries.isEmpty ? "No local history found" : "No matching sessions")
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
        .onChange(of: query) { refresh() }
        .task {
            let loaded = await Task.detached(priority: .userInitiated) { HistoryEntry.load() }.value
            guard !Task.isCancelled else { return }
            entries = loaded
            loading = false
            refresh()
        }
    }

    private var selectedID: URL? {
        results.indices.contains(island.searchSelection) ? results[island.searchSelection].id : nil
    }

    private func refresh() {
        failed = false
        results = HistoryEntry.matches(entries, query: query)
        island.searchCount = results.count
        island.searchSelection = 0
    }

    private func open(_ item: HistoryEntry) {
        failed = island.controller?.openHistory(item.id) != true
    }
}
