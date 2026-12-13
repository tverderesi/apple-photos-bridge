import Foundation

#if os(macOS)
/// GET-only adapter for OneDriveReadback's preauthorized content redirect.
public final class OneDriveContentHTTPS {
    private let session = ProviderHTTPS.makeSession()

    public init() {}

    deinit { session.invalidateAndCancel() }

    public func open(_ request: URLRequest) async throws -> OneDriveContentStream {
        let safe = try Self.contentRequest(request)
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: safe)
        } catch {
            try Task.checkCancellation()
            throw ProviderTransportError.requestFailed
        }

        // Keep the ephemeral session alive until the stream is released.
        let lifetime = ContentReadLifetime { [self] in
            bytes.task.cancel()
            _ = self.session
        }
        guard let http = response as? HTTPURLResponse else {
            lifetime.close()
            throw ProviderTransportError.invalidResponse
        }
        if http.statusCode != 200 {
            lifetime.close()
            return OneDriveContentStream(statusCode: http.statusCode, next: { _ in nil }, close: {})
        }
        let reader = ContentChunkReader(bytes.makeAsyncIterator(), lifetime: lifetime)
        return OneDriveContentStream(statusCode: http.statusCode,
                                     next: { try await reader.next($0) }, close: { lifetime.close() })
    }

    static func contentRequest(_ input: URLRequest) throws -> URLRequest {
        guard let url = input.url, url.scheme == "https", url.port == nil,
              url.user == nil, url.password == nil, url.fragment == nil,
              let host = url.host?.lowercased(), host.hasSuffix(".files.1drv.com"),
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
                  !label.isEmpty && label.utf8.allSatisfy {
                      (97...122).contains($0) || (48...57).contains($0) || $0 == 45
                  }
              }),
              input.httpMethod == "GET", input.httpBody == nil, input.httpBodyStream == nil,
              input.value(forHTTPHeaderField: "Authorization") == nil,
              input.value(forHTTPHeaderField: "Cookie") == nil else {
            throw ProviderTransportError.invalidURL
        }
        // Do not propagate any caller-supplied headers, including Range and Referer.
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpShouldHandleCookies = false
        return request
    }
}

final class ContentReadLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var cancel: (() -> Void)?

    init(cancel: @escaping () -> Void) { self.cancel = cancel }
    deinit { close() }

    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancel == nil
    }

    func close() {
        lock.lock()
        let action = cancel
        cancel = nil
        lock.unlock()
        action?()
    }
}

actor ContentChunkReader<Iterator: AsyncIteratorProtocol> where Iterator.Element == UInt8 {
    private var iterator: Iterator
    private let lifetime: ContentReadLifetime
    private var reading = false
    private var ended = false

    init(_ iterator: Iterator, lifetime: ContentReadLifetime) {
        self.iterator = iterator
        self.lifetime = lifetime
    }

    func next(_ limit: Int) async throws -> Data? {
        guard (1...(64 * 1024)).contains(limit), !reading else { throw ProviderTransportError.invalidResponse }
        try Task.checkCancellation()
        guard !lifetime.isClosed else { throw CancellationError() }
        if ended { return nil }
        reading = true
        defer { reading = false }
        var cursor = iterator
        var result = Data()
        result.reserveCapacity(limit)
        let lifetime = self.lifetime
        do {
            try await withTaskCancellationHandler {
                while result.count < limit {
                    try Task.checkCancellation()
                    guard !lifetime.isClosed else { throw CancellationError() }
                    guard let byte = try await cursor.next() else {
                        ended = true
                        break
                    }
                    result.append(byte)
                }
                try Task.checkCancellation()
                guard !lifetime.isClosed else { throw CancellationError() }
            } onCancel: {
                lifetime.close()
            }
        } catch {
            let cancelled = Task.isCancelled || lifetime.isClosed || error is CancellationError
            lifetime.close()
            if cancelled { throw CancellationError() }
            // Underlying errors can contain preauthorized URLs. Do not return them.
            throw ProviderTransportError.requestFailed
        }
        iterator = cursor
        return result.isEmpty ? nil : result
    }
}
#endif
