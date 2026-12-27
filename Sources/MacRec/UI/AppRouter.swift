import AppKit
import SwiftUI

/// The one place that opens MacRec's pages. Today they are SwiftUI windows hosted in AppKit;
/// once the web UI lands, these open it in the browser instead (`WebUI.open(path:)`).
@MainActor
enum AppRouter {
    enum Page: String { case library, settings, welcome }

    private static var windows: [Page: NSWindow] = [:]

    static func openLibrary() { show(.library) }
    static func openSettings() { show(.settings) }
    static func openWelcome() { show(.welcome) }

    /// Closes a page's window if it is open (the welcome guide closes itself when finished).
    static func close(_ page: Page) { windows[page]?.close() }

    private static func show(_ page: Page) {
        let w = windows[page] ?? make(page)
        windows[page] = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    private static func make(_ page: Page) -> NSWindow {
        let store = SettingsStore.shared
        let title: String
        let root: AnyView
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        switch page {
        case .library:
            title = "MacRec Library"
            root = AnyView(LibraryView().environmentObject(Library.shared).environmentObject(store)
                .frame(minWidth: 940, minHeight: 520))
            style.insert(.resizable)
        case .settings:
            title = "MacRec Settings"
            root = AnyView(SettingsView().environmentObject(store).frame(width: 620, height: 560))
        case .welcome:
            title = "Welcome to MacRec"
            root = AnyView(OnboardingView().environmentObject(store))
        }
        let host = NSHostingController(rootView: root)
        let w = NSWindow(contentViewController: host)
        w.title = title
        w.styleMask = style
        w.isReleasedWhenClosed = false
        w.setFrameAutosaveName("MacRec.\(page.rawValue)")
        if !w.setFrameUsingName("MacRec.\(page.rawValue)") {
            // Size to the content before centring; the hosting controller would otherwise grow it from the corner later.
            if page == .library { w.setContentSize(NSSize(width: 1100, height: 700)) }
            else { let fit = host.view.fittingSize; if fit.width > 0, fit.height > 0 { w.setContentSize(fit) } }
            w.center()
        }
        return w
    }
}
