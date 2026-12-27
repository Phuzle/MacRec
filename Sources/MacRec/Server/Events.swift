import Foundation
import Hummingbird
import HTTPTypes

/// Server-Sent Events framing.
enum SSE {
    /// `event: <name>` then one `data:` line per line of the payload, then a blank line.
    static func frame(_ event: String, data: String) -> String {
        let name = event.filter { $0 != "\n" && $0 != "\r" }
        let lines = data.split(separator: "\n", omittingEmptySubsequences: false).map { "data: \($0)" }
        return "event: \(name)\n" + lines.joined(separator: "\n") + "\n\n"
    }
    static func frame<T: Encodable>(_ event: String, _ payload: T) -> String { frame(event, data: APIJSON.string(payload)) }
    static let ping = ": ping\n\n"
}

/// Fans events out to every open `/api/events` connection.
final class EventHub: @unchecked Sendable {
    struct Subscriber { let micPreview: Bool; let page: String?; let since: Date; let continuation: AsyncStream<String>.Continuation }

    private let lock = NSLock()
    private var subscribers: [UUID: Subscriber] = [:]
    private var lastProgress: [String: Date] = [:]
    /// Pages (by the id they connect with) that are in the middle of something: a dialog, an unsaved trim.
    private var busyPages: Set<String> = []
    /// Called on any thread when the number of clients, or of mic-preview clients, changes.
    var onClientsChanged: (@Sendable (_ clients: Int, _ micPreview: Int) -> Void)?

    var clientCount: Int { lock.withLock { subscribers.count } }

    func subscribe(micPreview: Bool = false, page: String? = nil) -> (UUID, AsyncStream<String>) {
        let id = UUID()
        let (stream, cont) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1000))
        let counts: (Int, Int) = lock.withLock {
            subscribers[id] = Subscriber(micPreview: micPreview, page: page, since: Date(), continuation: cont)
            return (subscribers.count, subscribers.values.filter(\.micPreview).count)
        }
        cont.onTermination = { [weak self] _ in self?.unsubscribe(id) }
        onClientsChanged?(counts.0, counts.1)
        return (id, stream)
    }

    func unsubscribe(_ id: UUID) {
        let removed: (Subscriber, Int, Int)? = lock.withLock {
            guard let s = subscribers.removeValue(forKey: id) else { return nil }
            if let p = s.page, !subscribers.values.contains(where: { $0.page == p }) { busyPages.remove(p) }
            return (s, subscribers.count, subscribers.values.filter(\.micPreview).count)
        }
        guard let (s, clients, mic) = removed else { return }
        s.continuation.finish()   // outside the lock: finishing calls onTermination, which comes back here
        onClientsChanged?(clients, mic)
    }

    /// Sends an already-framed message, to mic-preview clients only when `micPreviewOnly`.
    func send(raw: String, micPreviewOnly: Bool = false) {
        lock.withLock {
            for s in subscribers.values where !micPreviewOnly || s.micPreview { s.continuation.yield(raw) }
        }
    }

    func publish<T: Encodable>(_ event: String, _ payload: T) { send(raw: SSE.frame(event, payload)) }

    /// Whether a page of the web UI is open (mic-preview streams don't count).
    var hasPage: Bool { lock.withLock { subscribers.values.contains { !$0.micPreview } } }

    /// A page id as the web UI makes it (`crypto.randomUUID()`), or nil.
    static func pageID(_ s: Substring?) -> String? {
        guard let s, (1...64).contains(s.count), s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        return String(s)
    }

    func setBusy(page: String, _ busy: Bool) {
        lock.withLock { if busy { busyPages.insert(page) } else { busyPages.remove(page) } }
    }

    /// Sends to the idle page that connected last, so "Open MacRec" reuses one tab instead of opening another.
    /// Returns false when no page is open, or every open page is busy (then the app opens a new tab).
    @discardableResult
    func sendToNewestPage<T: Encodable>(_ event: String, _ payload: T) -> Bool {
        let raw = SSE.frame(event, payload)
        return lock.withLock {
            let idle = subscribers.values.filter { !$0.micPreview && !($0.page.map(busyPages.contains) ?? false) }
            guard let s = idle.max(by: { $0.since < $1.since }) else { return false }
            s.continuation.yield(raw)
            return true
        }
    }

    /// `progress` events: at most 4 a second per recording.
    func publishProgress(id: String, progress: Double, now: Date = Date()) {
        let go: Bool = lock.withLock {
            if let t = lastProgress[id], now.timeIntervalSince(t) < 0.25 { return false }
            lastProgress[id] = now
            return true
        }
        if go { publish("progress", ProgressDTO(id: id, progress: progress)) }
    }

    func finishAll() {
        let subs = lock.withLock { () -> [Subscriber] in let s = Array(subscribers.values); subscribers = [:]; return s }
        subs.forEach { $0.continuation.finish() }
    }

    struct ProgressDTO: Encodable, Sendable { let id: String; let progress: Double }

    /// The response for `GET /api/events`: `hello` first, then whatever is published, plus a ping every 15 s.
    func response(micPreview: Bool, page: String? = nil, hello: String) -> Response {
        let (id, stream) = subscribe(micPreview: micPreview, page: page)
        let headers: HTTPFields = [.contentType: "text/event-stream; charset=utf-8", .cacheControl: "no-store",
                                   .connection: "keep-alive", HTTPField.Name("X-Accel-Buffering")!: "no"]
        return Response(status: .ok, headers: headers, body: ResponseBody { [weak self] writer in
            defer { self?.unsubscribe(id) }
            try await writer.write(ByteBuffer(string: hello))
            for await chunk in stream {
                try await writer.write(ByteBuffer(string: chunk))
            }
            try await writer.finish(nil)
        })
    }
}
