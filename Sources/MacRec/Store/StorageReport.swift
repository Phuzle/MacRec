import Foundation

/// What's stored where: this Mac, Google Drive, S3. The storage card in the library window and `GET /api/storage` both use it.
@MainActor
enum StorageReport {
    struct Local: Sendable { var usedBytes: Int64; var freeBytes: Int64; var count: Int }
    struct Drive: Sendable { var usedBytes: Int64; var limitBytes: Int64?; var appBytes: Int64; var appCount: Int }
    struct S3: Sendable { var usedBytes: Int64; var count: Int }

    /// Recordings' local files (the best file of each, as the library shows) and free space on the recordings volume.
    static func local() -> Local {
        let items = Library.shared.items.filter { $0.hasLocalFile }
        let used = items.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let free = (try? Paths.recordings.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
        return Local(usedBytes: used, freeBytes: free, count: items.count)
    }

    static func s3() async throws -> S3 {
        guard let c = try Pipeline.shared.makeUploader(.s3) as? S3Client else { throw UploadError.config("S3 isn't set up") }
        let u = try await c.usage(prefix: SettingsStore.shared.s.s3Prefix)
        return S3(usedBytes: u.bytes, count: u.count)
    }

    static func drive() async throws -> Drive {
        guard let d = try Pipeline.shared.makeUploader(.drive) as? DriveClient else { throw UploadError.config("Google Drive isn't set up") }
        let u = try await d.usage()
        return Drive(usedBytes: u.used, limitBytes: u.limit, appBytes: u.appBytes, appCount: u.appCount)
    }
}
