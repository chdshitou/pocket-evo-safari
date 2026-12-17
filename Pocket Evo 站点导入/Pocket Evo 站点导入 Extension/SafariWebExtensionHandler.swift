//
//  SafariWebExtensionHandler.swift
//  Pocket Evo 站点导入 Extension
//
//  由 scripts/fix-xcode-native.mjs 在 safari-web-extension-converter 转换后注入。
//  转换器每次都会重新生成这个文件，自定义逻辑必须放在 scripts/safari-native/ 下。
//

import SafariServices
import os.log

private final class TorrentRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let original = task.originalRequest?.url, let target = request.url,
              original.scheme == target.scheme, original.host == target.host,
              original.port == target.port else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// 线程安全的一次性回调门闩，防止超时定时器与 dataTask 回调竞态触发两次 completeRequest。
private final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if completed { return false }
        completed = true
        return true
    }
}

/// 进程级复用的 URLSession 连接池，避免每次请求重建 Session 导致 TCP/TLS 重复握手。
private enum SharedSessions {
    private static let torrentDelegate = TorrentRedirectPolicy()

    private static func makeConfig(maxPerHost: Int) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = maxPerHost
        config.waitsForConnectivity = false
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = 65
        return config
    }

    private static func makeDownloaderConfig(maxPerHost: Int) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = maxPerHost
        config.waitsForConnectivity = false
        config.httpCookieStorage = HTTPCookieStorage.shared
        config.httpShouldSetCookies = true
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = 65
        return config
    }

    static let fetch: URLSession = URLSession(configuration: makeConfig(maxPerHost: 8))
    static let image: URLSession = URLSession(configuration: makeConfig(maxPerHost: 8))
    static let downloader: URLSession = URLSession(configuration: makeDownloaderConfig(maxPerHost: 4))
    static let torrent: URLSession = URLSession(
        configuration: makeConfig(maxPerHost: 6),
        delegate: torrentDelegate,
        delegateQueue: nil
    )
}

class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {

    private let maxBodyBytes = 1_000_000

    func beginRequest(with context: NSExtensionContext) {
        let request = context.inputItems.first as? NSExtensionItem

        let profile: UUID?
        if #available(iOS 17.0, macOS 14.0, *) {
            profile = request?.userInfo?[SFExtensionProfileKey] as? UUID
        } else {
            profile = request?.userInfo?["profile"] as? UUID
        }

        let message: Any?
        if #available(iOS 15.0, macOS 11.0, *) {
            message = request?.userInfo?[SFExtensionMessageKey]
        } else {
            message = request?.userInfo?["message"]
        }

        let respond: ([String: Any]) -> Void = { payload in
            os_log(.default, "PocketEvo native message handled (profile: %@)", profile?.uuidString ?? "none")
            let response = NSExtensionItem()
            if #available(iOS 15.0, macOS 11.0, *) {
                response.userInfo = [SFExtensionMessageKey: payload]
            } else {
                response.userInfo = ["message": payload]
            }
            context.completeRequest(returningItems: [response], completionHandler: nil)
        }

        if let dict = message as? [String: Any], let action = dict["action"] as? String {
            switch action {
            case "fetch", "fetch-image", "fetch-torrent", "fetch-downloader":
                handleFetch(dict, completion: respond)
                return
            case "echo":
                respond(["echo": dict["payload"] ?? NSNull(), "action": "echo"])
                return
            default:
                respond(["echo": message ?? NSNull(), "unknownAction": action])
                return
            }
        }

        respond(["echo": message ?? NSNull()])
    }

    /// 在 appex 内异步发起真实 HTTP 请求。
    /// 不阻塞 beginRequest 线程，允许 Safari 多站搜索真正并发执行并复用 HTTP/2 连接池。
    private func handleFetch(_ dict: [String: Any], completion: @escaping ([String: Any]) -> Void) {
        guard let urlString = dict["url"] as? String, let url = URL(string: urlString),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            completion(["ok": false, "status": -1, "text": "", "error": "invalid url"])
            return
        }

        var request = URLRequest(url: url)
        let action = dict["action"] as? String ?? "fetch"
        let isImage = action == "fetch-image"
        let isTorrent = action == "fetch-torrent"
        let isDownloader = action == "fetch-downloader"
        if isImage {
            let host = url.host?.lowercased() ?? ""
            let referer = host == "doubanio.com" || host.hasSuffix(".doubanio.com")
                ? "https://movie.douban.com/" : "\(url.scheme ?? "https")://\(host)/"
            request.setValue(referer, forHTTPHeaderField: "Referer")
            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        }
        request.httpMethod = (dict["method"] as? String) ?? "GET"
        if let headers = dict["headers"] as? [String: String] {
            for (key, value) in headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }
        let rawTimeout = (dict["timeout"] as? Double) ?? 15
        let timeout = max(2, min(rawTimeout, 60))
        request.timeoutInterval = timeout
        // 站点域的做种统计等会 POST 一个 urlencoded body；下载器域支持 bodyBase64 上传 multipart/form-data
        if let bodyBase64 = dict["bodyBase64"] as? String,
           let decoded = Data(base64Encoded: bodyBase64) {
            request.httpBody = decoded
        } else if let body = dict["body"] as? String {
            request.httpBody = body.data(using: .utf8)
        }

        let session = isTorrent ? SharedSessions.torrent
            : (isImage ? SharedSessions.image
                : (isDownloader ? SharedSessions.downloader : SharedSessions.fetch))
        let gate = OnceGate()
        let maxBytes = self.maxBodyBytes

        var timeoutWork: DispatchWorkItem?
        let task = session.dataTask(with: request) { data, response, error in
            timeoutWork?.cancel()
            guard gate.claim() else { return }

            if let error = error {
                completion(["ok": false, "status": -1, "text": "", "error": error.localizedDescription])
                return
            }

            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            if isTorrent {
                if (300..<400).contains(status), let httpResponse = response as? HTTPURLResponse,
                   let location = httpResponse.value(forHTTPHeaderField: "Location"),
                   let redirect = URL(string: location, relativeTo: httpResponse.url)?.absoluteURL {
                    completion(["ok": false, "status": status, "redirectUrl": redirect.absoluteString])
                    return
                }
                guard (200..<300).contains(status), let torrentData = data,
                      !torrentData.isEmpty, torrentData.count <= 20_000_000 else {
                    completion(["ok": false, "status": status])
                    return
                }
                completion(["ok": true, "status": status, "base64": torrentData.base64EncodedString()])
                return
            }

            if isImage {
                let mime = response?.mimeType?.lowercased() ?? ""
                guard (200..<300).contains(status), mime.hasPrefix("image/"),
                      let imageData = data, !imageData.isEmpty, imageData.count <= 5_000_000 else {
                    completion(["ok": false, "status": status, "error": "invalid image response"])
                    return
                }
                completion(["ok": true, "status": status, "dataUrl": "data:\(mime);base64,\(imageData.base64EncodedString())"])
                return
            }

            let body: String = {
                guard let raw = data, !raw.isEmpty else { return "" }
                if let ianaName = response?.textEncodingName {
                    let cfEnc = CFStringConvertIANACharSetNameToEncoding(ianaName as CFString)
                    if cfEnc != kCFStringEncodingInvalidId {
                        let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
                        if let decoded = String(data: raw, encoding: String.Encoding(rawValue: nsEnc)) {
                            return decoded
                        }
                    }
                }
                return String(data: raw, encoding: .utf8)
                    ?? String(data: raw, encoding: .windowsCP1252)
                    ?? String(data: raw, encoding: .isoLatin1)
                    ?? ""
            }()
            let isTruncated = body.utf8.count > maxBytes
            let text = isTruncated ? (String(body.utf8.prefix(maxBytes)) ?? body) : body
            var result: [String: Any] = ["ok": (200..<300).contains(status), "status": status, "text": text, "truncated": isTruncated]
            if isDownloader, let httpResponse = response as? HTTPURLResponse {
                var respHeaders: [String: String] = [:]
                for (key, value) in httpResponse.allHeaderFields {
                    respHeaders[String(describing: key).lowercased()] = String(describing: value)
                }
                if let sessionId = httpResponse.value(forHTTPHeaderField: "X-Transmission-Session-Id") {
                    respHeaders["x-transmission-session-id"] = sessionId
                }
                result["headers"] = respHeaders
            }
            completion(result)
        }

        let guardItem = DispatchWorkItem {
            guard gate.claim() else { return }
            task.cancel()
            completion(["ok": false, "status": -1, "text": "", "error": "timeout"])
        }
        timeoutWork = guardItem
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout + 1.5, execute: guardItem)
        task.resume()
    }

}
