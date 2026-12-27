import SwiftUI
import CoderBarKit

struct HistorySearchView: View {
    @ObservedObject var island: NotchViewModel
    @ObservedObject private var history = HistoryCatalog.shared
    @State private var results: [HistoryEntry] = []
    @State private var query = ""
    @State private var displayedQuery = ""
    @State private var failed = false

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass")
                HistoryQueryField(text: $query) {
                    if displayedQuery == query, results.indices.contains(island.searchSelection) {
                        open(results[island.searchSelection])
                    }
                }
                if history.loading {
                    ProgressView().controlSize(.small)
                } else {
                    Text("\(results.count)").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(9)
            .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
            if history.remaining > 0 {
                ProgressView("Searching conversations · \(history.remaining) left", value: Double(history.entries.count - history.remaining),
                             total: Double(history.entries.count)).font(.caption).foregroundStyle(.secondary)
            } else if history.unreadable > 0 {
                Text("Couldn’t read \(history.unreadable) transcripts").font(.caption).foregroundStyle(.secondary)
            }
            if history.persistenceFailed {
                Text("Couldn’t save the search index").font(.caption).foregroundStyle(.orange)
            }
            if failed { Text("Couldn’t open this session.").foregroundStyle(.orange) }
            if !history.loading && results.isEmpty {
                Text(history.remaining > 0 ? "Searching…" : history.entries.isEmpty ? "No local history found" : "No matching sessions")
                    .foregroundStyle(.secondary)
                    .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(results) { item in
                                let selected = selectedID == item.id
                                Button { open(item) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title.isEmpty ? "Untitled session" : item.title)
                                            .lineLimit(2)
                                        if let excerpt = item.excerpt {
                                            Text(excerpt).font(.callout).foregroundStyle(selected ? Color.white : .secondary).lineLimit(3)
                                        }
                                        HStack {
                                            Text(item.app)
                                            Text(item.project).lineLimit(1).truncationMode(.head)
                                            Spacer()
                                            Text(item.date, style: .date)
                                        }
                                        .font(.caption).foregroundStyle(selected ? Color.white : .secondary)
                                    }
                                    .foregroundStyle(selected ? Color.white : .primary)
                                    .padding(8)
                                    .background(selected ? Color(red: 0.05, green: 0.35, blue: 0.79) : .clear,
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
        .task(id: "\(history.revision):\(query)") {
            if query != displayedQuery {
                try? await Task.sleep(for: .milliseconds(35))
            }
            guard !Task.isCancelled else { return }
            let hits = await ConversationSearch.shared.search(history.entries, query: query)
            guard !Task.isCancelled else { return }
            let previous = displayedQuery == query && island.searchSelection > 0 ? selectedID : nil
            displayedQuery = query
            failed = false
            results = hits
            island.searchCount = hits.count
            island.searchSelection = previous.flatMap { id in hits.firstIndex { $0.id == id } } ?? 0
        }
    }

    private var selectedID: URL? {
        results.indices.contains(island.searchSelection) ? results[island.searchSelection].id : nil
    }

    private func open(_ item: HistoryEntry) {
        failed = island.controller?.openHistory(item.id) != true
    }
}

// Wait until the native field belongs to the panel before requesting the field
// editor. A SwiftUI focus request during expansion can land on the header button.
private struct HistoryQueryField: NSViewRepresentable {
    @Binding var text: String
    var submit: () -> Void

    final class Field: NSTextField, NSTextFieldDelegate {
        var owner: HistoryQueryField?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                window.makeFirstResponder(self)
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            owner?.text = stringValue
        }

        func control(_ control: NSControl, textView: NSTextView,
                     doCommandBy command: Selector) -> Bool {
            guard command == #selector(NSResponder.insertNewline(_:)) else { return false }
            owner?.submit()
            return true
        }
    }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.placeholderString = "Search session history"
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = field
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        field.owner = self
        if field.stringValue != text { field.stringValue = text }
    }
}
