import Foundation
import Testing
@testable import MacRec

/// A Keychain read that fails (locked keychain, Deny on the prompt) must never lead to the stored secrets being
/// replaced by the few known in memory (issue #14).
@Suite struct SecretsReadFailureTests {
    struct Locked: Error {}
    let stored = Secrets(s3Secret: "s3", driveClientSecret: "client", driveRefreshToken: "refresh")
    static let noFile = URL(fileURLWithPath: "/nonexistent/secrets.json")

    @Test func failedReadIsNotReadableAndWritesNothing() {
        var writes = 0
        let r = SecretsVault.loadMigratingChecked(
            file: URL(fileURLWithPath: "/nonexistent/secrets.json"), service: "test",
            readStored: { _ in throw Locked() }, store: { _, _ in writes += 1 })
        #expect(r.readable == false)
        #expect(r.secrets == Secrets())
        #expect(writes == 0)
    }

    @Test func missingItemIsReadable() {
        let r = SecretsVault.loadMigratingChecked(
            file: URL(fileURLWithPath: "/nonexistent/secrets.json"), service: "test",
            readStored: { _ in nil }, store: { _, _ in })
        #expect(r.readable)
        #expect(r.secrets == Secrets())
    }

    @Test func failedReadKeepsTheLegacyFileAndDoesntMigrate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-sec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("secrets.json")
        try JSONEncoder().encode(Secrets(s3Secret: "from-file")).write(to: file)
        var writes = 0
        let r = SecretsVault.loadMigratingChecked(file: file, service: "test",
                                                  readStored: { _ in throw Locked() }, store: { _, _ in writes += 1 })
        #expect(r.readable == false)
        #expect(r.secrets.s3Secret == "from-file")   // usable for now
        #expect(writes == 0)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func saveAfterFailedReadChangesOnlyItsField() throws {
        var saved: Secrets?
        // Launch couldn't read, so memory had nothing; the user then sets the S3 secret.
        let out = try SecretsVault.commit(old: Secrets(), new: Secrets(s3Secret: "new"), readable: false, service: "test", file: Self.noFile,
                                          readStored: { _ in stored }, store: { s, _ in saved = s })
        #expect(out == Secrets(s3Secret: "new", driveClientSecret: "client", driveRefreshToken: "refresh"))
        #expect(saved == out)
    }

    @Test func saveAfterFailedReadStillFailingWritesNothing() {
        var writes = 0
        do {
            _ = try SecretsVault.commit(old: Secrets(), new: Secrets(s3Secret: "new"), readable: false, service: "test", file: Self.noFile,
                                        readStored: { _ in throw Locked() }, store: { _, _ in writes += 1 })
            Issue.record("saved although the Keychain still couldn't be read")
        } catch is Locked {
        } catch { Issue.record("wrong error \(error)") }
        #expect(writes == 0)
    }

    @Test func readableSaveWritesWhatItWasGiven() throws {
        var saved: Secrets?
        let new = Secrets(s3Secret: "a")
        _ = try SecretsVault.commit(old: stored, new: new, readable: true, service: "test",
                                    readStored: { _ in Issue.record("no read needed"); return nil }, store: { s, _ in saved = s })
        #expect(saved == new)
    }

    @Test func mergeAppliesOnlyChangedFields() {
        let old = Secrets(s3Secret: "", driveClientSecret: "", driveRefreshToken: "")
        let new = Secrets(s3Secret: "", driveClientSecret: "", driveRefreshToken: "new-token")
        #expect(SecretsVault.merge(stored: stored, old: old, new: new)
                == Secrets(s3Secret: "s3", driveClientSecret: "client", driveRefreshToken: "new-token"))
        // Removing a secret is a change too.
        #expect(SecretsVault.merge(stored: stored, old: stored, new: Secrets(s3Secret: "", driveClientSecret: "client",
                                                                             driveRefreshToken: "refresh")).s3Secret == "")
    }

    /// Launch couldn't read the Keychain and kept secrets.json; the first save that can read it moves the file in,
    /// so a later launch can't put the file's older values back over that save.
    @Test func saveAfterFailedReadMovesTheLegacyFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-sec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("secrets.json")
        try JSONEncoder().encode(Secrets(driveRefreshToken: "file-token")).write(to: file)
        var keychain: Secrets? = Secrets(s3Secret: "s3")
        let out = try SecretsVault.commit(old: Secrets(driveRefreshToken: "file-token"),
                                          new: Secrets(s3Secret: "new", driveRefreshToken: "file-token"),
                                          readable: false, service: "test", file: file,
                                          readStored: { _ in keychain }, store: { s, _ in keychain = s })
        #expect(out == Secrets(s3Secret: "new", driveRefreshToken: "file-token"))
        #expect(keychain == out)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func missingKeysDecodeAsEmpty() throws {
        let s = try JSONDecoder().decode(Secrets.self, from: Data(#"{"s3Secret":"x"}"#.utf8))
        #expect(s == Secrets(s3Secret: "x"))
    }
}
