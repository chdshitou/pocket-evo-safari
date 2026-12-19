//
//  EvoEngineService.swift
//  Pocket Evo
//

import Foundation
import WebKit
import Combine

@MainActor
final class EvoEngineService: ObservableObject {
    static let shared = EvoEngineService()

    @Published var isReady = false
    @Published var sites: [EvoSite] = []
    @Published var presets: [EvoPreset] = []
    @Published var servers: [EvoDownloaderServer] = []
    @Published var logs: [EvoLogEntry] = []
    @Published var catalogTotal = 0

    @Published var mediaGroups: [EvoMediaGroup] = []
    @Published var searchErrors: [EvoSearchError] = []
    @Published var isSearching = false
    @Published var searchProgress: (done: Int, total: Int) = (0, 0)

    @Published var isReadingSites = false
    @Published var readProgress: (done: Int, total: Int) = (0, 0)

    @Published var toastMessage: String?
    @Published var errorMessage: String?

    private weak var webView: WKWebView?
    private var pendingCalls: [String: CheckedContinuation<Data, Error>] = [:]
    private let decoder = JSONDecoder()

    private init() {}

    func attach(webView: WKWebView) {
        self.webView = webView
    }

    func handleBridgeMessage(_ body: Any) {
        guard let dict = body as? [String: Any] else { return }
        if let event = dict["event"] as? String {
            let payload = dict["payload"] as? [String: Any] ?? [:]
            switch event {
            case "engineReady":
                isReady = true
                Task { await bootstrap() }
            case "searchProgress":
                searchProgress = (payload["done"] as? Int ?? 0, payload["total"] as? Int ?? 0)
            case "readProgress":
                readProgress = (payload["done"] as? Int ?? 0, payload["total"] as? Int ?? 0)
            case "logUpdated":
                if let rawLogs = payload["logs"],
                   let data = try? JSONSerialization.data(withJSONObject: rawLogs),
                   let parsed = try? decoder.decode([EvoLogEntry].self, from: data) {
                    logs = parsed
                }
            default:
                break
            }
            return
        }

        guard let id = dict["id"] as? String,
              let cont = pendingCalls.removeValue(forKey: id) else { return }
        let ok = dict["ok"] as? Bool ?? false
        if ok {
            let rawData = dict["data"] ?? NSNull()
            if JSONSerialization.isValidJSONObject(rawData),
               let json = try? JSONSerialization.data(withJSONObject: rawData) {
                cont.resume(returning: json)
            } else if let str = rawData as? String, let data = str.data(using: .utf8) {
                cont.resume(returning: data)
            } else {
                cont.resume(returning: Data("{}".utf8))
            }
        } else {
            let errText = (dict["error"] as? String) ?? "未知错误"
            cont.resume(throwing: NSError(domain: "PocketEvo", code: 1, userInfo: [NSLocalizedDescriptionKey: errText]))
        }
    }

    private func callRaw(_ method: String, params: [String: Any] = [:]) async throws -> Data {
        guard let webView = webView else {
            throw NSError(domain: "PocketEvo", code: 2, userInfo: [NSLocalizedDescriptionKey: "引擎未初始化"])
        }
        let callId = UUID().uuidString
        let paramsData = try JSONSerialization.data(withJSONObject: params)
        let paramsJson = String(data: paramsData, encoding: .utf8) ?? "{}"

        return try await withCheckedThrowingContinuation { continuation in
            pendingCalls[callId] = continuation
            webView.callAsyncJavaScript(
                "if (!window.__EVO_ENGINE__) { throw new Error('引擎尚未就绪'); } window.__EVO_ENGINE__.call(id, method, paramsJson);",
                arguments: [
                    "id": callId,
                    "method": method,
                    "paramsJson": paramsJson,
                ],
                in: nil,
                in: .page
            ) { [weak self] result in
                if case .failure(let err) = result {
                    let nsErr = err as NSError
                    let jsMsg = (nsErr.userInfo["WKJavaScriptExceptionMessage"] as? String) ?? err.localizedDescription
                    let wrapped = NSError(domain: "PocketEvo", code: nsErr.code, userInfo: [NSLocalizedDescriptionKey: jsMsg])
                    Task { @MainActor in
                        if let c = self?.pendingCalls.removeValue(forKey: callId) {
                            c.resume(throwing: wrapped)
                        }
                    }
                }
            }
        }
    }

    private func call<T: Decodable>(_ method: String, params: [String: Any] = [:], as type: T.Type) async throws -> T {
        let data = try await callRaw(method, params: params)
        return try decoder.decode(T.self, from: data)
    }

    func showToast(_ msg: String) {
        toastMessage = msg
        Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if toastMessage == msg { toastMessage = nil }
        }
    }

    func bootstrap() async {
        struct BootstrapPayload: Decodable {
            var sites: [EvoSite]
            var presets: [EvoPreset]
            var servers: [EvoDownloaderServer]
            var logs: [EvoLogEntry]
            var catalogTotal: Int
        }
        do {
            let res = try await call("bootstrap", as: BootstrapPayload.self)
            sites = res.sites
            presets = res.presets
            servers = res.servers
            logs = res.logs
            catalogTotal = res.catalogTotal
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func search(keyword: String, siteIds: [String]?) async {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        searchProgress = (0, siteIds?.count ?? sites.filter(\.enabled).count)
        searchErrors = []
        struct SearchPayload: Decodable {
            var groups: [EvoMediaGroup]
            var errors: [EvoSearchError]
        }
        do {
            var params: [String: Any] = ["keyword": q]
            if let siteIds { params["siteIds"] = siteIds }
            let res = try await call("search", params: params, as: SearchPayload.self)
            mediaGroups = res.groups
            searchErrors = res.errors
        } catch {
            errorMessage = error.localizedDescription
        }
        isSearching = false
    }

    func readSite(_ siteId: String) async {
        struct ReadRes: Decodable { var site: EvoSite; var ok: Bool; var error: String? }
        do {
            let res = try await call("readSite", params: ["siteId": siteId], as: ReadRes.self)
            if let idx = sites.firstIndex(where: { $0.id == siteId }) {
                sites[idx] = res.site
            }
            showToast(res.ok ? "\(res.site.name) 读取成功" : "\(res.site.name): \(res.error ?? "失败")")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func readAllSites(onlyStale: Bool) async {
        guard !isReadingSites else { return }
        isReadingSites = true
        readProgress = (0, sites.filter(\.enabled).count)
        struct ReadAllRes: Decodable { var sites: [EvoSite]; var okCount: Int; var total: Int }
        do {
            let res = try await call("readAllSites", params: ["onlyStale": onlyStale], as: ReadAllRes.self)
            sites = res.sites
            showToast("读取完成：成功 \(res.okCount)/\(res.total)")
        } catch {
            errorMessage = error.localizedDescription
        }
        isReadingSites = false
    }

    func toggleSite(_ siteId: String, enabled: Bool) async {
        do {
            sites = try await call("toggleSite", params: ["siteId": siteId, "enabled": enabled], as: [EvoSite].self)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteSite(_ siteId: String) async {
        do {
            sites = try await call("deleteSite", params: ["siteId": siteId], as: [EvoSite].self)
            showToast("已删除站点")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveSite(_ dict: [String: Any]) async -> Bool {
        do {
            sites = try await call("saveSite", params: ["site": dict], as: [EvoSite].self)
            showToast("已保存站点")
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func savePresets(_ next: [EvoPreset]) async {
        presets = next
        if let data = try? JSONEncoder().encode(next),
           let arr = try? JSONSerialization.jsonObject(with: data) {
            _ = try? await callRaw("savePresets", params: ["presets": arr])
        }
    }

    func pushTorrent(hit: EvoHit, serverId: String, savePath: String) async -> Bool {
        guard let url = hit.downloadUrl ?? Optional(hit.link) else { return false }
        do {
            let _ = try await callRaw("pushTorrent", params: [
                "serverId": serverId,
                "savePath": savePath,
                "url": url,
                "siteId": hit.siteId,
                "title": hit.title,
            ])
            showToast("已推送到下载器")
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func saveServers(_ next: [EvoDownloaderServer]) async {
        servers = next
        if let data = try? JSONEncoder().encode(next),
           let arr = try? JSONSerialization.jsonObject(with: data) {
            _ = try? await callRaw("saveServers", params: ["servers": arr])
            showToast("已保存下载器配置")
        }
    }

    func testDownloader(_ server: EvoDownloaderServer) async {
        struct TestRes: Decodable {
            var ok: Bool?
            var message: String?
            var error: String?
        }
        guard let data = try? JSONEncoder().encode(server),
              let dict = try? JSONSerialization.jsonObject(with: data) else { return }
        do {
            let res = try await call("testDownloader", params: ["server": dict], as: TestRes.self)
            let msg = res.message ?? res.error ?? (res.ok == true ? "已连接" : "无响应")
            showToast(res.ok == true ? "连接成功：\(msg)" : "连接失败：\(msg)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func listCatalog(query: String) async -> [EvoCatalogRecord] {
        (try? await call("listCatalog", params: ["query": query], as: [EvoCatalogRecord].self)) ?? []
    }

    func addCustomCatalog(name: String, host: String, schema: String, tags: String) async -> Bool {
        do {
            _ = try await callRaw("addCustomCatalog", params: ["name": name, "host": host, "schema": schema, "tags": tags])
            showToast("已加入站点清单")
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func probeAndImport(ids: [String]) async {
        struct ProbeRes: Decodable { var sites: [EvoSite]; var imported: Int }
        do {
            let res = try await call("probeAndImport", params: ["ids": ids], as: ProbeRes.self)
            sites = res.sites
            showToast("探测完成，新导入 \(res.imported) 个站点")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearLogs() async {
        logs = (try? await call("clearLogs", as: [EvoLogEntry].self)) ?? []
        showToast("日志已清空")
    }

    func getApiKeys() async -> EvoApiKeys {
        (try? await call("getApiKeys", as: EvoApiKeys.self)) ?? EvoApiKeys(tmdbKey: "", omdbKey: "")
    }

    func saveApiKeys(tmdbKey: String, omdbKey: String) async {
        do {
            _ = try await callRaw("saveApiKeys", params: ["tmdbKey": tmdbKey, "omdbKey": omdbKey])
            showToast("API 密钥已保存")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func fetchMediaDetail(group: EvoMediaGroup) async -> EvoMediaDetail? {
        var params: [String: Any] = ["title": group.title]
        if let y = group.year { params["year"] = y }
        if let mt = group.mediaType { params["mediaType"] = mt }
        if let did = group.doubanId { params["doubanId"] = did }
        if let iid = group.imdbId { params["imdbId"] = iid }
        do {
            return try await call("fetchMediaDetail", params: params, as: EvoMediaDetail.self)
        } catch {
            print("[ReelEvo] fetchMediaDetail failed: \(error.localizedDescription)")
            return nil
        }
    }

    func fetchDoubanReviewFull(id: String) async -> EvoDoubanReviewFull? {
        return try? await call("fetchDoubanReviewFull", params: ["id": id], as: EvoDoubanReviewFull.self)
    }

    func exportBackup() async -> String? {
        let data = try? await callRaw("exportBackup")
        return data.flatMap { String(data: $0, encoding: .utf8) }
    }

    func importBackup(_ raw: String, password: String? = nil) async -> Bool {
        struct ImportRes: Decodable {
            var needsPassword: Bool?
            var sites: [EvoSite]?
            var servers: [EvoDownloaderServer]?
            var presets: [EvoPreset]?
            var added: Int?
        }
        do {
            var params: [String: Any] = ["raw": raw]
            if let password { params["password"] = password }
            let res = try await call("importBackup", params: params, as: ImportRes.self)
            if res.needsPassword == true {
                return false
            }
            if let s = res.sites { sites = s }
            if let d = res.servers { servers = d }
            if let p = res.presets { presets = p }
            showToast("恢复成功，新增 \(res.added ?? 0) 个站点")
            return true
        } catch {
            errorMessage = error.localizedDescription
            return true
        }
    }
}
