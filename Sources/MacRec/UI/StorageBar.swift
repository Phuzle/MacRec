import SwiftUI

/// What's stored where: this Mac, Google Drive, S3. Remote numbers are fetched on demand and cached for the session.
@MainActor
final class StorageStats: ObservableObject {
    static let shared = StorageStats()
    struct Remote { var text: String; var fraction: Double?; var error: Bool = false; var detail: String? = nil }
    @Published var localFree: Int64 = 0
    @Published var localUsed: Int64 = 0
    @Published var drive: Remote?
    @Published var s3: Remote?
    @Published var updated: Date?
    @Published var loading = false

    static func fmt(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    func refresh() {
        guard !loading else { return }
        loading = true
        let s = SettingsStore.shared.s
        let l = StorageReport.local()
        localUsed = l.usedBytes; localFree = l.freeBytes
        if !s.driveOn { drive = nil }
        if !s.s3On { s3 = nil }
        Task {
            defer { loading = false; updated = Date() }
            if s.s3On {
                do {
                    let u = try await StorageReport.s3()
                    s3 = Remote(text: Self.fmt(u.usedBytes), fraction: nil, detail: "\(u.count) file\(u.count == 1 ? "" : "s")")
                } catch { s3 = Remote(text: error.localizedDescription, fraction: nil, error: true) }
            }
            if s.driveOn {
                do {
                    let u = try await StorageReport.drive()
                    let of = u.limitBytes.map { " of \(Self.fmt($0))" } ?? ""
                    drive = Remote(text: Self.fmt(u.appBytes), fraction: u.limitBytes.map { $0 > 0 ? Double(u.usedBytes) / Double($0) : 0 },
                                   detail: "\(u.appCount) file\(u.appCount == 1 ? "" : "s") · account \(Self.fmt(u.usedBytes))\(of) used")
                } catch { drive = Remote(text: error.localizedDescription, fraction: nil, error: true) }
            }
        }
    }
}

/// Sidebar card: this Mac, Google Drive, S3.
struct StorageBar: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var store: SettingsStore
    @ObservedObject private var st = StorageStats.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("STORAGE").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if store.s.hasUploadTarget {
                    Button { st.refresh() } label: {
                        if st.loading { ProgressView().controlSize(.mini) } else { Image(systemName: "arrow.clockwise") }
                    }.buttonStyle(.borderless).help(st.updated.map { "Refreshed \($0.formatted(.relative(presentation: .named)))" } ?? "Refresh storage")
                }
            }
            cell("laptopcomputer", "This Mac", "\(StorageStats.fmt(st.localFree)) free", "Recordings use \(StorageStats.fmt(st.localUsed))",
                 st.localFree > 0 ? Double(st.localUsed) / Double(st.localUsed + st.localFree) : nil, false)
            if store.s.driveOn { cell("externaldrive.badge.icloud", "Google Drive", st.drive?.text ?? "Checking…", st.drive?.detail, st.drive?.fraction, st.drive?.error ?? false) }
            if store.s.s3On { cell("shippingbox", "S3 · \(store.s.s3Bucket)", st.s3?.text ?? "Checking…", st.s3?.detail, st.s3?.fraction, st.s3?.error ?? false) }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
        .padding(10)
        .task { st.refresh() }
        .onChange(of: lib.items.count) { _, _ in st.refresh() }
        .onChange(of: store.s.driveOn) { _, _ in st.refresh() }
        .onChange(of: store.s.s3On) { _, _ in st.refresh() }
    }

    private func cell(_ icon: String, _ title: String, _ value: String, _ detail: String?, _ fraction: Double?, _ error: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack { Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary).lineLimit(1); Spacer(minLength: 4) }
            Text(value).font(.caption.weight(.medium)).foregroundStyle(error ? Color.red : Color.primary).lineLimit(3)
            if let f = fraction { ProgressView(value: min(max(f, 0), 1)) }
            if let d = detail { Text(d).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
        }
    }
}
