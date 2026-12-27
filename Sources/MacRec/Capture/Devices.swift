import AVFoundation
import CoreAudio

/// Microphones and cameras, for the device pickers.
enum Devices {
    struct Mic: Sendable { let id: String; let name: String; let isDefault: Bool }
    struct Camera: Sendable { let id: String; let name: String }

    static func mics() -> [Mic] {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
        let def = AVCaptureDevice.default(for: .audio)?.uniqueID
        return found.map { Mic(id: $0.uniqueID, name: $0.localizedName, isDefault: $0.uniqueID == def) }
    }

    static func cameras() -> [Camera] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified)
            .devices.map { Camera(id: $0.uniqueID, name: $0.localizedName) }
    }

    /// The Core Audio device for an AVCaptureDevice uniqueID (they are the same UID string).
    static func audioDeviceID(forUID uid: String) -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cfUID = uid as CFString
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let st = withUnsafeMutablePointer(to: &cfUID) { p in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, UInt32(MemoryLayout<CFString>.size), p, &size, &dev)
        }
        return st == noErr && dev != 0 ? dev : nil
    }
}
