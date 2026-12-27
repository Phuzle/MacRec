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
    struct Subscriber { let micPreview: Bool; let continuation: AsyncStream<String>.Continuation }

    private let lock = NSLock()
    private var subscribers: [UUID: Subscriber] = [:]
    private var lastProgress: [String: Date] = [:]
    /// Called on any thread when the number of clients, or of mic-preview clients, changes.
    var onClientsChanged: (@Sendable (_ clients: Int, _ micPreview: Int) -> Void)?

    var clientCount: Int { lock.withLock { subscribers.count } }

    func subscribe(micPreview: Bool = false) -> (UUID, AsyncStream<String>) {
        let id = UUID()
        let (stream, cont) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1000))
        let counts: (Int, Int) = lock.withLock {
            subscribers[id] = Subscriber(micPreview: micPreview, continuation: cont)
            return (subscribers.count, subscribers.values.filter(\.micPreview).count)
        }
        cont.onTermination = { [weak self] _ in self?.unsubscribe(id) }
        onClientsChanged?(counts.0, counts.1)
        return (id, stream)
    }

    func unsubscribe(_ id: UUID) {
        let removed: (Subscriber, Int, Int)? = lock.withLock {
            guard let s = subscribers.removeValue(forKey: id) else { return nil }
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
    func response(micPreview: Bool, hello: String) -> Response {
        let (id, stream) = subscribe(micPreview: micPreview)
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
