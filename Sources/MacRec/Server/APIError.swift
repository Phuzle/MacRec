import Foundation
import Hummingbird

/// `{ "error": { "code", "message", "fix" } }` with a matching HTTP status (docs/api.md, "Basics").
struct APIError: Error, HTTPResponseError, Equatable {
    enum Code: String, Sendable {
        case unauthorized, forbidden_host, forbidden_origin, not_found, bad_request, busy, permission_missing, not_configured, `internal`
        var status: HTTPResponse.Status {
            switch self {
            case .unauthorized: return .unauthorized
            case .forbidden_host, .forbidden_origin: return .forbidden
            case .not_found: return .notFound
            case .bad_request: return .badRequest
            case .busy: return .conflict
            case .permission_missing: return .forbidden
            case .not_configured: return .conflict
            case .internal: return .internalServerError
            }
        }
    }

    var code: Code
    var message: String
    var fix: String?

    init(_ code: Code, _ message: String, fix: String? = nil) { self.code = code; self.message = message; self.fix = fix }

    var status: HTTPResponse.Status { code.status }

    struct Body: Encodable, Sendable {
        struct Inner: Encodable, Sendable { let code: String; let message: String; @Null var fix: String? }
        let error: Inner
    }
    var body: Body { Body(error: .init(code: code.rawValue, message: message, fix: fix)) }

    func response(from request: Request, context: some RequestContext) throws -> Response {
        APIJSON.response(body, status: status)
    }

    static func badRequest(_ message: String, key: String?) -> APIError {
        APIError(.bad_request, message, fix: key.map { "Check the value of \"\($0)\"." })
    }
    static let notFound = APIError(.not_found, "There's no such recording.", fix: "Reload the library.")
    static func busy(_ what: String = "Something is already running for this recording.") -> APIError {
        APIError(.busy, what, fix: "Wait for it to finish, or cancel it.")
    }
    static func `internal`(_ message: String) -> APIError { APIError(.internal, message) }
}
