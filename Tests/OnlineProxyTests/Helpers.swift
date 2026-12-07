import Foundation
import XCTest

@testable import OnlineProxy

/// A canned answer of the fake transport.
enum Reply: Sendable {
    case json(JSONValue, status: Int = 200, headers: [String: String] = [:])
    /// A capture from `spec/captures/` (sanitized real answers), copied to `Fixtures/`.
    case fixture(String, status: Int = 200, headers: [String: String] = [:])
    case raw(String, status: Int = 200, headers: [String: String] = [:])
    case data(Data, status: Int = 200, headers: [String: String] = [:])
    case empty(status: Int)
    case failure(URLError)
}

/// Transport that answers `replies` in order and records every request. An actor: its state has one owner.
actor FakeTransport: Transport {
    private var replies: [Reply]
    private(set) var calls: [TransportRequest] = []

    init(_ replies: [Reply]) { self.replies = replies }

    func send(_ request: TransportRequest) async throws -> TransportResponse {
        calls.append(request)
        guard !replies.isEmpty else { throw URLError(.unsupportedURL) }
        switch replies.removeFirst() {
        case .json(let value, let status, let headers):
            return TransportResponse(status: status, headers: headers, body: try JSONEncoder().encode(value))
        case .fixture(let name, let status, let headers):
            return TransportResponse(status: status, headers: headers, body: try fixtureData(name))
        case .raw(let text, let status, let headers):
            return TransportResponse(status: status, headers: headers, body: Data(text.utf8))
        case .data(let data, let status, let headers):
            return TransportResponse(status: status, headers: headers, body: data)
        case .empty(let status):
            return TransportResponse(status: status, body: Data())
        case .failure(let error):
            throw error
        }
    }

    /// The only call made; throws when there were more or none.
    func last() throws -> TransportRequest {
        guard calls.count == 1, let call = calls.last else {
            throw URLError(.unknown, userInfo: [NSLocalizedDescriptionKey: "expected 1 request, got \(calls.count)"])
        }
        return call
    }
}

func fakeClient(
    _ replies: [Reply], apiKey: String? = "test-key", baseURL: String = "https://api.test/api/", lang: String? = nil
) -> (OnlineProxyClient, FakeTransport) {
    let transport = FakeTransport(replies)
    let client = OnlineProxyClient(apiKey: apiKey, baseURL: URL(string: baseURL)!, lang: lang, transport: transport)
    return (client, transport)
}

func fixtureData(_ name: String) throws -> Data {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

func fixture(_ name: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: fixtureData(name))
}

/// A fixture decoded as the SDK decodes answers.
func model<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
    try Requester.decoder().decode(T.self, from: fixtureData(name))
}

extension TransportRequest {
    /// Path relative to `/api/`.
    var path: String { String(url.path.dropFirst("/api/".count)) }

    /// Query as `name=value` in order (repeated names stay).
    var query: [String] {
        (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map {
            "\($0.name)=\($0.value ?? "")"
        }
    }

    var json: JSONValue? { body.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) } }
}

/// The error `body` throws, `nil` (and a test failure) when it does not throw.
func caught<T>(
    _ body: () async throws -> T, file: StaticString = #filePath, line: UInt = #line
) async -> OnlineProxyError? {
    do {
        _ = try await body()
        XCTFail("expected an error", file: file, line: line)
        return nil
    } catch let error as OnlineProxyError {
        return error
    } catch {
        XCTFail("expected an OnlineProxyError, got \(error)", file: file, line: line)
        return nil
    }
}

extension OnlineProxyError {
    /// The case name, for compact assertions.
    var kind: String {
        switch self {
        case .api: return "api"
        case .auth: return "auth"
        case .banned: return "banned"
        case .notFound: return "notFound"
        case .validation: return "validation"
        case .rateLimit: return "rateLimit"
        case .transport: return "transport"
        case .invalidArgument: return "invalidArgument"
        }
    }
}
