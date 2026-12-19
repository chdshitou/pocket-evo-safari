//
//  ViewController.swift
//  Pocket Evo
//
//  iOS 宿主 App：直接内嵌加载 Pocket Evo 主界面（window.html），
//  并通过 WKURLSchemeHandler + WKScriptMessageHandler 提供原生持久化存储、
//  无 CORS 限制的 URLSession 网络桥接、外部链接跳转与原生文件分享能力。
//

import UIKit
import SwiftUI
import WebKit

/// 将 pocketevo://app/... 映射到内嵌扩展包（PlugIns/Pocket Evo Extension.appex）中的前端资源，
/// 避开 file:// 下 ES Module 的 CORS 限制，同时无需在主 App 中重复打包静态文件。
private final class PocketEvoSchemeHandler: NSObject, WKURLSchemeHandler {
    private let baseURL: URL

    init(baseURL: URL) {
        self.baseURL = baseURL
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(NSError(domain: "PocketEvo", code: 400))
            return
        }
        var relPath = url.path
        while relPath.hasPrefix("/") { relPath.removeFirst() }
        if relPath.isEmpty { relPath = "window.html" }

        let fileURL = baseURL.appendingPathComponent(relPath).standardizedFileURL
        guard fileURL.path.hasPrefix(baseURL.standardizedFileURL.path),
              let data = try? Data(contentsOf: fileURL) else {
            let notFound = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain; charset=utf-8"])!
            urlSchemeTask.didReceive(notFound)
            urlSchemeTask.didReceive(Data("Not Found: \(relPath)".utf8))
            urlSchemeTask.didFinish()
            return
        }

        let mime = Self.mimeType(for: fileURL.pathExtension.lowercased())
        let headers: [String: String] = [
            "Content-Type": mime,
            "Content-Length": String(data.count),
            "Cache-Control": "no-cache",
        ]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    private static func mimeType(for ext: String) -> String {
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "ico": return "image/x-icon"
        case "woff2": return "font/woff2"
        default: return "application/octet-stream"
        }
    }
}

/// 线程安全的文件型键值存储（Application Support/pocket-evo-storage.json），无 5MB localStorage 上限。
private final class PocketStorageStore {
    private let queue = DispatchQueue(label: "local.pocketevo.ios.storage")
    private let fileURL: URL
    private var cache: [String: Any]

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("PocketEvo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("storage.json")
        if let data = try? Data(contentsOf: self.fileURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            self.cache = obj
        } else {
            self.cache = [:]
        }
    }

    func get(keys: Any?) -> [String: Any] {
        queue.sync {
            if keys == nil || keys is NSNull {
                return cache
            }
            if let key = keys as? String {
                if let val = cache[key] { return [key: val] }
                return [:]
            }
            if let list = keys as? [String] {
                var out: [String: Any] = [:]
                for key in list {
                    if let val = cache[key] { out[key] = val }
                }
                return out
            }
            if let defaults = keys as? [String: Any] {
                var out = defaults
                for key in defaults.keys {
                    if let val = cache[key] { out[key] = val }
                }
                return out
            }
            return [:]
        }
    }

    func set(items: [String: Any]) {
        queue.sync {
            for (k, v) in items {
                cache[k] = v
            }
            persistLocked()
        }
    }

    func remove(keys: [String]) {
        queue.sync {
            for k in keys {
                cache.removeValue(forKey: k)
            }
            persistLocked()
        }
    }

    private func persistLocked() {
        guard JSONSerialization.isValidJSONObject(cache),
              let data = try? JSONSerialization.data(withJSONObject: cache) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

private final class IosRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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

private enum IosSessions {
    private static let torrentDelegate = IosRedirectPolicy()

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

    static let general = URLSession(configuration: makeConfig(maxPerHost: 8))
    static let torrent = URLSession(configuration: makeConfig(maxPerHost: 6), delegate: torrentDelegate, delegateQueue: nil)
}

class ViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {

    @IBOutlet var webView: WKWebView!
    private var appWebView: WKWebView!
    private let storage = PocketStorageStore()
    private let maxBodyBytes = 1_000_000

    private var appexResourcesURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("PlugIns/Pocket Evo Extension.appex", isDirectory: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        // 移除 Storyboard 默认 WebView，使用带自定义 Scheme 与 JS 桥接的 WKWebView
        if let legacy = self.webView {
            legacy.removeFromSuperview()
        }

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.setURLSchemeHandler(PocketEvoSchemeHandler(baseURL: appexResourcesURL), forURLScheme: "pocketevo")

        let controller = config.userContentController
        controller.add(self, name: "pocketBridge")
        controller.add(self, name: "pocketEvoEngine")

        // 注入 Chrome 扩展 API 垫片（storage / sendNativeMessage / sendMessage / 跨域 fetch 代理 / 分享导出）
        let manifestJSON = loadManifestJSONString()
        let shimScript = WKUserScript(
            source: Self.buildShimScript(manifestJSON: manifestJSON),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        controller.addUserScript(shimScript)

        // 复用扩展包内的 background.js 处理豆瓣 / TMDB / OMDb / 影评评分等消息，零重复维护
        let bgURL = appexResourcesURL.appendingPathComponent("assets/background.js")
        if let bgSource = try? String(contentsOf: bgURL, encoding: .utf8), !bgSource.isEmpty {
            let bgScript = WKUserScript(source: bgSource, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            controller.addUserScript(bgScript)
        }

        let wv = WKWebView(frame: view.bounds, configuration: config)
        wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        wv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.isOpaque = false
        wv.backgroundColor = .systemBackground
        wv.scrollView.backgroundColor = .systemBackground
        wv.scrollView.isScrollEnabled = true
        wv.scrollView.bounces = true
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.allowsBackForwardNavigationGestures = false
        wv.isHidden = true
        view.addSubview(wv)
        self.appWebView = wv
        self.webView = wv
        EvoEngineService.shared.attach(webView: wv)

        let host = UIHostingController(rootView: PocketEvoRootView(engine: EvoEngineService.shared))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        if let url = URL(string: "pocketevo://app/ios-engine.html") {
            wv.load(URLRequest(url: url))
        }
    }

    private func loadManifestJSONString() -> String {
        let url = appexResourcesURL.appendingPathComponent("manifest.json")
        if let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty {
            return text
        }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        return "{\"name\":\"Pocket Evo\",\"version\":\"\(version)\",\"manifest_version\":3}"
    }

    // 外部 http(s) 链接交由系统 Safari 打开，不替换主 App 页面
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // 处理 target="_blank" 弹窗链接
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
        return nil
    }

    // 支持页面内 window.alert / confirm / prompt（删除站点、加密备份密码等）
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "确定", style: .destructive) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = defaultText
            field.isSecureTextEntry = prompt.contains("密码")
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
            completionHandler(alert.textFields?.first?.text ?? "")
        })
        present(alert, animated: true)
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "pocketEvoEngine" {
            EvoEngineService.shared.handleBridgeMessage(message.body)
            return
        }
        guard let body = message.body as? [String: Any],
              let id = body["id"] as? String,
              let op = body["op"] as? String else { return }

        let payload = body["payload"] as? [String: Any] ?? [:]

        switch op {
        case "storage.get":
            let result = storage.get(keys: payload["keys"])
            reply(id: id, ok: true, data: result)

        case "storage.set":
            let items = payload["items"] as? [String: Any] ?? [:]
            storage.set(items: items)
            reply(id: id, ok: true, data: [:])

        case "storage.remove":
            let keys = payload["keys"] as? [String] ?? []
            storage.remove(keys: keys)
            reply(id: id, ok: true, data: [:])

        case "native":
            handleNativeMessage(payload) { [weak self] result in
                self?.reply(id: id, ok: true, data: result)
            }

        case "httpFetch":
            handleProxyFetch(payload) { [weak self] result, error in
                if let error = error {
                    self?.reply(id: id, ok: false, data: ["error": error])
                } else {
                    self?.reply(id: id, ok: true, data: result ?? [:])
                }
            }

        case "openUrl":
            if let urlStr = payload["url"] as? String, let url = URL(string: urlStr) {
                DispatchQueue.main.async {
                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                }
            }
            reply(id: id, ok: true, data: [:])

        case "shareFile":
            let filename = (payload["filename"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "pocket-evo-backup.json"
            let content = payload["content"] as? String ?? ""
            DispatchQueue.main.async { [weak self] in
                self?.presentShareSheet(filename: filename, content: content)
            }
            reply(id: id, ok: true, data: [:])

        default:
            reply(id: id, ok: false, data: ["error": "unknown op: \(op)"])
        }
    }

    private func presentShareSheet(filename: String, content: String) {
        let safeName = filename.replacingOccurrences(of: "/", with: "_")
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
        do {
            try content.write(to: tmpURL, atomically: true, encoding: .utf8)
            let vc = UIActivityViewController(activityItems: [tmpURL], applicationActivities: nil)
            if let pop = vc.popoverPresentationController {
                pop.sourceView = view
                pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            }
            present(vc, animated: true)
        } catch {
            // 忽略写入失败
        }
    }

    private func reply(id: String, ok: Bool, data: Any) {
        let envelope: [String: Any] = ["id": id, "ok": ok, "data": data]
        guard JSONSerialization.isValidJSONObject(envelope),
              let jsonData = try? JSONSerialization.data(withJSONObject: envelope),
              let jsonStr = String(data: jsonData, encoding: .utf8) else { return }
        DispatchQueue.main.async { [weak self] in
            self?.appWebView?.evaluateJavaScript("window.__pocketBridgeResolve && window.__pocketBridgeResolve(\(jsonStr));", completionHandler: nil)
        }
    }

    // MARK: - 原生网络桥接（与 SafariWebExtensionHandler 保持一致）

    private func handleNativeMessage(_ dict: [String: Any], completion: @escaping ([String: Any]) -> Void) {
        let action = dict["action"] as? String ?? ""
        if action == "echo" {
            completion(["echo": dict["payload"] ?? NSNull(), "action": "echo"])
            return
        }
        guard ["fetch", "fetch-image", "fetch-torrent", "fetch-downloader"].contains(action) else {
            completion(["echo": dict, "unknownAction": action])
            return
        }
        guard let urlString = dict["url"] as? String, let url = URL(string: urlString),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            completion(["ok": false, "status": -1, "text": "", "error": "invalid url"])
            return
        }

        let isImage = action == "fetch-image"
        let isTorrent = action == "fetch-torrent"
        let isDownloader = action == "fetch-downloader"
        let timeoutSec = max(1.0, min((dict["timeout"] as? Double) ?? 20.0, 60.0))

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSec)
        req.httpMethod = (dict["method"] as? String) ?? "GET"
        req.httpShouldHandleCookies = false
        if let headers = dict["headers"] as? [String: String] {
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        }
        if let bodyBase64 = dict["bodyBase64"] as? String, !bodyBase64.isEmpty,
           let decoded = Data(base64Encoded: bodyBase64) {
            req.httpBody = decoded
        } else if let bodyStr = dict["body"] as? String, !bodyStr.isEmpty {
            req.httpBody = bodyStr.data(using: .utf8)
        }
        if req.value(forHTTPHeaderField: "User-Agent") == nil {
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        }
        if isImage && req.value(forHTTPHeaderField: "Referer") == nil {
            req.setValue("https://movie.douban.com/", forHTTPHeaderField: "Referer")
        }

        let session = isTorrent ? IosSessions.torrent : IosSessions.general
        let task = session.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            if let error = error {
                completion(["ok": false, "status": -1, "text": "", "error": error.localizedDescription])
                return
            }
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            let ok = (200...299).contains(status)
            let raw = data ?? Data()

            if isImage {
                let mime = (http?.value(forHTTPHeaderField: "Content-Type") ?? "image/jpeg")
                    .split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "image/jpeg"
                if !ok || !mime.lowercased().hasPrefix("image/") || raw.isEmpty || raw.count > 5_000_000 {
                    completion(["ok": false, "status": status, "error": "invalid image"])
                    return
                }
                completion(["ok": true, "status": status, "dataUrl": "data:\(mime);base64,\(raw.base64EncodedString())"])
                return
            }

            if isTorrent {
                let contentType = http?.value(forHTTPHeaderField: "Content-Type") ?? ""
                let disposition = http?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
                if !ok || raw.isEmpty || raw.count > 10_000_000 {
                    completion(["ok": false, "status": status, "contentType": contentType, "error": "HTTP \(status)"])
                    return
                }
                completion([
                    "ok": true,
                    "status": status,
                    "contentType": contentType,
                    "disposition": disposition,
                    "base64": raw.base64EncodedString(),
                ])
                return
            }

            let truncated = raw.count > self.maxBodyBytes
            let slice = truncated ? raw.prefix(self.maxBodyBytes) : raw
            let text: String = {
                if let ianaName = response?.textEncodingName {
                    let cfEnc = CFStringConvertIANACharSetNameToEncoding(ianaName as CFString)
                    if cfEnc != kCFStringEncodingInvalidId {
                        let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
                        if let decoded = String(data: slice, encoding: String.Encoding(rawValue: nsEnc)) {
                            return decoded
                        }
                    }
                }
                return String(data: slice, encoding: .utf8)
                    ?? String(data: slice, encoding: .windowsCP1252)
                    ?? String(data: slice, encoding: .isoLatin1)
                    ?? ""
            }()
            var result: [String: Any] = ["ok": ok, "status": status, "text": text, "truncated": truncated]
            if isDownloader, let http = http {
                var respHeaders: [String: String] = [:]
                for (key, value) in http.allHeaderFields {
                    respHeaders[String(describing: key).lowercased()] = String(describing: value)
                }
                if let sid = http.value(forHTTPHeaderField: "X-Transmission-Session-Id") {
                    respHeaders["x-transmission-session-id"] = sid
                }
                result["headers"] = respHeaders
            }
            completion(result)
        }
        task.resume()
    }

    private func handleProxyFetch(_ dict: [String: Any], completion: @escaping ([String: Any]?, String?) -> Void) {
        guard let urlString = dict["url"] as? String, let url = URL(string: urlString),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            completion(nil, "invalid url")
            return
        }
        let timeoutSec = max(1.0, min((dict["timeout"] as? Double) ?? 20.0, 60.0))
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSec)
        req.httpMethod = (dict["method"] as? String) ?? "GET"
        req.httpShouldHandleCookies = false
        if let headers = dict["headers"] as? [String: String] {
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        }
        if let bodyBase64 = dict["bodyBase64"] as? String, let decoded = Data(base64Encoded: bodyBase64) {
            req.httpBody = decoded
        } else if let bodyStr = dict["body"] as? String {
            req.httpBody = bodyStr.data(using: .utf8)
        }
        if req.value(forHTTPHeaderField: "User-Agent") == nil {
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        }

        let task = IosSessions.general.dataTask(with: req) { data, response, error in
            if let error = error {
                completion(nil, error.localizedDescription)
                return
            }
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            var respHeaders: [String: String] = [:]
            if let all = http?.allHeaderFields {
                for (k, v) in all {
                    respHeaders[String(describing: k).lowercased()] = String(describing: v)
                }
            }
            let raw = data ?? Data()
            completion([
                "ok": (200...299).contains(status),
                "status": status,
                "url": http?.url?.absoluteString ?? urlString,
                "headers": respHeaders,
                "bodyBase64": raw.base64EncodedString(),
            ], nil)
        }
        task.resume()
    }

    // MARK: - 注入到 WKWebView 的 Chrome 扩展 API 垫片

    private static func buildShimScript(manifestJSON: String) -> String {
        return """
        (function() {
          if (window.__POCKET_EVO_IOS_APP__) return;
          window.__POCKET_EVO_IOS_APP__ = true;
          document.documentElement.dataset.platform = 'ios-app';

          const manifest = \(manifestJSON);
          const pending = new Map();
          let seq = 0;

          window.__pocketBridgeResolve = function(envelope) {
            const entry = pending.get(envelope.id);
            if (!entry) return;
            pending.delete(envelope.id);
            if (envelope.ok) entry.resolve(envelope.data);
            else entry.reject(new Error((envelope.data && envelope.data.error) || 'native bridge error'));
          };

          function callBridge(op, payload) {
            return new Promise(function(resolve, reject) {
              const id = 'b_' + (++seq);
              pending.set(id, { resolve: resolve, reject: reject });
              window.webkit.messageHandlers.pocketBridge.postMessage({ id: id, op: op, payload: payload || {} });
            });
          }

          function b64ToBytes(b64) {
            const bin = atob(b64 || '');
            const bytes = new Uint8Array(bin.length);
            for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
            return bytes;
          }

          function bytesToB64(bytes) {
            let bin = '';
            const chunk = 0x8000;
            for (let i = 0; i < bytes.length; i += chunk) {
              bin += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
            }
            return btoa(bin);
          }

          // 代理外部 http(s) fetch 到 Swift URLSession，解决豆瓣 / TMDB / OMDb / 下载器跨域限制
          const origFetch = window.fetch.bind(window);
          window.fetch = async function(input, init) {
            const url = typeof input === 'string' ? input : (input && input.url ? input.url : String(input));
            if (!/^https?:\\/\\//i.test(url)) return origFetch(input, init);
            const opts = init || {};
            const headers = {};
            if (opts.headers) {
              if (opts.headers instanceof Headers) {
                opts.headers.forEach(function(v, k) { headers[k] = v; });
              } else if (Array.isArray(opts.headers)) {
                opts.headers.forEach(function(pair) { headers[String(pair[0])] = String(pair[1]); });
              } else {
                Object.keys(opts.headers).forEach(function(k) { headers[k] = String(opts.headers[k]); });
              }
            }
            if (opts.referrer && !headers['Referer'] && !headers['referer']) {
              headers['Referer'] = String(opts.referrer);
            }
            const payload = {
              url: url,
              method: (opts.method || 'GET').toUpperCase(),
              headers: headers,
              timeout: 25,
            };
            if (opts.body != null) {
              if (typeof opts.body === 'string') {
                payload.body = opts.body;
              } else if (opts.body instanceof URLSearchParams) {
                payload.body = opts.body.toString();
                if (!headers['Content-Type'] && !headers['content-type']) {
                  headers['Content-Type'] = 'application/x-www-form-urlencoded;charset=UTF-8';
                }
              } else if (opts.body instanceof FormData) {
                const boundary = '----PocketEvoBoundary' + Math.random().toString(36).slice(2);
                const chunks = [];
                const enc = new TextEncoder();
                for (const pair of opts.body.entries()) {
                  const key = pair[0];
                  const val = pair[1];
                  if (val instanceof Blob) {
                    const name = (val && val.name) ? val.name : 'file.torrent';
                    const type = val.type || 'application/octet-stream';
                    chunks.push(enc.encode('--' + boundary + '\\r\\nContent-Disposition: form-data; name="' + key + '"; filename="' + name + '"\\r\\nContent-Type: ' + type + '\\r\\n\\r\\n'));
                    chunks.push(new Uint8Array(await val.arrayBuffer()));
                    chunks.push(enc.encode('\\r\\n'));
                  } else {
                    chunks.push(enc.encode('--' + boundary + '\\r\\nContent-Disposition: form-data; name="' + key + '"\\r\\n\\r\\n' + String(val) + '\\r\\n'));
                  }
                }
                chunks.push(enc.encode('--' + boundary + '--\\r\\n'));
                const total = chunks.reduce(function(sum, c) { return sum + c.length; }, 0);
                const merged = new Uint8Array(total);
                let offset = 0;
                for (const c of chunks) { merged.set(c, offset); offset += c.length; }
                payload.bodyBase64 = bytesToB64(merged);
                headers['Content-Type'] = 'multipart/form-data; boundary=' + boundary;
              } else if (opts.body instanceof Blob) {
                payload.bodyBase64 = bytesToB64(new Uint8Array(await opts.body.arrayBuffer()));
              } else if (opts.body instanceof ArrayBuffer) {
                payload.bodyBase64 = bytesToB64(new Uint8Array(opts.body));
              } else if (ArrayBuffer.isView(opts.body)) {
                payload.bodyBase64 = bytesToB64(new Uint8Array(opts.body.buffer, opts.body.byteOffset, opts.body.byteLength));
              }
            }
            const res = await callBridge('httpFetch', payload);
            const bytes = b64ToBytes(res.bodyBase64);
            const respHeaders = new Headers(res.headers || {});
            return {
              ok: !!res.ok,
              status: res.status || 0,
              statusText: '',
              url: res.url || url,
              headers: respHeaders,
              text: async function() { return new TextDecoder('utf-8').decode(bytes); },
              json: async function() { return JSON.parse(new TextDecoder('utf-8').decode(bytes)); },
              arrayBuffer: async function() { return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength); },
              blob: async function() { return new Blob([bytes], { type: respHeaders.get('content-type') || 'application/octet-stream' }); },
            };
          };

          // 拦截备份文件 <a download> 点击，改为调起 iOS 原生分享面板保存文件
          const origClick = HTMLAnchorElement.prototype.click;
          HTMLAnchorElement.prototype.click = function() {
            if (this.hasAttribute('download') && typeof this.href === 'string' && this.href.startsWith('blob:')) {
              const filename = this.getAttribute('download') || 'pocket-evo-backup.json';
              const href = this.href;
              origFetch(href).then(function(r) { return r.text(); }).then(function(text) {
                callBridge('shareFile', { filename: filename, content: text });
              }).catch(function() {});
              return;
            }
            return origClick.apply(this, arguments);
          };

          const sessionStore = Object.create(null);
          const messageListeners = [];

          const chromeShim = {
            runtime: {
              lastError: null,
              getManifest: function() { return manifest; },
              getURL: function(path) {
                return 'pocketevo://app/' + String(path || '').replace(/^\\/+/, '');
              },
              onInstalled: { addListener: function() {} },
              onStartup: { addListener: function() {} },
              onMessage: {
                addListener: function(fn) {
                  if (typeof fn === 'function') messageListeners.push(fn);
                },
              },
              sendMessage: function(message, callback) {
                return new Promise(function(resolve) {
                  let done = false;
                  const respond = function(val) {
                    if (done) return;
                    done = true;
                    if (typeof callback === 'function') callback(val);
                    resolve(val);
                  };
                  let handledAsync = false;
                  for (const fn of messageListeners) {
                    try {
                      if (fn(message, {}, respond) === true) handledAsync = true;
                    } catch (_) {}
                  }
                  if (!handledAsync && !done) respond(undefined);
                });
              },
              sendNativeMessage: function(appId, message, callback) {
                const p = callBridge('native', message);
                if (typeof callback === 'function') {
                  p.then(function(res) { callback(res); }, function(err) {
                    chromeShim.runtime.lastError = { message: String(err && err.message || err) };
                    callback(undefined);
                    chromeShim.runtime.lastError = null;
                  });
                }
                return p;
              },
            },
            storage: {
              local: {
                get: function(keys, cb) {
                  const p = callBridge('storage.get', { keys: keys === undefined ? null : keys });
                  if (typeof cb === 'function') p.then(cb);
                  return p;
                },
                set: function(items, cb) {
                  const p = callBridge('storage.set', { items: items || {} }).then(function() {});
                  if (typeof cb === 'function') p.then(cb);
                  return p;
                },
                remove: function(keys, cb) {
                  const list = Array.isArray(keys) ? keys : [String(keys)];
                  const p = callBridge('storage.remove', { keys: list }).then(function() {});
                  if (typeof cb === 'function') p.then(cb);
                  return p;
                },
              },
              session: {
                get: function(keys) {
                  if (keys == null) return Promise.resolve(Object.assign({}, sessionStore));
                  const list = Array.isArray(keys) ? keys : (typeof keys === 'string' ? [keys] : Object.keys(keys));
                  const out = {};
                  for (const k of list) if (k in sessionStore) out[k] = sessionStore[k];
                  return Promise.resolve(out);
                },
                set: function(items) {
                  Object.assign(sessionStore, items || {});
                  return Promise.resolve();
                },
                remove: function(keys) {
                  const list = Array.isArray(keys) ? keys : [String(keys)];
                  for (const k of list) delete sessionStore[k];
                  return Promise.resolve();
                },
              },
            },
            tabs: {
              query: function() { return Promise.resolve([]); },
              create: function(opts) {
                const url = opts && opts.url ? String(opts.url) : '';
                if (/^https?:\\/\\//i.test(url)) {
                  callBridge('openUrl', { url: url }).catch(function() {});
                } else if (url.includes('#')) {
                  window.location.hash = url.slice(url.indexOf('#'));
                }
                return Promise.resolve({ id: 1, url: url });
              },
            },
            permissions: {
              contains: function() { return Promise.resolve(true); },
              request: function() { return Promise.resolve(true); },
              getAll: function() { return Promise.resolve({ origins: ['<all_urls>'], permissions: [] }); },
            },
            cookies: {
              getAll: function() { return Promise.resolve([]); },
              getAllCookieStores: function() { return Promise.resolve([]); },
            },
            bookmarks: { getTree: function() { return Promise.resolve([]); } },
            history: { search: function() { return Promise.resolve([]); } },
          };

          window.chrome = chromeShim;
          window.browser = chromeShim;
        })();
        """
    }
}
