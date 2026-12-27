import SwiftUI
import AppKit
import AVKit

struct LibraryView: View {
    @EnvironmentObject var lib: Library
    @State private var filter: LibraryFilter = .all
    @State private var query = ""
    @State private var newestFirst = true

    private var shown: [Recording] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let items = lib.items.filter { filter.matches($0) && (q.isEmpty || $0.title.lowercased().contains(q) || ($0.note ?? "").lowercased().contains(q)) }
        return newestFirst ? items : items.reversed()
    }

    var body: some View {
        NavigationSplitView {
            List(LibraryFilter.allCases, selection: $filter) { f in
                Label(f.rawValue, systemImage: f.icon).badge(lib.items.filter { f.matches($0) }.count).tag(f)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
            .safeAreaInset(edge: .bottom) { StorageBar() }
        } detail: {
            VStack(spacing: 0) {
                content
            }
            .navigationTitle(filter.rawValue)
            .searchable(text: $query, placement: .toolbar, prompt: "Search titles and notes")
            .toolbar {
                ToolbarItem { Button { newestFirst.toggle() } label: { Label(newestFirst ? "Newest first" : "Oldest first", systemImage: "arrow.up.arrow.down") }.help("Sort order") }
                ToolbarItem {
                    Button { Task { await RecorderController.shared.start() } } label: { Label("New recording", systemImage: "record.circle") }
                        .tint(.red).help("Start recording (⌘⇧R)")
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if lib.items.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "film.stack").font(.system(size: 44)).foregroundStyle(.secondary)
                Text("No recordings yet").font(.title3)
                Text("Press ⌘⇧R anywhere to start.").foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if shown.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 34)).foregroundStyle(.secondary)
                Text(query.isEmpty ? "Nothing here" : "No matches for “\(query)”").font(.title3)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(sections, id: \.0) { title, rows in
                        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                        ForEach(rows) { RecordingRow(rec: $0) }
                    }
                }.padding(16)
            }
        }
    }

    /// Rows grouped under Today / Yesterday / month headings, in the current sort order.
    private var sections: [(String, [Recording])] {
        let cal = Calendar.current
        func name(_ d: Date) -> String {
            if cal.isDateInToday(d) { return "TODAY" }
            if cal.isDateInYesterday(d) { return "YESTERDAY" }
            return d.formatted(.dateTime.month(.wide).year()).uppercased()
        }
        var out: [(String, [Recording])] = []
        for r in shown {
            let n = name(r.createdAt)
            if let i = out.firstIndex(where: { $0.0 == n }) { out[i].1.append(r) } else { out.append((n, [r])) }
        }
        return out
    }
}
