import Foundation
import StalkerKit

final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]

    static func register(host: String, handler: @escaping Handler) {
        lock.lock()
        defer { lock.unlock() }
        handlers[host.lowercased()] = handler
    }

    static func unregister(host: String) {
        lock.lock()
        defer { lock.unlock() }
        handlers.removeValue(forKey: host.lowercased())
    }

    private static func handler(for host: String?) -> Handler? {
        guard let host = host?.lowercased() else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return handlers[host]
    }

    override class func canInit(with request: URLRequest) -> Bool {
        handler(for: request.url?.host) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler(for: request.url?.host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        do {
            let (response, data) = try handler(request)
            if (300...399).contains(response.statusCode),
               let location = response.value(forHTTPHeaderField: "Location"),
               let nextURL = URL(string: location, relativeTo: request.url)?.absoluteURL {
                var nextRequest = URLRequest(url: nextURL)
                nextRequest.httpMethod = "GET"
                client?.urlProtocol(self, wasRedirectedTo: nextRequest, redirectResponse: response)
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    static func makeTestHTTPClient() -> StalkerHTTPClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return StalkerHTTPClient(configuration: config)
    }

    static func jsonResponse(url: URL, statusCode: Int = 200, object: Any) -> (HTTPURLResponse, Data) {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        let resp = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (resp, data)
    }

    static func textResponse(url: URL, statusCode: Int = 200, body: String) -> (HTTPURLResponse, Data) {
        let resp = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/html"]
        )!
        return (resp, Data(body.utf8))
    }

    static func redirectResponse(url: URL, location: String, statusCode: Int = 301) -> (HTTPURLResponse, Data) {
        let resp = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": location]
        )!
        return (resp, Data())
    }

    static func queryItems(from request: URLRequest) -> [String: String] {
        guard let url = request.url,
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = comps.queryItems else {
            return [:]
        }
        var dict: [String: String] = [:]
        for item in items {
            dict[item.name] = item.value ?? ""
        }
        return dict
    }
}
