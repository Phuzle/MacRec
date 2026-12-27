import Foundation
import Hummingbird
import Logging
import NIOCore

/// The web UI's server: Hummingbird on 127.0.0.1, port 7341 or the next free one up to 7360.
@MainActor
final class WebServer: ObservableObject {
    static let shared = WebServer()
    nonisolated static let ports = 7341...7360

    /// The port in use once the server is listening (shown in the menu and in `GET /api/about`).
    @Published private(set) var port: Int?
    @Published private(set) var failure: String?
    let hub = EventHub()
    let access: AccessControl
    private var task: Task<Void, Never>?
    private var bridge: EventBridge?
    private var whenReady: [(Result<Int, StartFailure>) -> Void] = []

    /// Why the server isn't listening, for the alert the app shows instead of a page.
    struct StartFailure: Error { let reason: String }

    private init() {
        var dev: String?
        #if DEBUG
        dev = ProcessInfo.processInfo.environment["MACREC_DEV_ORIGIN"].flatMap { $0.isEmpty ? nil : $0 }
        #endif
        access = AccessControl(port: Self.ports.lowerBound, devOrigin: dev,
                               store: Paths.support.appendingPathComponent("web-sessions.json"))
    }

    func start() {
        guard task == nil else { return }
        failure = nil
        let bridge = EventBridge(hub: hub)
        bridge.start()
        self.bridge = bridge
        let access = access, hub = hub
        let assets = WebAssets.locate()
        task = Task.detached(priority: .utility) {
            for p in Self.ports where !Self.inUse(p) {
                let started = await Self.run(port: p, access: access, hub: hub, assets: assets)
                if started { return }
            }
            await MainActor.run { WebServer.shared.didFail("No port between \(Self.ports.lowerBound) and \(Self.ports.upperBound) is free.") }
        }
        // Development: `MacRec --print-web-url` prints a sign-in link (for curl or a browser) once the server listens.
        if CommandLine.arguments.contains("--print-web-url") {
            onReady { r in
                switch r {
                case .success(let port): if let u = WebUI.signInURL(port: port) { print("MacRec web UI: \(u.absoluteString)") }
                case .failure(let f): print("MacRec web UI didn't start: \(f.reason)")
                }
                fflush(stdout)
            }
        }
    }

    /// Runs with the port once the server is listening (now, if it already is), or with the reason it couldn't start.
    /// Starts the server if it isn't running, which also retries after an earlier failure.
    func onReady(_ f: @escaping (Result<Int, StartFailure>) -> Void) {
        if let port { f(.success(port)) } else { whenReady.append(f); start() }
    }

    private func didStart(_ p: Int) {
        port = p
        let w = whenReady; whenReady = []
        w.forEach { $0(.success(p)) }
    }

    /// The server couldn't start, or stopped: tell whoever is waiting, and let the next `start()` try again.
    private func didFail(_ reason: String) {
        port = nil; failure = reason; task = nil
        let w = whenReady; whenReady = []
        w.forEach { $0(.failure(StartFailure(reason: reason))) }
    }

    /// Builds the router. Tests pass their own `routes` so they never reach the app's singletons.
    nonisolated static func router(access: AccessControl, hub: EventHub, assets: WebAssets,
                                   routes: ((Router<BasicRequestContext>) -> Void)? = nil) -> Router<BasicRequestContext> {
        let router = Router(context: BasicRequestContext.self)
        router.add(middleware: ErrorMiddleware())
        router.add(middleware: AccessMiddleware(access: access))
        if let routes { routes(router) } else { Routes.register(on: router, hub: hub, access: access, assets: assets) }
        return router
    }

    /// Returns false when the port couldn't be bound, so the caller tries the next one.
    private nonisolated static func run(port: Int, access: AccessControl, hub: EventHub, assets: WebAssets) async -> Bool {
        let running = ManagedFlag()
        var logger = Logger(label: "MacRec.web")
        logger.logLevel = .warning
        let app = Application(
            router: router(access: access, hub: hub, assets: assets),
            configuration: .init(address: .hostname("127.0.0.1", port: port), serverName: nil),
            onServerRunning: { _ in
                running.set()
                access.port = port
                await MainActor.run { WebServer.shared.didStart(port) }
            },
            logger: logger)
        do {
            try await app.run()
            return true
        } catch {
            if running.isSet {
                NSLog("MacRec: web server stopped: \(error)")
                await MainActor.run { WebServer.shared.didFail("The server stopped: \(error)") }
                return true
            }
            return false
        }
    }

    /// Something already answers on 127.0.0.1:port (connect succeeds).
    nonisolated static func inUse(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        return r == 0
    }
}

final class ManagedFlag: @unchecked Sendable {
    private let lock = NSLock(); private var v = false
    func set() { lock.withLock { v = true } }
    var isSet: Bool { lock.withLock { v } }
}

/// Every failure answers with the contract's JSON error, including Hummingbird's own (unknown route, body too big).
struct ErrorMiddleware<Context: RequestContext>: RouterMiddleware {
    func handle(_ request: Request, context: Context, next: (Request, Context) async throws -> Response) async throws -> Response {
        do { return try await next(request, context) }
        catch let e as APIError { return e.response(isAPI: true) }
        catch let e as HTTPResponseError {
            let code: APIError.Code
            switch e.status.code {
            case 404, 405: code = .not_found
            case 400..<500: code = .bad_request
            default: code = .internal
            }
            let msg = code == .not_found ? "No such route." : (e.status.reasonPhrase.isEmpty ? "Request failed." : e.status.reasonPhrase)
            return APIJSON.response(APIError(code, msg).body, status: e.status)
        } catch {
            return APIError(.internal, "Something went wrong: \(error.localizedDescription)").response(isAPI: true)
        }
    }
}
