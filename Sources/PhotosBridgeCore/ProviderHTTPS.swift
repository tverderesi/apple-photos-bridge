import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum ProviderTransportError: Error { case invalidURL, invalidResponse, requestFailed }

/// The default provider transport refuses all automatic redirects. Session URLs are credentials;
/// they must not be written to logs, caches, or a cookie jar.
public final class ProviderHTTPS {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private let session: URLSession
    public init() { self.session = Self.makeSession() }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, url.scheme == "https", url.port == nil,
              url.user == nil, url.password == nil, url.fragment == nil, let host = url.host?.lowercased(),
              host == "graph.microsoft.com" || host == "www.googleapis.com" ||
                (host.hasSuffix(".up.1drv.com") && request.value(forHTTPHeaderField: "Authorization") == nil) else {
            throw ProviderTransportError.invalidURL
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ProviderTransportError.requestFailed
        }
        guard let http = response as? HTTPURLResponse, data.count <= 1024 * 1024 else {
            throw ProviderTransportError.invalidResponse
        }
        return (data, http)
    }
}
