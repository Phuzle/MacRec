import AppKit

/// The one place that opens MacRec's pages. They are the web UI (`web/`), served by the app and opened in the
/// default browser already signed in (`WebUI.open(path:)`). The paths are the web UI's routes (`web/src/lib/router.tsx`).
@MainActor
enum AppRouter {
    enum Page: Equatable {
        case library, settings, welcome, recording(UUID), freeUpSpace
        var path: String {
            switch self {
            case .library: return "/"
            case .settings: return "/settings"
            case .welcome: return "/welcome"
            case .recording(let id): return "/recordings/\(id.apiID)"
            case .freeUpSpace: return "/settings/storage?free=1"
            }
        }
    }

    static func open(_ page: Page) { WebUI.open(path: page.path) }
    static func openLibrary() { open(.library) }
    static func openSettings() { open(.settings) }
    static func openWelcome() { open(.welcome) }
    static func openRecording(_ id: UUID) { open(.recording(id)) }
}
