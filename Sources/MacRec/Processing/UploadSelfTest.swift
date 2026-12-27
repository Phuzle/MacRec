import Foundation
import CryptoKit

/// Dev-only: `MacRec --upload-test http://127.0.0.1:19000 bucket accessKey secret`
/// Exercises multi-destination upload, partial failure, after-upload cleanup and S3 streaming URLs against a local S3 server.
/// Temporarily swaps in test settings and restores the user's originals when done.
@MainActor
enum UploadSelfTest {
    static func run(endpoint: String, bucket: String, key: String, secret: String) async -> Bool {
        let store = SettingsStore.shared, lib = Library.shared
        let origS = store.s, origSec = store.secrets
        var created: [UUID] = []
        var ok = true
        func check(_ c: Bool, _ m: String) { print(c ? "PASS" : "FAIL", m); if !c { ok = false } }
        defer { store.s = origS; store.secrets = origSec; for id in created { lib.delete(id) } }

        func rand(_ mb: Int) -> Data { Data((0..<(mb * 1_048_576)).map { _ in UInt8.random(in: 0...255) }) }
        func makeRec(_ name: String) throws -> (Recording, String) {
            var r = Recording(title: name, folder: "uptest-\(UUID().uuidString.prefix(6))", rawFile: "raw.mov", duration: 5)
            try FileManager.default.createDirectory(at: r.dir, withIntermediateDirectories: true)
            try rand(2).write(to: r.rawURL)
            let big = rand(20)   // > 16 MB part size → multipart path
            try big.write(to: r.dir.appendingPathComponent("final.mp4"))
            r.processedFile = "final.mp4"; r.status = .processed
            lib.add(r); created.append(r.id)
            return (r, SHA256.hash(data: big).map { String(format: "%02x", $0) }.joined())
        }
        func wait(_ id: UUID) async {
            for _ in 0..<600 { try? await Task.sleep(nanoseconds: 100_000_000); if !Pipeline.shared.isBusy(id) { return } }
        }
        func baseSettings() {
            var s = AppSettings()
            s.s3Endpoint = endpoint; s.s3Region = "us-east-1"; s.s3Bucket = bucket; s.s3Prefix = "t/"; s.s3AccessKey = key
            s.s3PathStyle = true; s.copyLinkOnUpload = false; s.confirmDelete = false
            s.s3On = true; s.driveOn = false; s.afterUpload = .keep
            store.s = s; store.secrets = Secrets(s3Secret: secret)
        }
        func fetch(_ u: URL) async -> Data? { try? await URLSession.shared.data(from: u).0 }

        do {
            // 1. S3 connectivity
            baseSettings()
            try await (Pipeline.shared.makeUploader(.s3) as! S3Client).test()
            check(true, "S3 connection test")

            // 2. Upload (multipart) + keep
            let (r1, h1) = try makeRec("keep")
            Pipeline.shared.upload(r1.id); await wait(r1.id)
            var g = lib.get(r1.id)!
            check(g.status == .uploaded && g.links?["s3"] != nil && g.shareLink == g.links?["s3"], "multipart upload, status + link recorded")
            check(FileManager.default.fileExists(atPath: g.rawURL.path) && FileManager.default.fileExists(atPath: g.processedURL!.path), "keep mode leaves local files")
            if let u = Pipeline.shared.streamURL(for: g), let d = await fetch(u) {
                check(SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() == h1, "streamed bytes match original (sha256)")
            } else { check(false, "stream URL fetch") }

            let u = try await (Pipeline.shared.makeUploader(.s3) as! S3Client).usage(prefix: "t/")
            check(u.count == 1 && u.bytes == 20 * 1_048_576, "storage usage counts objects and bytes under the prefix (got \(u.count) files, \(u.bytes) B)")
            let none = try await (Pipeline.shared.makeUploader(.s3) as! S3Client).usage(prefix: "nothing-here/")
            check(none.count == 0 && none.bytes == 0, "usage of an empty prefix is zero")

            // 3. Delete raw
            baseSettings(); store.s.afterUpload = .deleteRaw
            let (r2, _) = try makeRec("deleteRaw")
            Pipeline.shared.upload(r2.id); await wait(r2.id)
            g = lib.get(r2.id)!
            check(g.status == .uploaded && !FileManager.default.fileExists(atPath: g.rawURL.path) && FileManager.default.fileExists(atPath: g.processedURL!.path), "deleteRaw removes only the raw capture")

            // 4. Delete local → cloud only + stream
            baseSettings(); store.s.afterUpload = .deleteLocal
            let (r3, h3) = try makeRec("deleteLocal")
            Pipeline.shared.upload(r3.id); await wait(r3.id)
            g = lib.get(r3.id)!
            check(g.localDeleted == true && !FileManager.default.fileExists(atPath: g.processedURL!.path) && !FileManager.default.fileExists(atPath: g.rawURL.path), "deleteLocal removes both local files")
            if let u = Pipeline.shared.streamURL(for: g), let d = await fetch(u) {
                check(SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() == h3, "cloud-only recording streams back identical bytes")
            } else { check(false, "cloud-only stream fetch") }

            // 4b. Download it back, then delete from the cloud
            Pipeline.shared.autoConfirmForTests = true
            Pipeline.shared.download(r3.id); await wait(r3.id)
            g = lib.get(r3.id)!
            if let p = g.processedURL, let d = try? Data(contentsOf: p) {
                check(g.status == .uploaded && g.localDeleted == nil && SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() == h3, "download restores the file byte-for-byte (multipart-sized)")
            } else { check(false, "download produced no file") }
            let urlBefore = Pipeline.shared.streamURL(for: g)
            Pipeline.shared.deleteFromCloud(r3.id); await wait(r3.id)
            g = lib.get(r3.id)!
            check(g.links == nil && g.shareLink == nil && g.status == .processed && FileManager.default.fileExists(atPath: g.processedURL!.path), "delete from cloud clears links, keeps the local copy")
            if let u = urlBefore, let (_, resp) = try? await URLSession.shared.data(from: u) {
                check((resp as? HTTPURLResponse)?.statusCode == 404, "object is really gone from MinIO (404)")
            } else { check(false, "post-delete fetch") }

            // 4c. Cloud-only item deleted from cloud disappears from the Library
            baseSettings(); store.s.afterUpload = .deleteLocal
            let (r5, _) = try makeRec("cloudOnlyDelete")
            Pipeline.shared.upload(r5.id); await wait(r5.id)
            check(lib.get(r5.id)?.localDeleted == true, "setup: cloud-only item")
            Pipeline.shared.deleteFromCloud(r5.id); await wait(r5.id)
            check(lib.get(r5.id) == nil, "cloud-only item removed from Library after cloud delete")
            Pipeline.shared.autoConfirmForTests = false
            baseSettings()

            // 5. Partial failure: Drive (unconfigured) + S3 → keep files, keep S3 link, report Drive failure
            baseSettings(); store.s.driveOn = true; store.s.afterUpload = .deleteLocal
            let (r4, _) = try makeRec("partial")
            Pipeline.shared.upload(r4.id); await wait(r4.id)
            g = lib.get(r4.id)!
            check(g.status != .uploaded && g.links?["s3"] != nil && g.links?["drive"] == nil && (g.error ?? "").contains("Drive"), "partial failure keeps S3 link and names Drive error")
            check(g.localDeleted != true && FileManager.default.fileExists(atPath: g.processedURL!.path), "partial failure never deletes local files")
        } catch { check(false, "exception: \(error)") }
        print(ok ? "ALL PASSED" : "SOME FAILED")
        return ok
    }
}
