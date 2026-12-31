import Foundation
import Testing
import AppKit
@testable import MacRec

@Suite struct SettingsMappingTests {
    static let extras = SettingsExtras(launchAtLogin: false, recordingsFolder: "/Users/test/Movies/MacRec")
    static let flags = SecretFlags(s3Secret: true, driveClientSecret: false, driveConnected: true)

    static func json(_ s: AppSettings, extras: SettingsExtras = extras) throws -> [String: JSONValue] {
        let d = APIJSON.data(SettingsMapping.dto(s, extras: extras, secrets: flags))
        return try #require(try JSONDecoder().decode(JSONValue.self, from: d).object)
    }

    @Test func slugsMatchTheContract() {
        #expect(CaptureMode.slugs == ["display", "window", "region"])
        #expect(VideoCodec.slugs == ["hevc", "h264"])
        #expect(OutputScale.slugs == ["native", "p2160", "p1440", "p1080"])
        #expect(ExportProfile.slugs == ["share", "web", "archive"])
        #expect(AfterUpload.slugs == ["keep", "deleteRaw", "deleteLocal"])
        for c in CaptureMode.allCases { #expect(CaptureMode(slug: c.slug) == c) }
        for c in VideoCodec.allCases { #expect(VideoCodec(slug: c.slug) == c) }
        for c in OutputScale.allCases { #expect(OutputScale(slug: c.slug) == c) }
        for c in ExportProfile.allCases { #expect(ExportProfile(slug: c.slug) == c) }
        for c in AfterUpload.allCases { #expect(AfterUpload(slug: c.slug) == c) }
        #expect(VideoCodec(slug: VideoCodec.hevc.rawValue) == nil, "display strings are not slugs")
        #expect(UploadTarget(destination: "drive") == .drive)
        #expect(UploadTarget.none.destination == nil)
    }

    @Test func getHasEveryContractKeyAndNulls() throws {
        let o = try Self.json(AppSettings())
        #expect(Set(o.keys) == Set(SettingsMapping.keys))
        #expect(o["micDeviceId"] == JSONValue.null, "nil is sent as null, not left out")
        #expect(o["copyLinkFrom"] == JSONValue.null)
        #expect(o["codec"] == .string("hevc"))
        #expect(o["outputScale"] == .string("native"))
        #expect(o["exportProfile"] == .string("share"))
        #expect(o["afterUpload"] == .string("keep"))
        #expect(o["captureMode"] == .string("display"))
        #expect(o["shortcutRecord"] == .string("cmd+shift+opt+r"))
        #expect(o["shortcutPause"] == .string("cmd+shift+opt+p"))
        #expect(o["rnnoiseEnabled"] == .bool(false))
        #expect(o["onboarded"] == .bool(false))
        #expect(o["transcribe"] == .bool(true), "transcripts are on until turned off")
        #expect(o["transcribeLanguage"] == JSONValue.null, "null is Automatic")
        #expect(o["transcribeTracks"] == .string("both"))
        #expect(o["liveCaptions"] == .bool(false), "live captions are off until turned on")
        #expect(o["recordingsFolder"] == .string("/Users/test/Movies/MacRec"))
        #expect(o["secrets"] == .object(["s3Secret": .bool(true), "driveClientSecret": .bool(false), "driveConnected": .bool(true)]))
    }

    @Test func roundTrip() throws {
        var s = AppSettings()
        s.captureMode = .window; s.fps = 30; s.codec = .h264; s.outputScale = .p1440; s.countdown = 7
        s.micDeviceId = "BuiltInMicrophoneDevice"; s.rnnoiseEnabled = true; s.zoomLevel = 2.5
        s.exportProfile = .archive; s.afterUploadMode = .deleteLocal; s.askBeforeDelete = false
        s.driveOn = true; s.s3On = true; s.copyLinkFrom = .s3; s.s3Bucket = "b"; s.s3PresignHours = 12
        s.shortcutRecord = "ctrl+opt+r"; s.shortcutPause = "cmd+f5"; s.onboarded = true; s.driveClientID = "id"
        let extras = SettingsExtras(launchAtLogin: true, recordingsFolder: "/tmp/rec")
        let patch = try Self.json(s, extras: extras)

        var back = AppSettings()
        var x = Self.extras
        try SettingsMapping.apply(patch, to: &back, extras: &x)
        #expect(x == extras)
        #expect(SettingsMapping.dto(back, extras: x, secrets: Self.flags) == SettingsMapping.dto(s, extras: extras, secrets: Self.flags))
        #expect(back.codec == .h264 && back.outputScale == .p1440 && back.afterUploadMode == .deleteLocal)
        #expect(back.recordShortcut == Shortcut("ctrl+opt+r"))
    }

    @Test func unknownKeysAreRefusedByName() {
        var s = AppSettings(), x = Self.extras
        #expect(throws: APIError.self) { try SettingsMapping.apply(["fps": .number(30), "frameRate": .number(30)], to: &s, extras: &x) }
        do { try SettingsMapping.apply(["frameRate": .number(30)], to: &s, extras: &x) } catch let e as APIError {
            #expect(e.code == .bad_request)
            #expect(e.message.contains("frameRate"))
        } catch { Issue.record("wrong error \(error)") }
        #expect(s == AppSettings(), "nothing changes when a key is bad")
    }

    @Test(arguments: [
        ("fps", JSONValue.number(45)), ("fps", .string("60")), ("countdown", .number(11)), ("countdown", .number(2.5)),
        ("zoomLevel", .number(1.1)), ("zoomLevel", .number(3.5)), ("codec", .string("HEVC (smaller)")), ("codec", .null),
        ("captureMode", .string("screen")), ("afterUpload", .string("Keep everything on this Mac")),
        ("copyLinkFrom", .string("none")), ("s3PresignHours", .number(0)), ("s3PresignHours", .number(169)),
        ("shortcutRecord", .string("r")), ("shortcutRecord", .string("shift+r")), ("shortcutRecord", .string("cmd+shift+")),
        ("shortcutPause", .string("cmd+shift+opt+r")), ("recordingsFolder", .string("Movies")), ("showCursor", .string("yes")),
        ("micDeviceId", .number(3)), ("rnnoiseModelPath", .string("model.rnnn")),
        ("deleteRawAfterDays", .number(0)), ("deleteRawAfterDays", .number(366)), ("deleteRawAfterDays", .number(1.5)),
    ])
    func badValuesNameTheKey(key: String, value: JSONValue) {
        var s = AppSettings(), x = Self.extras
        do {
            try SettingsMapping.apply([key: value], to: &s, extras: &x)
            Issue.record("\(key)=\(value) was accepted")
        } catch let e as APIError {
            #expect(e.code == .bad_request)
            #expect(e.message.contains("\"\(key)\""), "\(e.message)")
        } catch { Issue.record("wrong error \(error)") }
        #expect(s == AppSettings())
        #expect(x == Self.extras)
    }

    @Test func transcriptSettings() throws {
        var s = AppSettings(), x = Self.extras
        try SettingsMapping.apply(["transcribe": .bool(false), "transcribeLanguage": .string("de-DE"), "transcribeTracks": .string("voice")], to: &s, extras: &x)
        #expect(!s.transcribe && s.transcribeLanguage == "de-DE" && s.transcribeTracks == .voice)
        try SettingsMapping.apply(["liveCaptions": .bool(true)], to: &s, extras: &x)
        #expect(s.liveCaptions)
        #expect(throws: APIError.self) { try SettingsMapping.apply(["liveCaptions": .string("on")], to: &s, extras: &x) }
        try SettingsMapping.apply(["transcribeLanguage": .null], to: &s, extras: &x)
        #expect(s.transcribeLanguage == nil)
        #expect(throws: APIError.self) { try SettingsMapping.apply(["transcribeLanguage": .string("not a tag!")], to: &s, extras: &x) }
        #expect(throws: APIError.self) { try SettingsMapping.apply(["transcribeTracks": .string("all")], to: &s, extras: &x) }
        #expect(SettingsMapping.isLanguageTag("zh-Hans-CN") && SettingsMapping.isLanguageTag("en_US") && !SettingsMapping.isLanguageTag("e"))
    }

    @Test func nullsAndReadOnlyKeys() throws {
        var s = AppSettings(); s.micDeviceId = "x"; s.copyLinkFrom = .drive
        var x = Self.extras
        try SettingsMapping.apply(["micDeviceId": .null, "copyLinkFrom": .null, "secrets": .object(["s3Secret": .bool(false)])], to: &s, extras: &x)
        #expect(s.micDeviceId == nil)
        #expect(s.copyLinkFrom == nil)
    }

    @Test func rawRetentionIsOffUntilSet() throws {
        var s = AppSettings(), x = Self.extras
        #expect(try Self.json(s)["deleteRawAfterDays"] == JSONValue.null, "never, by default")
        try SettingsMapping.apply(["deleteRawAfterDays": .number(7)], to: &s, extras: &x)
        #expect(s.deleteRawAfterDays == 7)
        try SettingsMapping.apply(["deleteRawAfterDays": .null], to: &s, extras: &x)
        #expect(s.deleteRawAfterDays == nil)
    }

    @Test func shortcutsAreStoredCanonically() throws {
        var s = AppSettings(), x = Self.extras
        try SettingsMapping.apply(["shortcutRecord": .string("Shift+CMD+R"), "shortcutPause": .string("opt+ctrl+space")], to: &s, extras: &x)
        #expect(s.shortcutRecord == "cmd+shift+r")
        #expect(s.shortcutPause == "opt+ctrl+space")
    }

    @Test func legacySettingsStillDecode() throws {
        // Settings saved by 0.1 have none of the new keys.
        var o = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any])
        for k in ["micDeviceId", "rnnoiseEnabled", "shortcutRecord", "shortcutPause"] { o.removeValue(forKey: k) }
        let s = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: o))
        #expect(s.rnnoiseEnabled == false)
        #expect(s.recordShortcut.string == "cmd+shift+opt+r")
    }
}

@Suite struct ShortcutTests {
    @Test func parse() throws {
        let s = try #require(Shortcut("cmd+shift+r"))
        #expect(s.cmd && s.shift && !s.opt && !s.ctrl && s.key == "r")
        #expect(s.display == "⇧⌘R")
        #expect(s.carbonModifiers != 0)
        #expect(Shortcut("ctrl+opt+f12")?.display == "⌃⌥F12")
        for bad in ["", "r", "shift+r", "cmd+cmd+r", "cmd+hyper+r", "cmd+shift+enter", "cmd+", "+r"] { #expect(Shortcut(bad) == nil, "\(bad)") }
    }

    /// What the menu bar menu shows on its items.
    @Test func menuKeyEquivalents() throws {
        let r = try #require(Shortcut("cmd+shift+r"))
        #expect(r.menuKeyEquivalent == "r" && r.menuModifiers == [.command, .shift])
        let f = try #require(Shortcut("ctrl+opt+f12"))
        #expect(f.menuKeyEquivalent == String(Character(UnicodeScalar(NSF12FunctionKey)!)))
        #expect(f.menuModifiers == [.control, .option])
        #expect(Shortcut("opt+space")?.menuKeyEquivalent == " ")
        #expect(Shortcut("cmd+/")?.menuKeyEquivalent == "/")
        // Settings with no shortcut saved use the defaults the menu used to hard-code.
        let d = AppSettings()
        #expect(d.recordShortcut.display == "⌥⇧⌘R" && d.pauseShortcut.display == "⌥⇧⌘P")
    }
}
