import Foundation

public struct HTTPRequest: Equatable {
    public var url: URL
    public var referer: URL?

    public init(url: URL, referer: URL? = nil) {
        self.url = url
        self.referer = referer
    }
}

public struct HTTPResponse: Equatable {
    public var statusCode: Int
    public var body: Data

    public init(statusCode: Int, body: Data) {
        self.statusCode = statusCode
        self.body = body
    }
}

public protocol HTTPTransport {
    func send(_ request: HTTPRequest) throws -> HTTPResponse
}

final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private final class ResponseBox {
    var response: HTTPResponse?
    var error: Error?
}

public final class URLSessionTransport: HTTPTransport {
    private let timeout: TimeInterval

    public init(timeout: TimeInterval = 8) {
        self.timeout = timeout
    }

    public func send(_ request: HTTPRequest) throws -> HTTPResponse {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpMaximumConnectionsPerHost = 1

        let delegate = RedirectBlocker()
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        var urlRequest = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        urlRequest.httpMethod = "GET"
        urlRequest.httpShouldHandleCookies = false
        if let referer = request.referer {
            urlRequest.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        }
        urlRequest.setValue("CampusNet-AutoConnect-macOS", forHTTPHeaderField: "User-Agent")

        let semaphore = DispatchSemaphore(value: 0)
        let box = ResponseBox()
        session.dataTask(with: urlRequest) { data, response, error in
            if let error = error {
                box.error = error
            } else if let http = response as? HTTPURLResponse {
                box.response = HTTPResponse(statusCode: http.statusCode, body: data ?? Data())
            } else {
                box.error = CampusNetError.portalUnreachable
            }
            semaphore.signal()
        }.resume()

        if semaphore.wait(timeout: .now() + timeout + 1) == .timedOut {
            session.invalidateAndCancel()
            throw CampusNetError.portalUnreachable
        }
        session.finishTasksAndInvalidate()
        if let error = box.error {
            if error is CampusNetError { throw error }
            throw CampusNetError.portalUnreachable
        }
        guard let response = box.response else {
            throw CampusNetError.portalUnreachable
        }
        return response
    }
}
