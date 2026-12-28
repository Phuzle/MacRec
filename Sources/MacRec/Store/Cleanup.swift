import Foundation

/// "Free up space": what can go, biggest first, and deleting only what the user picked. Nothing here runs on its own.
/// The offer reads only files, so it runs off the main actor (a large library means many stats and folder walks).
/// Deleting stays on the main actor: its checks (never the last copy, never while busy) and the library update
/// must happen together, and it only touches what was picked.
enum Cleanup {
    struct Item: Equatable, Sendable { var id: UUID; var title: String; var bytes: Int64; var createdAt: Date }
    struct Offer: Equatable, Sendable {
        /// Uploaded recordings still on this Mac: their local files can go, and they play from the cloud.
        var uploaded: [Item]
        /// Raw captures of recordings that have an export: the export stays.
        var raws: [Item]
        /// Recordings on this Mac that also have a Google Drive copy: the Drive copy can go to make room in Drive.
        var driveCopies: [Item] = []
        /// Work files a finished or failed job left behind.
        var tempBytes: Int64
        var tempCount: Int
    }

    /// Files the export, the subtitles and the transcript write while they run, and remove when they finish.
    static func isTemp(_ name: String) -> Bool {
        let fixed: Set = ["zoomed.mov", "mic.f32", "ref.f32", "mic_aec.f32"]
        return fixed.contains(name) || name.contains(".partial.") || (name.hasPrefix("transcribe-") && name.hasSuffix(".wav"))
    }

    static func size(_ url: URL) -> Int64 {
        (try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize).flatMap { $0 }.map(Int64.init) ?? 0
    }

    /// The work files of a recording: loose ones, and the live export's pieces (`live/`).
    static func tempFiles(_ r: Recording) -> [URL] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: r.dir.path)) ?? []
        return names.filter { isTemp($0) || $0 == "live" }.map { r.dir.appendingPathComponent($0) }
    }

    static func offer(_ items: [Recording], busy: (UUID) -> Bool) -> Offer {
        let free = items.filter { !busy($0.id) }
        let uploaded = free.filter { $0.status == .uploaded && $0.links?.isEmpty == false && $0.hasLocalFile }
            .map { r in Item(id: r.id, title: r.title, bytes: (r.processedURL.map(size) ?? 0) + size(r.rawURL), createdAt: r.createdAt) }
        let raws = free.filter { $0.hasFinalFile && $0.hasRawFile }
            .map { Item(id: $0.id, title: $0.title, bytes: size($0.rawURL), createdAt: $0.createdAt) }
        let temp = free.flatMap(tempFiles)
        let drive = free.filter { canDeleteDriveCopy($0) }
            .map { Item(id: $0.id, title: $0.title, bytes: size($0.bestURL), createdAt: $0.createdAt) }
        return Offer(uploaded: uploaded.sorted { $0.bytes > $1.bytes }, raws: raws.sorted { $0.bytes > $1.bytes },
                     driveCopies: drive.sorted { $0.bytes > $1.bytes },
                     tempBytes: temp.reduce(0) { $0 + DiskSpace.folderBytesOrFile($1) }, tempCount: temp.count)
    }

    /// Raw captures that "Delete raw captures after N days" removes: recorded at least `days` ago, with a finished
    /// export on this Mac, and nothing running for them.
    static func expiredRaws(_ items: [Recording], days: Int, now: Date, busy: (UUID) -> Bool) -> [UUID] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return items.filter { $0.createdAt <= cutoff && $0.hasFinalFile && $0.hasRawFile && !busy($0.id) }.map(\.id)
    }

    /// Only a Drive copy of a recording that's still on this Mac, with the id to delete it by: never the last copy.
    static func canDeleteDriveCopy(_ r: Recording) -> Bool {
        r.links?["drive"] != nil && r.remoteKeys?["drive"] != nil && r.hasLocalFile && !r.isCloudOnly
    }

    enum Failure: Error, LocalizedError {
        case notFound(String), busy(String), notAllowed(String)
        var errorDescription: String? {
            switch self {
            case .notFound(let t): return "“\(t)” isn't in the library."
            case .busy(let t): return "Something is still running for “\(t)”."
            case .notAllowed(let m): return m
            }
        }
    }

    /// Deletes what was picked and returns the bytes freed. Each pick is checked again: only uploaded recordings
    /// lose their local copy, only recordings with an export lose their raw capture.
    @MainActor
    static func run(deleteLocal: [UUID], deleteRaw: [UUID], temp: Bool, lib: Library, busy: (UUID) -> Bool) throws -> Int64 {
        let fm = FileManager.default
        func rec(_ id: UUID) throws -> Recording {
            guard let r = lib.get(id) else { throw Failure.notFound(id.apiID) }
            if busy(id) { throw Failure.busy(r.title) }
            return r
        }
        let locals = try deleteLocal.map(rec), raws = try deleteRaw.map(rec)
        for r in locals where !(r.status == .uploaded && r.links?.isEmpty == false) {
            throw Failure.notAllowed("“\(r.title)” isn't uploaded, so its local copy stays.")
        }
        for r in raws where !r.hasFinalFile {
            throw Failure.notAllowed("“\(r.title)” has no export, so its raw capture stays.")
        }
        var freed: Int64 = 0
        for r in locals {
            for u in [r.processedURL, r.rawURL].compactMap({ $0 }) where fm.fileExists(atPath: u.path) {
                let n = size(u)
                if (try? fm.removeItem(at: u)) != nil { freed += n }
            }
            lib.update(r.id) { $0.localDeleted = true }
        }
        for r in raws where fm.fileExists(atPath: r.rawURL.path) {
            // The cursor track only feeds auto-zoom, which needs the raw capture: it goes with it.
            for u in [r.rawURL, r.dir.appendingPathComponent("cursor.json")] where fm.fileExists(atPath: u.path) {
                let n = size(u)
                if (try? fm.removeItem(at: u)) != nil { freed += n }
            }
        }
        if temp {
            for r in lib.items where !busy(r.id) {
                for u in tempFiles(r) {
                    let n = DiskSpace.folderBytesOrFile(u)
                    if (try? fm.removeItem(at: u)) != nil { freed += n }
                }
            }
        }
        return freed
    }
}

extension DiskSpace {
    /// A file's size, or a folder's contents.
    static func folderBytesOrFile(_ url: URL) -> Int64 {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) else { return 0 }
        return dir.boolValue ? folderBytes(url) : Cleanup.size(url)
    }
}
