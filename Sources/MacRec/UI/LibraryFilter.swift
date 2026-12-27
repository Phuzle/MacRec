import SwiftUI
import AppKit
import AVKit

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all = "All recordings", starred = "Starred", cloud = "In the cloud", working = "In progress", notExported = "Not exported", meetings = "Meetings", tutorials = "Tutorials"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .all: return "film.stack"
        case .starred: return "star"
        case .cloud: return "icloud"
        case .working: return "clock.arrow.circlepath"
        case .notExported: return "exclamationmark.circle"
        case .meetings: return "person.2.wave.2"
        case .tutorials: return "graduationcap"
        }
    }
    func matches(_ r: Recording) -> Bool {
        switch self {
        case .all: return true
        case .starred: return r.starred == true
        case .cloud: return r.links?.isEmpty == false
        case .working: return r.status == .processing || r.status == .uploading || r.status == .downloading
        case .notExported: return r.processedFile == nil && r.localDeleted != true
        case .meetings: return r.hasMic && r.hasSystem
        case .tutorials: return r.hasMic && !r.hasSystem   // voice-over on a silent screen
        }
    }
}
